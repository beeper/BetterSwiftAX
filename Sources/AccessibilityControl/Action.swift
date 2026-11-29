import Foundation
import ApplicationServices

extension Accessibility {
    public struct Action: CustomStringConvertible, Sendable {
        public struct Name: AccessibilityPhantomName, @unchecked Sendable {
            public let value: String
            public let cfValue: CFString
            public init(_ value: String) {
                self.value = value
                self.cfValue = value as CFString
            }
            public init(_ cfString: CFString) {
                self.value = cfString as String
                self.cfValue = cfString
            }

            /// Standard actions are named `AX…`; anything else is app-defined (e.g. AppKit custom
            /// actions, whose names embed user-visible text) and may contain user content.
            public var mayContainUserContent: Bool { !value.hasPrefix("AX") }
        }

        public let element: Element
        public let name: Name

        init(element: Element, name: Name) {
            self.element = element
            self.name = name
        }

        /// The action's description. For AppKit custom actions it is read from the name (see
        /// `appKitCustomActionDescription`) without an IPC, so it is not checked against the element.
        public var description: String {
            if let custom = Self.appKitCustomActionDescription(name.value) {
                return custom
            }
            var description: CFString?
            guard (try? check(AXUIElementCopyActionDescription(element.raw, name.cfValue, &description))) != nil,
                  let ret = description as String?
            else { return "[invalid action] \(element.raw): \(name.value)" }
            return ret
        }

        /// AppKit exposes each `NSAccessibilityCustomAction` as an action named
        /// `"Name:<name>\nTarget:<pointer>\nSelector:<selector>"`, and answers
        /// `AXUIElementCopyActionDescription` for it with `<name>`. Reading it from the name skips that
        /// IPC, which is slow for custom actions (~3 ms each on Messages, where they are about half of all
        /// action-description time). Returns `nil` for any other name, which then takes the IPC path.
        internal static func appKitCustomActionDescription(_ actionName: String) -> String? {
            guard actionName.hasPrefix("Name:") else { return nil }
            let lines = actionName.split(separator: "\n", omittingEmptySubsequences: false)
            guard lines.count == 3,
                  lines[1].hasPrefix("Target:"),
                  lines[2].hasPrefix("Selector:")
            else { return nil }
            return String(lines[0].dropFirst("Name:".count))
        }

        public func callAsFunction(
            file: StaticString = #fileID,
            line: UInt = #line
        ) throws {
            try check(
                AXUIElementPerformAction(element.raw, name.cfValue),
                file: file,
                line: line
            )
        }
    }
}
