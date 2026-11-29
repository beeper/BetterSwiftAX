import ApplicationServices
import CoreFoundation
import Foundation
import OSLog

@available(macOS 11.0, *)
private let accessibilityLogger = Logger(subsystem: "com.betterswiftax", category: "accessibility")

private func logAccessibilityError(_ message: String) {
    if #available(macOS 11.0, *) {
        accessibilityLogger.error("\(message, privacy: .public)")
    } else {
        NSLog("%@", message)
    }
}

private func isExpectedMissingAttribute(_ error: Error) -> Bool {
    guard let axError = error as? AccessibilityError else { return false }
    return axError.code == .attributeUnsupported || axError.code == .noValue
}

private struct BreadthFirstTraversalState<Node> {
    var queue: [Node]
    var head: Int = 0
    var complexity: Int = 0
}

internal func breadthFirstTraverse<Node>(
    root: Node,
    maxTraversalComplexity: Int,
    onLimitReached: ((Int, Int) -> Void)? = nil,
    childrenOf: @escaping (Node) -> [Node]?
) -> AnySequence<Node> {
    return AnySequence(sequence(state: BreadthFirstTraversalState(queue: [root])) { state -> Node? in
        guard state.complexity < maxTraversalComplexity else {
            let remaining = state.queue.count - state.head
            onLimitReached?(state.complexity, remaining)
            return nil
        }

        guard state.head < state.queue.count else {
            return nil
        }

        let elt = state.queue[state.head]
        state.head += 1
        if state.head >= 64 && state.head * 2 >= state.queue.count {
            state.queue.removeFirst(state.head)
            state.head = 0
        }

        if let children = childrenOf(elt) {
            state.complexity += 1
            state.queue.append(contentsOf: children)
        }
        return elt
    })
}

public extension Accessibility.Element {
    var isValid: Bool {
        (try? pid()) != nil
    }

    var isFrameValid: Bool {
        (try? self.frame()) != nil
    }

    var isInViewport: Bool {
        guard let frame = try? self.frame() else { return false }
        return frame != CGRect.null
    }

    // - breadth-first, seems faster than dfs
    // - default max complexity to 3,600; if i dump the complexity of the Messages app right now i get ~360. x10 that, should be plenty
    // - uses single-IPC `copyHierarchy` when available, falling back to per-element BFS IPC
    func recursiveChildren(
        maxTraversalComplexity: Int = 3_600,
        maxArrayCount: Int? = nil
    ) -> AnySequence<Accessibility.Element> {
        traversal(
            childrenAttribute: kAXChildrenAttribute,
            label: "children",
            maxTraversalComplexity: maxTraversalComplexity,
            maxArrayCount: maxArrayCount
        ) { try $0.children() }.sequence
    }

    func recursiveSelectedChildren(
        maxTraversalComplexity: Int = 3_600,
        maxArrayCount: Int? = nil
    ) -> AnySequence<Accessibility.Element> {
        traversal(
            childrenAttribute: kAXSelectedChildrenAttribute,
            label: "selected children",
            maxTraversalComplexity: maxTraversalComplexity,
            maxArrayCount: maxArrayCount
        ) { try $0.selectedChildren() }.sequence
    }

    func recursivelyFindChild(
        withID id: String,
        maxTraversalComplexity: Int = 3_600,
        maxArrayCount: Int? = nil
    ) -> Accessibility.Element? {
        let (sequence, hierarchy) = traversal(
            childrenAttribute: kAXChildrenAttribute,
            prefetching: [kAXIdentifierAttribute],
            label: "children",
            maxTraversalComplexity: maxTraversalComplexity,
            maxArrayCount: maxArrayCount
        ) { try $0.children() }
        guard let hierarchy else {
            return sequence.first { (try? $0.identifier()) == id }
        }
        let cfID = kAXIdentifierAttribute as CFString
        return sequence.first { elt in
            if let snap = hierarchy.snapshot(for: elt), !snap.isIncomplete {
                return snap.entry(for: cfID)?.stringValue == id
            }
            return (try? elt.identifier()) == id
        }
    }

    /// Breadth-first traversal over `childrenAttribute`, backed by a single `copyHierarchy` IPC when
    /// available (also prefetching `prefetching` attributes, returned via the hierarchy), otherwise
    /// falling back to one `fallback` IPC per element.
    private func traversal(
        childrenAttribute: String,
        prefetching: [String] = [],
        label: String,
        maxTraversalComplexity: Int,
        maxArrayCount: Int?,
        fallback: @escaping (Accessibility.Element) throws -> [Accessibility.Element]
    ) -> (sequence: AnySequence<Accessibility.Element>, hierarchy: Accessibility.HierarchyResult?) {
        let onLimitReached: (Int, Int) -> Void = { complexity, queueCount in
            logAccessibilityError("Recursive \(label) traversal complexity limit hit (\(complexity) >= \(maxTraversalComplexity), queue count: \(queueCount)); terminating early")
        }
        let fetchFallback: (Accessibility.Element) -> [Accessibility.Element]? = { elt in
            do {
                return try fallback(elt)
            } catch {
                if !isExpectedMissingAttribute(error) {
                    logAccessibilityError("Failed to fetch \(label) for \(elt): \(String(describing: error))")
                }
                return nil
            }
        }
        if let hierarchy = try? copyHierarchy(
            requesting: [childrenAttribute] + prefetching,
            options: Accessibility.HierarchyOptions(
                arrayAttributes: [childrenAttribute],
                maxArrayCount: maxArrayCount
            )
        ), let rootSnapshot = hierarchy.snapshot(for: self), !rootSnapshot.isIncomplete {
            let cfAttr = childrenAttribute as CFString
            let sequence = breadthFirstTraverse(
                root: self,
                maxTraversalComplexity: maxTraversalComplexity,
                onLimitReached: onLimitReached
            ) { elt in
                guard let snap = hierarchy.snapshot(for: elt), !snap.isIncomplete else {
                    return fetchFallback(elt)
                }
                return snap.entry(for: cfAttr)?.elementValues
            }
            return (sequence, hierarchy)
        }
        let sequence = breadthFirstTraverse(
            root: self,
            maxTraversalComplexity: maxTraversalComplexity,
            onLimitReached: onLimitReached,
            childrenOf: fetchFallback
        )
        return (sequence, nil)
    }

    func setFrame(_ frame: CGRect) throws {
        do {
            try self.position(assign: frame.origin)
            try self.size(assign: frame.size)
        } catch {
            logAccessibilityError("Failed to set frame for \(self): \(String(describing: error))")
            throw error
        }
    }

    func closeWindow() throws {
        do {
            let closeButton = try self.windowCloseButton()
            try closeButton.press()
        } catch {
            logAccessibilityError("Could not close window for \(self): \(String(describing: error))")
            throw error
        }
    }
}

public extension Accessibility.Element {
    func firstChild(withRole role: KeyPath<Accessibility.Role.Type, String>) -> Accessibility.Element? {
        try? self.children().first { child in
            (try? child.role()) == Accessibility.Role.self[keyPath: role]
        }
    }
}
