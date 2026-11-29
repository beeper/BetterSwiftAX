import ApplicationServices
import Foundation

// MARK: - Batch Attribute Fetching (AXUIElementCopyMultipleAttributeValues)

extension Accessibility {
    /// Decodes one element from an `AXUIElementCopyMultipleAttributeValues` result array.
    /// When `AXCopyMultipleAttributeOptions` does not include `.stopOnError`, failed attributes
    /// are represented as an `AXValue` of type `.axError`.
    @inline(__always)
    internal static func decodeMultipleAttributeEntry(
        _ raw: AnyObject,
        file: StaticString,
        line: UInt
    ) -> Result<AnyObject, AccessibilityError> {
        if CFGetTypeID(raw) == AXValueGetTypeID() {
            let axVal = raw as! AXValue
            if AXValueGetType(axVal) == .axError {
                var err: AXError = .failure
                _ = AXValueGetValue(axVal, .axError, &err)
                return .failure(AccessibilityError(err, file: file, line: line))
            }
        }
        return .success(raw)
    }

    @inline(__always)
    internal static func decodeTypedAttribute<T>(
        _ raw: AnyObject,
        as _: T.Type,
        file: StaticString,
        line: UInt
    ) throws -> T {
        switch decodeMultipleAttributeEntry(raw, file: file, line: line) {
        case .success(let value):
            guard let converted: T = convertFromAX(value) else {
                throw AccessibilityError(.failure, file: file, line: line)
            }
            return converted
        case .failure(let error):
            throw error
        }
    }

    @inline(__always)
    internal static func decodeOptionalAttribute<T>(
        _ raw: AnyObject,
        as _: T.Type
    ) -> T? {
        if CFGetTypeID(raw) == AXValueGetTypeID() {
            let axVal = raw as! AXValue
            if AXValueGetType(axVal) == .axError {
                return nil
            }
        }
        return convertFromAX(raw)
    }
}

extension Accessibility.Element {
    /// Fetch multiple attributes in a single IPC round-trip via `AXUIElementCopyMultipleAttributeValues`.
    ///
    /// Returns raw `CFArray` entries positionally matching `attributeNames`.
    /// When `options` does not include `.stopOnError`, missing or unsupported attributes are
    /// represented as `AXValue` instances of type `.axError`.
    public func copyRawAttributeValues(
        _ attributeNames: CFArray,
        options: AXCopyMultipleAttributeOptions = [],
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> CFArray {
        var values: CFArray?
        try Accessibility.check(
            AXUIElementCopyMultipleAttributeValues(raw, attributeNames, options, &values),
            file: file,
            line: line
        )
        return try values.orThrow(AccessibilityError(.failure, file: file, line: line))
    }

    /// Fetch multiple attributes in a single IPC round-trip, returning positional `Result` values.
    public func copyAttributeValues(
        _ attributeNames: [CFString],
        options: AXCopyMultipleAttributeOptions = [],
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> [Result<AnyObject, AccessibilityError>] {
        guard !attributeNames.isEmpty else { return [] }
        let rawValues = try copyRawAttributeValues(attributeNames as CFArray, options: options, file: file, line: line)
        let count = CFArrayGetCount(rawValues)
        var results: [Result<AnyObject, AccessibilityError>] = []
        results.reserveCapacity(count)
        for index in 0..<count {
            let ptr = CFArrayGetValueAtIndex(rawValues, index)
            let obj = Unmanaged<AnyObject>.fromOpaque(ptr!).takeUnretainedValue()
            results.append(Accessibility.decodeMultipleAttributeEntry(obj, file: file, line: line))
        }
        return results
    }

    /// Fetch multiple attributes in a single IPC round-trip, keyed by attribute name.
    public func copyAttributeValues(
        _ attributeNames: [String],
        options: AXCopyMultipleAttributeOptions = [],
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> [String: Result<AnyObject, AccessibilityError>] {
        guard !attributeNames.isEmpty else { return [:] }
        let rawValues = try copyRawAttributeValues(attributeNames as CFArray, options: options, file: file, line: line)
        let count = min(attributeNames.count, CFArrayGetCount(rawValues))
        var results: [String: Result<AnyObject, AccessibilityError>] = [:]
        results.reserveCapacity(count)
        for index in 0..<count {
            let ptr = CFArrayGetValueAtIndex(rawValues, index)
            let obj = Unmanaged<AnyObject>.fromOpaque(ptr!).takeUnretainedValue()
            results[attributeNames[index]] = Accessibility.decodeMultipleAttributeEntry(obj, file: file, line: line)
        }
        return results
    }

    /// Fetch multiple attributes in a single IPC round-trip, returning only attributes that succeeded.
    public func copyPresentAttributeValues(
        _ attributeNames: [String],
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> [String: AnyObject] {
        guard !attributeNames.isEmpty else { return [:] }
        let rawValues = try copyRawAttributeValues(attributeNames as CFArray, options: [], file: file, line: line)
        let count = min(attributeNames.count, CFArrayGetCount(rawValues))
        var results: [String: AnyObject] = [:]
        results.reserveCapacity(count)
        for index in 0..<count {
            let ptr = CFArrayGetValueAtIndex(rawValues, index)
            let obj = Unmanaged<AnyObject>.fromOpaque(ptr!).takeUnretainedValue()
            if case .success(let value) = Accessibility.decodeMultipleAttributeEntry(obj, file: file, line: line) {
                results[attributeNames[index]] = value
            }
        }
        return results
    }

    // MARK: - Typed Multi-Attribute Fetch (Single IPC)

    private func fetchRawCFArray(
        _ cfNames: [CFString],
        options: AXCopyMultipleAttributeOptions,
        file: StaticString,
        line: UInt
    ) throws -> CFArray {
        let arr = try copyRawAttributeValues(cfNames as CFArray, options: options, file: file, line: line)
        guard CFArrayGetCount(arr) == cfNames.count else {
            throw AccessibilityError(.failure, file: file, line: line)
        }
        return arr
    }

    @inline(__always)
    private static func cfArrayObject(_ array: CFArray, at index: Int) -> AnyObject {
        Unmanaged<AnyObject>.fromOpaque(CFArrayGetValueAtIndex(array, index)!).takeUnretainedValue()
    }

    /// Fetch 2 typed attributes in a single IPC round-trip.
    public func fetch<N0: AccessibilityAttributeName, N1: AccessibilityAttributeName>(
        _ k0: KeyPath<Accessibility.Names, N0>,
        _ k1: KeyPath<Accessibility.Names, N1>,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> (N0.AttributeValue, N1.AttributeValue) {
        let names = Accessibility.Names()
        let arr = try fetchRawCFArray(
            [names[keyPath: k0].cfValue, names[keyPath: k1].cfValue],
            options: .stopOnError, file: file, line: line
        )
        return (
            try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: 0), as: N0.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: 1), as: N1.AttributeValue.self, file: file, line: line)
        )
    }

    /// Fetch 3 typed attributes in a single IPC round-trip.
    public func fetch<
        N0: AccessibilityAttributeName,
        N1: AccessibilityAttributeName,
        N2: AccessibilityAttributeName
    >(
        _ k0: KeyPath<Accessibility.Names, N0>,
        _ k1: KeyPath<Accessibility.Names, N1>,
        _ k2: KeyPath<Accessibility.Names, N2>,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> (N0.AttributeValue, N1.AttributeValue, N2.AttributeValue) {
        let names = Accessibility.Names()
        let arr = try fetchRawCFArray(
            [names[keyPath: k0].cfValue, names[keyPath: k1].cfValue, names[keyPath: k2].cfValue],
            options: .stopOnError, file: file, line: line
        )
        return (
            try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: 0), as: N0.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: 1), as: N1.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: 2), as: N2.AttributeValue.self, file: file, line: line)
        )
    }

    /// Fetch 4 typed attributes in a single IPC round-trip.
    public func fetch<
        N0: AccessibilityAttributeName,
        N1: AccessibilityAttributeName,
        N2: AccessibilityAttributeName,
        N3: AccessibilityAttributeName
    >(
        _ k0: KeyPath<Accessibility.Names, N0>,
        _ k1: KeyPath<Accessibility.Names, N1>,
        _ k2: KeyPath<Accessibility.Names, N2>,
        _ k3: KeyPath<Accessibility.Names, N3>,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> (N0.AttributeValue, N1.AttributeValue, N2.AttributeValue, N3.AttributeValue) {
        let names = Accessibility.Names()
        let arr = try fetchRawCFArray(
            [names[keyPath: k0].cfValue, names[keyPath: k1].cfValue, names[keyPath: k2].cfValue, names[keyPath: k3].cfValue],
            options: .stopOnError, file: file, line: line
        )
        return (
            try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: 0), as: N0.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: 1), as: N1.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: 2), as: N2.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: 3), as: N3.AttributeValue.self, file: file, line: line)
        )
    }

    /// Fetch 5 typed attributes in a single IPC round-trip.
    public func fetch<
        N0: AccessibilityAttributeName,
        N1: AccessibilityAttributeName,
        N2: AccessibilityAttributeName,
        N3: AccessibilityAttributeName,
        N4: AccessibilityAttributeName
    >(
        _ k0: KeyPath<Accessibility.Names, N0>,
        _ k1: KeyPath<Accessibility.Names, N1>,
        _ k2: KeyPath<Accessibility.Names, N2>,
        _ k3: KeyPath<Accessibility.Names, N3>,
        _ k4: KeyPath<Accessibility.Names, N4>,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> (N0.AttributeValue, N1.AttributeValue, N2.AttributeValue, N3.AttributeValue, N4.AttributeValue) {
        let names = Accessibility.Names()
        let arr = try fetchRawCFArray(
            [
                names[keyPath: k0].cfValue, names[keyPath: k1].cfValue, names[keyPath: k2].cfValue,
                names[keyPath: k3].cfValue, names[keyPath: k4].cfValue,
            ],
            options: .stopOnError, file: file, line: line
        )
        return (
            try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: 0), as: N0.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: 1), as: N1.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: 2), as: N2.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: 3), as: N3.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: 4), as: N4.AttributeValue.self, file: file, line: line)
        )
    }

    /// Fetch 2 optional typed attributes in a single IPC round-trip (missing/unsupported attributes become `nil`).
    public func fetchOptional<N0: AccessibilityAttributeName, N1: AccessibilityAttributeName>(
        _ k0: KeyPath<Accessibility.Names, N0>,
        _ k1: KeyPath<Accessibility.Names, N1>,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> (N0.AttributeValue?, N1.AttributeValue?) {
        let names = Accessibility.Names()
        let arr = try fetchRawCFArray(
            [names[keyPath: k0].cfValue, names[keyPath: k1].cfValue],
            options: [], file: file, line: line
        )
        return (
            Accessibility.decodeOptionalAttribute(Self.cfArrayObject(arr, at: 0), as: N0.AttributeValue.self),
            Accessibility.decodeOptionalAttribute(Self.cfArrayObject(arr, at: 1), as: N1.AttributeValue.self)
        )
    }

    /// Fetch 3 optional typed attributes in a single IPC round-trip (missing/unsupported attributes become `nil`).
    public func fetchOptional<
        N0: AccessibilityAttributeName,
        N1: AccessibilityAttributeName,
        N2: AccessibilityAttributeName
    >(
        _ k0: KeyPath<Accessibility.Names, N0>,
        _ k1: KeyPath<Accessibility.Names, N1>,
        _ k2: KeyPath<Accessibility.Names, N2>,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> (N0.AttributeValue?, N1.AttributeValue?, N2.AttributeValue?) {
        let names = Accessibility.Names()
        let arr = try fetchRawCFArray(
            [names[keyPath: k0].cfValue, names[keyPath: k1].cfValue, names[keyPath: k2].cfValue],
            options: [], file: file, line: line
        )
        return (
            Accessibility.decodeOptionalAttribute(Self.cfArrayObject(arr, at: 0), as: N0.AttributeValue.self),
            Accessibility.decodeOptionalAttribute(Self.cfArrayObject(arr, at: 1), as: N1.AttributeValue.self),
            Accessibility.decodeOptionalAttribute(Self.cfArrayObject(arr, at: 2), as: N2.AttributeValue.self)
        )
    }

    /// Fetch 4 optional typed attributes in a single IPC round-trip (missing/unsupported attributes become `nil`).
    public func fetchOptional<
        N0: AccessibilityAttributeName,
        N1: AccessibilityAttributeName,
        N2: AccessibilityAttributeName,
        N3: AccessibilityAttributeName
    >(
        _ k0: KeyPath<Accessibility.Names, N0>,
        _ k1: KeyPath<Accessibility.Names, N1>,
        _ k2: KeyPath<Accessibility.Names, N2>,
        _ k3: KeyPath<Accessibility.Names, N3>,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> (N0.AttributeValue?, N1.AttributeValue?, N2.AttributeValue?, N3.AttributeValue?) {
        let names = Accessibility.Names()
        let arr = try fetchRawCFArray(
            [names[keyPath: k0].cfValue, names[keyPath: k1].cfValue, names[keyPath: k2].cfValue, names[keyPath: k3].cfValue],
            options: [], file: file, line: line
        )
        return (
            Accessibility.decodeOptionalAttribute(Self.cfArrayObject(arr, at: 0), as: N0.AttributeValue.self),
            Accessibility.decodeOptionalAttribute(Self.cfArrayObject(arr, at: 1), as: N1.AttributeValue.self),
            Accessibility.decodeOptionalAttribute(Self.cfArrayObject(arr, at: 2), as: N2.AttributeValue.self),
            Accessibility.decodeOptionalAttribute(Self.cfArrayObject(arr, at: 3), as: N3.AttributeValue.self)
        )
    }

    /// Fetch any number of typed attributes in a single IPC round-trip (macOS 14+).
    @available(macOS 14.0, *)
    public func fetchMany<each N: AccessibilityAttributeName>(
        _ keys: repeat KeyPath<Accessibility.Names, each N>,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> (repeat (each N).AttributeValue) {
        let names = Accessibility.Names()
        var cfNames: [CFString] = []
        for key in repeat each keys {
            cfNames.append(names[keyPath: key].cfValue)
        }
        let arr = try fetchRawCFArray(cfNames, options: .stopOnError, file: file, line: line)
        var index = 0
        func next<T>(_ type: T.Type) throws -> T {
            defer { index += 1 }
            return try Accessibility.decodeTypedAttribute(Self.cfArrayObject(arr, at: index), as: type, file: file, line: line)
        }
        return (repeat try next((each N).AttributeValue.self))
    }

    /// Fetch any number of optional typed attributes in a single IPC round-trip (macOS 14+).
    /// Missing or unsupported attributes decode as `nil` instead of throwing.
    @available(macOS 14.0, *)
    public func fetchManyOptional<each N: AccessibilityAttributeName>(
        _ keys: repeat KeyPath<Accessibility.Names, each N>,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> (repeat (each N).AttributeValue?) {
        let names = Accessibility.Names()
        var cfNames: [CFString] = []
        for key in repeat each keys {
            cfNames.append(names[keyPath: key].cfValue)
        }
        let arr = try fetchRawCFArray(cfNames, options: [], file: file, line: line)
        var index = 0
        func next<T>(_ type: T.Type) -> T? {
            defer { index += 1 }
            return Accessibility.decodeOptionalAttribute(Self.cfArrayObject(arr, at: index), as: type)
        }
        return (repeat next((each N).AttributeValue.self))
    }
}

// MARK: - Server-Side Search Predicates (AXUIElementsForSearchPredicate)

extension Accessibility {
    /// Server-side search predicate for `AXUIElementsForSearchPredicate` / `AXUIElementCountForSearchPredicate`.
    /// Supported by WebKit, Safari, Electron, and AppKit containers that implement AX search predicates.
    public struct SearchPredicate: Sendable {
        public enum Direction: String, Sendable {
            case next = "AXDirectionNext"
            case previous = "AXDirectionPrevious"
        }

        /// Search key(s), e.g. `"AXAnyTypeSearchKey"`, `"AXButtonSearchKey"`, `"AXLinkSearchKey"`,
        /// `"AXHeadingSearchKey"`, `"AXStaticTextSearchKey"`, `"AXTextFieldSearchKey"`.
        public var searchKeys: [String]
        public var direction: Direction
        public var startElement: Element?
        public var resultsLimit: Int?
        public var searchText: String?
        public var visibleOnly: Bool?
        public var immediateDescendantsOnly: Bool?

        public init(
            searchKeys: [String] = ["AXAnyTypeSearchKey"],
            direction: Direction = .next,
            startElement: Element? = nil,
            resultsLimit: Int? = nil,
            searchText: String? = nil,
            visibleOnly: Bool? = nil,
            immediateDescendantsOnly: Bool? = nil
        ) {
            self.searchKeys = searchKeys
            self.direction = direction
            self.startElement = startElement
            self.resultsLimit = resultsLimit
            self.searchText = searchText
            self.visibleOnly = visibleOnly
            self.immediateDescendantsOnly = immediateDescendantsOnly
        }

        internal func toCFDictionary() -> CFDictionary {
            var dict: [String: Any] = [
                "AXDirection": direction.rawValue,
                "AXSearchKey": searchKeys.count == 1 ? searchKeys[0] : searchKeys,
            ]
            if let startElement {
                dict["AXStartElement"] = startElement.raw
            }
            if let resultsLimit {
                dict["AXResultsLimit"] = resultsLimit
            }
            if let searchText {
                dict["AXSearchText"] = searchText
            }
            if let visibleOnly {
                dict["AXVisibleOnly"] = visibleOnly
            }
            if let immediateDescendantsOnly {
                dict["AXImmediateDescendantsOnly"] = immediateDescendantsOnly
            }
            return dict as CFDictionary
        }
    }
}

private let kAXUIElementsForSearchPredicateCF = "AXUIElementsForSearchPredicate" as CFString
private let kAXUIElementCountForSearchPredicateCF = "AXUIElementCountForSearchPredicate" as CFString

extension Accessibility.Element {
    /// Execute a server-side search inside the target process using `AXUIElementsForSearchPredicate`.
    public func searchElements(
        matching predicate: Accessibility.SearchPredicate,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> [Accessibility.Element] {
        var result: AnyObject?
        try Accessibility.check(
            AXUIElementCopyParameterizedAttributeValue(
                raw,
                kAXUIElementsForSearchPredicateCF,
                predicate.toCFDictionary(),
                &result
            ),
            file: file,
            line: line
        )
        return try result.flatMap(Accessibility.convertFromAX)
            .orThrow(AccessibilityError(.failure, file: file, line: line))
    }

    /// Count matching elements inside the target process using `AXUIElementCountForSearchPredicate`.
    public func searchElementCount(
        matching predicate: Accessibility.SearchPredicate,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> Int {
        var result: AnyObject?
        try Accessibility.check(
            AXUIElementCopyParameterizedAttributeValue(
                raw,
                kAXUIElementCountForSearchPredicateCF,
                predicate.toCFDictionary(),
                &result
            ),
            file: file,
            line: line
        )
        guard let num = result as? NSNumber else {
            throw AccessibilityError(.failure, file: file, line: line)
        }
        return num.intValue
    }
}
