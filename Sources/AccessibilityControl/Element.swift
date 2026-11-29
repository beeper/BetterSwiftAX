import Foundation
import ApplicationServices
import CAccessibilityControl
import WindowControl

extension Accessibility {
    @dynamicMemberLookup
    public struct Element: CustomStringConvertible, @unchecked Sendable {
        public let raw: AXUIElement

        public var description: String { "\(raw)" }

        public init(raw: AXUIElement) {
            self.raw = raw
        }

        public init?(erased object: CFTypeRef) {
            guard CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
            self.init(raw: object as! AXUIElement)
        }

        public init(pid: pid_t) {
            raw = AXUIElementCreateApplication(pid)
        }

        public static let systemWide = Element(raw: AXUIElementCreateSystemWide())

        public func pid(file: StaticString = #fileID, line: UInt = #line) throws -> pid_t {
            var pid: pid_t = 0
            try check(AXUIElementGetPid(raw, &pid), file: file, line: line)
            return pid
        }

        // point in screen coordinates
        // element must represent an app or .systemWide
        public func hitTest(x: Float, y: Float, file: StaticString = #fileID, line: UInt = #line) throws -> Element {
            var res: AXUIElement?
            try check(AXUIElementCopyElementAtPosition(raw, x, y, &res), file: file, line: line)
            return try Element(raw: res.orThrow(AccessibilityError(.noValue, file: file, line: line)))
        }

        public func hitTest(at point: CGPoint, file: StaticString = #fileID, line: UInt = #line) throws -> Element {
            try hitTest(x: Float(point.x), y: Float(point.y), file: file, line: line)
        }

        public func elementAtScreenPoint(_ point: CGPoint) -> Element? {
            if let element = try? hitTest(at: point) {
                return element
            }
            return try? Self.systemWide.hitTest(at: point)
        }

        public func supportedActions(file: StaticString = #fileID, line: UInt = #line) throws -> [Action] {
            var actions: CFArray?
            try check(AXUIElementCopyActionNames(raw, &actions), file: file, line: line)
            guard let names = actions as? [String] else { return [] }
            return names
                .map(Action.Name.init)
                .map { Action(element: self, name: $0) }
        }

        public func action(_ name: Action.Name) -> Action {
            Action(element: self, name: name)
        }

        public subscript(dynamicMember actionName: KeyPath<Names, Action.Name>) -> Action {
            self.action(Names()[keyPath: actionName])
        }

        public func supportedAttributes(file: StaticString = #fileID, line: UInt = #line) throws -> [Attribute<Any>] {
            var rawNames: CFArray?
            try check(AXUIElementCopyAttributeNames(raw, &rawNames), file: file, line: line)
            guard let names = rawNames as? [String] else { return [] }
            return names
                .map(Attribute<Any>.Name.init(_:))
                .map { Attribute(element: self, name: $0) }
        }

        public func attribute<T>(_ name: Attribute<T>.Name) -> Attribute<T> {
            Attribute(element: self, name: name)
        }

        public subscript<T>(dynamicMember attributeName: KeyPath<Names, Attribute<T>.Name>) -> Attribute<T> {
            attribute(Names()[keyPath: attributeName])
        }

        public func mutableAttribute<T>(_ name: MutableAttribute<T>.Name) -> MutableAttribute<T> {
            MutableAttribute(element: self, name: name)
        }

        public subscript<T>(dynamicMember attributeName: KeyPath<Names, MutableAttribute<T>.Name>) -> MutableAttribute<T> {
            mutableAttribute(Names()[keyPath: attributeName])
        }

        public func supportedParameterizedAttributes(file: StaticString = #fileID, line: UInt = #line) throws -> [ParameterizedAttribute<Any, Any>] {
            var rawNames: CFArray?
            try check(AXUIElementCopyParameterizedAttributeNames(raw, &rawNames), file: file, line: line)
            guard let names = rawNames as? [String] else { return [] }
            return names
                .map(ParameterizedAttribute<Any, Any>.Name.init)
                .map { .init(element: self, name: $0) }
        }

        public func parameterizedAttribute<Parameter, Return>(
            _ name: ParameterizedAttribute<Parameter, Return>.Name
        ) -> ParameterizedAttribute<Parameter, Return> {
            .init(element: self, name: name)
        }

        public subscript<Parameter, Return>(
            dynamicMember attributeName: KeyPath<Names, ParameterizedAttribute<Parameter, Return>.Name>
        ) -> ParameterizedAttribute<Parameter, Return> {
            parameterizedAttribute(Names()[keyPath: attributeName])
        }

        // nil: reset
        public func setMessagingTimeout(_ timeout: Float?, file: StaticString = #fileID, line: UInt = #line) throws {
            try check(AXUIElementSetMessagingTimeout(raw, timeout ?? 0), file: file, line: line)
        }

        /// Runs `body` with a temporary per-element AX messaging timeout (in seconds) and resets
        /// the element back to the global default (`0`) afterward. Useful to avoid macOS's 6-second
        /// default stall when polling potentially unresponsive elements.
        public func withMessagingTimeout<T>(
            _ timeout: Float,
            file: StaticString = #fileID,
            line: UInt = #line,
            _ body: () throws -> T
        ) throws -> T {
            try setMessagingTimeout(timeout, file: file, line: line)
            defer { _ = AXUIElementSetMessagingTimeout(raw, 0) }
            return try body()
        }
    }
}

extension Accessibility.Element: AccessibilityConvertible {
    public func axRaw() -> AnyObject? {
        raw
    }
    public init?(axRaw: AnyObject) {
        self.init(erased: axRaw)
    }
}

extension Accessibility.Element {
    public func window(file: StaticString = #fileID, line: UInt = #line) throws -> Window {
        var id: CGWindowID = 0
        try Accessibility.check(_AXUIElementGetWindow(raw, &id), file: file, line: line)
        return .init(raw: id)
    }
}


// MARK: - Conformances

extension Accessibility.Element: Hashable {
    public static func == (lhs: Accessibility.Element, rhs: Accessibility.Element) -> Bool {
        CFEqual(lhs.raw, rhs.raw)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(raw))
    }
}
