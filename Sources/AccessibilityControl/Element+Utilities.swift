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
    /// Discovered nodes not yet yielded, in BFS order.
    var ready: [Node]
    var readyHead: Int = 0
    /// Yielded nodes whose children have not been fetched yet, in BFS order.
    var pending: [Node] = []
    var pendingHead: Int = 0
    var complexity: Int = 0
}

/// Lazy breadth-first traversal. It yields exactly the nodes, in exactly the order, of a classic
/// queue-based BFS that expands each node as it is yielded (including where
/// `maxTraversalComplexity` cuts the walk off), but it defers fetching a node's children until it
/// runs out of discovered nodes to yield, then expands up to `expansionBatch` pending nodes at once.
///
/// Deferring keeps `prefix(n)` cheap: a wide level discovered by one expansion is yielded without
/// fetching anything else. The default `expansionBatch: 1` expands strictly one node at a time in
/// BFS order, so early-exiting callers never fetch past what they consume (on Messages, the first 25
/// elements take ~10-25% less time than with unbounded batches; full walks are unchanged). Each
/// expansion is its own IPC, so larger batches save nothing.
internal func breadthFirstTraverse<Node>(
    root: Node,
    maxTraversalComplexity: Int,
    expansionBatch: Int = 1,
    onLimitReached: ((Int, Int) -> Void)? = nil,
    childrenOf: @escaping (Node) -> [Node]?
) -> AnySequence<Node> {
    let expansionBatch = max(1, expansionBatch)
    return AnySequence(sequence(state: BreadthFirstTraversalState(ready: [root])) { state -> Node? in
        while true {
            let pendingCount = state.pending.count - state.pendingHead
            guard state.complexity < maxTraversalComplexity else {
                onLimitReached?(state.complexity, state.ready.count - state.readyHead + pendingCount)
                return nil
            }

            // A classic BFS yields a node only while fewer than `maxTraversalComplexity` earlier nodes
            // expanded successfully. Pending nodes might all succeed, so only yield while that worst
            // case still fits the budget; otherwise expand them first to learn the real count.
            if state.readyHead < state.ready.count && state.complexity + pendingCount < maxTraversalComplexity {
                let node = state.ready[state.readyHead]
                state.readyHead += 1
                if state.readyHead >= 1_024 && state.readyHead * 2 >= state.ready.count {
                    state.ready.removeFirst(state.readyHead)
                    state.readyHead = 0
                }
                state.pending.append(node)
                return node
            }

            guard pendingCount > 0 else { return nil }
            // Every pending node was already yielded, so expanding any prefix of them keeps BFS order.
            let end = state.pendingHead + min(expansionBatch, pendingCount)
            for index in state.pendingHead..<end {
                guard let children = childrenOf(state.pending[index]) else { continue }
                state.complexity += 1
                state.ready.append(contentsOf: children)
            }
            state.pendingHead = end
            if state.pendingHead == state.pending.count {
                state.pending.removeAll(keepingCapacity: true)
                state.pendingHead = 0
            }
        }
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
    // - kept lazy so early-exiting callers don't pay upfront AXUIElementCopyHierarchy serialization cost; children are only
    //   fetched when the walk runs out of discovered elements to yield
    func recursiveChildren(maxTraversalComplexity: Int = 3_600) -> AnySequence<Accessibility.Element> {
        recursiveTraversal(label: "children", maxTraversalComplexity: maxTraversalComplexity) {
            try $0.elementArray(kAXChildrenAttribute as CFString) { try $0.children() }
        }
    }

    func recursiveSelectedChildren(maxTraversalComplexity: Int = 3_600) -> AnySequence<Accessibility.Element> {
        recursiveTraversal(label: "selected children", maxTraversalComplexity: maxTraversalComplexity) {
            try $0.elementArray(kAXSelectedChildrenAttribute as CFString) { try $0.selectedChildren() }
        }
    }

    /// Breadth-first search for the first descendant (in BFS order) with `identifier == id`.
    /// Batches `AXChildren` and `AXIdentifier` into a single `AXUIElementCopyMultipleAttributeValues`
    /// IPC per visited element (half of `main`'s two), expanding one element at a time so it stops
    /// at the hit.
    func recursivelyFindChild(
        withID id: String,
        maxTraversalComplexity: Int = 3_600
    ) -> Accessibility.Element? {
        var matched: Accessibility.Element?
        let seq = breadthFirstTraverse(
            root: self,
            maxTraversalComplexity: maxTraversalComplexity,
            onLimitReached: { complexity, queueCount in
                logAccessibilityError("Recursive children traversal complexity limit hit (\(complexity) >= \(maxTraversalComplexity), queue count: \(queueCount)); terminating early")
            }
        ) { elt in
            guard matched == nil else { return nil }
            let children: [Accessibility.Element]?
            let identifier: String?
            do {
                (children, identifier) = try elt.fetchOptional(\.children, \.identifier)
            } catch let error as AccessibilityError where error.code == .notImplemented || error.code == .failure {
                // Fallback only when AXUIElementCopyMultipleAttributeValues itself is unsupported; a dead or
                // hung element (.invalidUIElement / .cannotComplete) would just fail (or stall) twice more.
                (children, identifier) = (try? elt.children(), try? elt.identifier())
            } catch {
                return nil
            }
            if identifier == id {
                matched = elt
                return nil
            }
            return children
        }
        // Expansions run one at a time in BFS order, so the first match recorded is the earliest one.
        for _ in seq {
            if matched != nil { break }
        }
        return matched
    }

    /// Reads an element-array attribute through `AXUIElementCopyMultipleAttributeValues` with a single
    /// name. Apps answer that path markedly faster than `AXUIElementCopyAttributeValue` (on Messages, a
    /// full `AXChildren` walk takes ~60% of the time), so traversals use it for every visited element.
    /// Falls back to `single` when the batch API is unsupported or reports `noValue`, which some apps
    /// return from the batch path for attributes the single call answers.
    private func elementArray(
        _ name: CFString,
        single: (Accessibility.Element) throws -> [Accessibility.Element]
    ) throws -> [Accessibility.Element] {
        let raw: CFArray
        do {
            raw = try copyRawAttributeValues([name] as CFArray)
        } catch let error as AccessibilityError where error.code == .notImplemented || error.code == .failure {
            return try single(self)
        }
        guard CFArrayGetCount(raw) == 1 else { return try single(self) }
        switch Accessibility.decodeMultipleAttributeEntry(cfArrayObject(raw, at: 0), file: #fileID, line: #line) {
        case .success(let value):
            return try ([Accessibility.Element](axRaw: value)).orThrow(AccessibilityError(.failure))
        case .failure(let error) where error.code == .noValue:
            return try single(self)
        case .failure(let error):
            throw error
        }
    }

    private func recursiveTraversal(
        label: String,
        maxTraversalComplexity: Int,
        fetch: @escaping (Accessibility.Element) throws -> [Accessibility.Element]
    ) -> AnySequence<Accessibility.Element> {
        breadthFirstTraverse(
            root: self,
            maxTraversalComplexity: maxTraversalComplexity,
            onLimitReached: { complexity, queueCount in
                logAccessibilityError("Recursive \(label) traversal complexity limit hit (\(complexity) >= \(maxTraversalComplexity), queue count: \(queueCount)); terminating early")
            }
        ) { elt in
            do {
                return try fetch(elt)
            } catch {
                if !isExpectedMissingAttribute(error) {
                    logAccessibilityError("Failed to fetch \(label) for \(elt): \(String(describing: error))")
                }
                return nil
            }
        }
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
