import Foundation
import ApplicationServices

public protocol AttributeProtocol: CustomStringConvertible {
    associatedtype Name: AccessibilityPhantomName
    associatedtype Value

    var element: Accessibility.Element { get }
    var name: Name { get }
}

extension AttributeProtocol {
    public var description: String {
        "\(element): \(name)"
    }

    public func isSettable(file: StaticString = #fileID, line: UInt = #line) throws -> Bool {
        var isSettable: DarwinBoolean = false
        try Accessibility.check(
            AXUIElementIsAttributeSettable(element.raw, name.cfValue, &isSettable),
            file: file, line: line
        )
        return isSettable.boolValue
    }

    public func callAsFunction(file: StaticString = #fileID, line: UInt = #line) throws -> Value {
        var val: AnyObject?
        try Accessibility.check(
            AXUIElementCopyAttributeValue(element.raw, name.cfValue, &val),
            file: file, line: line
        )
        return try val.flatMap(Accessibility.convertFromAX)
            .orThrow(AccessibilityError(.failure, file: file, line: line))
    }
}

extension Accessibility {
    public struct Attribute<Value>: AttributeProtocol, Sendable {
        public struct Name: AccessibilityAttributeName, @unchecked Sendable {
            public typealias AttributeValue = Value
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
    }

    public struct MutableAttribute<Value>: AttributeProtocol, Sendable {
        public struct Name: AccessibilityAttributeName, @unchecked Sendable {
            public typealias AttributeValue = Value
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

        public func callAsFunction(assign value: Value, file: StaticString = #fileID, line: UInt = #line) throws {
            let raw = try convertToAX(value)
                .orThrow(AccessibilityError(.failure, file: file, line: line))
            try check(
                AXUIElementSetAttributeValue(element.raw, name.cfValue, raw),
                file: file, line: line
            )
        }
    }

    public struct ParameterizedAttribute<Parameter, Return>: CustomStringConvertible, Sendable {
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

        public var description: String {
            "\(element): \(name)"
        }

        init(element: Element, name: Name) {
            self.element = element
            self.name = name
        }

        public func callAsFunction(_ value: Parameter, file: StaticString = #fileID, line: UInt = #line) throws -> Return {
            let rawValue = try convertToAX(value)
                .orThrow(AccessibilityError(.failure, file: file, line: line))
            var result: AnyObject?
            try check(
                AXUIElementCopyParameterizedAttributeValue(element.raw, name.cfValue, rawValue, &result),
                file: file, line: line
            )
            return try result.flatMap(convertFromAX)
                .orThrow(AccessibilityError(.failure, file: file, line: line))
        }
    }
}

// just `Collection` would make this applicable to dictionaries as well
extension AttributeProtocol where Value: RandomAccessCollection {
    public func count(file: StaticString = #fileID, line: UInt = #line) throws -> Int {
        var count: CFIndex = 0
        try Accessibility.check(
            AXUIElementGetAttributeValueCount(element.raw, name.cfValue, &count),
            file: file, line: line
        )
        return count
    }

    public func callAsFunction(range: Range<Int>, file: StaticString = #fileID, line: UInt = #line) throws -> [Value.Element] {
        var values: CFArray?
        try Accessibility.check(
            AXUIElementCopyAttributeValues(element.raw, name.cfValue, range.startIndex, range.count, &values),
            file: file, line: line
        )
        return try values.flatMap(Accessibility.convertFromAX)
            .orThrow(AccessibilityError(.failure, file: file, line: line))
    }

    public subscript(index: Int) -> Value.Element {
        get throws {
            try self(range: index..<(index + 1)).first
                .orThrow(AccessibilityError(.noValue))
        }
    }
}
