import ApplicationServices
import AccessibilityControl
import Foundation

struct AXHierarchyBuilder {
    private static let kRoleCF = kAXRoleAttribute as CFString
    private static let kSubroleCF = kAXSubroleAttribute as CFString
    private static let kTitleCF = kAXTitleAttribute as CFString
    private static let kIdentifierCF = kAXIdentifierAttribute as CFString
    private static let kValueCF = kAXValueAttribute as CFString
    private static let kChildrenCF = kAXChildrenAttribute as CFString

    private static let requestedAttributes: [String] = [
        kAXRoleAttribute,
        kAXSubroleAttribute,
        kAXTitleAttribute,
        kAXIdentifierAttribute,
        kAXValueAttribute,
        kAXChildrenAttribute,
    ]

    static func buildTree(for application: RunningApplicationItem) throws -> AXHierarchyNode {
        let rootElement = Accessibility.Element(pid: application.pid)
        let options = Accessibility.HierarchyOptions(
            arrayAttributes: [kAXChildrenAttribute],
            maxDepth: 120,
            truncateStrings: true
        )

        let hierarchy = try rootElement.copyHierarchy(
            requesting: requestedAttributes,
            options: options
        )

        var ancestors = Set<Accessibility.Element>()
        var nextID = 0
        return buildNode(
            element: rootElement,
            appName: application.name,
            hierarchy: hierarchy,
            ancestors: &ancestors,
            nextID: &nextID
        )
    }

    private static func buildNode(
        element: Accessibility.Element,
        appName: String,
        hierarchy: Accessibility.HierarchyResult,
        ancestors: inout Set<Accessibility.Element>,
        nextID: inout Int
    ) -> AXHierarchyNode {
        nextID += 1
        let nodeID = "\(CFHash(element.raw)):\(nextID)"

        if !ancestors.insert(element).inserted {
            return AXHierarchyNode(
                id: nodeID,
                role: "AXCycle",
                subrole: nil,
                title: nil,
                identifier: nil,
                valueDescription: nil,
                isIncomplete: true,
                rawElementDescription: String(describing: element.raw),
                children: [],
                element: nil
            )
        }
        defer { ancestors.remove(element) }

        let snapshot = hierarchy.snapshot(for: element)
        let role = snapshot?.entry(for: kRoleCF)?.stringValue ?? "AXUnknown"
        let subrole = snapshot?.entry(for: kSubroleCF)?.stringValue
        let title = snapshot?.entry(for: kTitleCF)?.stringValue ?? (role == kAXApplicationRole ? appName : nil)
        let identifier = snapshot?.entry(for: kIdentifierCF)?.stringValue
        let valueDescription = stringify(snapshot?.entry(for: kValueCF)?.value)

        let childElements = snapshot?.entry(for: kChildrenCF)?.elementValues ?? []
        var children: [AXHierarchyNode] = []
        children.reserveCapacity(childElements.count)
        for child in childElements {
            children.append(
                buildNode(
                    element: child,
                    appName: appName,
                    hierarchy: hierarchy,
                    ancestors: &ancestors,
                    nextID: &nextID
                )
            )
        }

        return AXHierarchyNode(
            id: nodeID,
            role: role,
            subrole: subrole,
            title: title,
            identifier: identifier,
            valueDescription: valueDescription,
            isIncomplete: snapshot?.isIncomplete == true,
            rawElementDescription: String(describing: element.raw),
            children: children,
            element: element
        )
    }

    private static func stringify(_ value: Any?) -> String? {
        guard let value else { return nil }

        if let value = value as? String {
            return value
        }
        if let value = value as? Bool {
            return value ? "true" : "false"
        }
        if let value = value as? NSNumber {
            return value.stringValue
        }
        if let value = value as? [Any] {
            return "[\(value.count) items]"
        }

        return String(describing: value)
    }
}
