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
        }

        public let element: Element
        public let name: Name

        init(element: Element, name: Name) {
            self.element = element
            self.name = name
        }

        public var description: String {
            var description: CFString?
            guard (try? check(AXUIElementCopyActionDescription(element.raw, name.cfValue, &description))) != nil,
                  let ret = description as String?
            else { return "[invalid action] \(element.raw): \(name.value)" }
            return ret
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
