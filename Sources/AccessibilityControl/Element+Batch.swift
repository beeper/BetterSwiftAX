import ApplicationServices
import Foundation

// MARK: - Batch Attribute Fetching (AXUIElementCopyMultipleAttributeValues)

extension Accessibility {
    /// Decodes one element from an `AXUIElementCopyMultipleAttributeValues` result array.
    /// When `AXCopyMultipleAttributeOptions` does not include `.stopOnError`, failed attributes
    /// are represented as an `AXValue` of type `.axError`. The header also allows `kCFNull` in a
    /// slot; it decodes as `.noValue`, matching what `AXUIElementCopyAttributeValue` reports.
    @inline(__always)
    internal static func decodeMultipleAttributeEntry(
        _ raw: AnyObject,
        file: StaticString,
        line: UInt
    ) -> Result<AnyObject, AccessibilityError> {
        let typeID = CFGetTypeID(raw)
        if typeID == CFNullGetTypeID() {
            return .failure(AccessibilityError(.noValue, file: file, line: line))
        }
        if typeID == AXValueGetTypeID() {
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
        let value = try decodeMultipleAttributeEntry(raw, file: file, line: line).get()
        return try (convertFromAX(value) as T?).orThrow(AccessibilityError(.failure, file: file, line: line))
    }

    @inline(__always)
    internal static func decodeOptionalAttribute<T>(
        _ raw: AnyObject,
        as _: T.Type
    ) -> T? {
        guard case .success(let value) = decodeMultipleAttributeEntry(raw, file: #fileID, line: #line) else { return nil }
        return convertFromAX(value)
    }
}

extension Accessibility {
    /// Remembers, across many `copyPresentAttributeValues` calls (e.g. one XML dump), which dropped
    /// attribute names are worth retrying one IPC at a time.
    ///
    /// A name is no longer retried once `giveUpAfter` retries of it have failed without a single
    /// success. Names that ever succeed are always retried. On Messages most dropped names never
    /// succeed (2,000+ wasted IPCs per dump) while a few always do, so output is unchanged there,
    /// but an app that answers a name only on a few late elements would lose those values.
    public final class DroppedAttributeRetryBudget {
        public let giveUpAfter: Int
        private var failures: [String: Int] = [:]

        public init(giveUpAfter: Int = 8) {
            self.giveUpAfter = giveUpAfter
        }

        func shouldRetry(_ name: String) -> Bool {
            failures[name, default: 0] < giveUpAfter
        }

        func record(_ name: String, succeeded: Bool) {
            // A success pins the name as always worth retrying.
            failures[name] = succeeded ? .min : failures[name, default: 0] + 1
        }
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
        var results: [Result<AnyObject, AccessibilityError>] = []
        results.reserveCapacity(attributeNames.count)
        try forEachAttributeValue(attributeNames, options: options, file: file, line: line) { _, result in
            results.append(result)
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
        var results: [String: Result<AnyObject, AccessibilityError>] = [:]
        results.reserveCapacity(attributeNames.count)
        try forEachAttributeValue(attributeNames, options: options, file: file, line: line) { index, result in
            results[attributeNames[index]] = result
        }
        return results
    }

    /// Fetch multiple attributes in a single IPC round-trip, returning only attributes that succeeded.
    ///
    /// Some apps (e.g. Messages) answer the batch with `noValue` for attributes that a single
    /// `AXUIElementCopyAttributeValue` returns fine (AXCustomRotors, text ranges), so names in
    /// `attributeNames` that the batch reports as `noValue` are retried one IPC each.
    /// `extraNames` ride along in the same batch but are never retried — use it for attributes
    /// the element may not list (e.g. AXSections), where `noValue` is the expected answer.
    ///
    /// Pass a `retryBudget` to skip retries for names it has given up on (see
    /// `Accessibility.DroppedAttributeRetryBudget`); `nil` retries every dropped name.
    public func copyPresentAttributeValues(
        _ attributeNames: [String],
        alsoFetching extraNames: [String] = [],
        retryBudget: Accessibility.DroppedAttributeRetryBudget? = nil,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> [String: AnyObject] {
        let allNames = extraNames.isEmpty ? attributeNames : attributeNames + extraNames
        var results: [String: AnyObject] = [:]
        results.reserveCapacity(allNames.count)
        var dropped: [String] = []
        try forEachAttributeValue(allNames, options: [], file: file, line: line) { index, result in
            switch result {
            case .success(let value):
                results[allNames[index]] = value
            case .failure(let error) where error.code == .noValue && index < attributeNames.count:
                dropped.append(allNames[index])
            case .failure:
                break
            }
        }
        for name in dropped where retryBudget?.shouldRetry(name) ?? true {
            var value: AnyObject?
            let succeeded = AXUIElementCopyAttributeValue(raw, name as CFString, &value) == .success && value != nil
            if succeeded { results[name] = value }
            retryBudget?.record(name, succeeded: succeeded)
        }
        return results
    }

    /// Single-IPC batch fetch, calling `body` with each positional decoded entry.
    private func forEachAttributeValue<Name>(
        _ attributeNames: [Name],
        options: AXCopyMultipleAttributeOptions,
        file: StaticString,
        line: UInt,
        _ body: (Int, Result<AnyObject, AccessibilityError>) -> Void
    ) throws {
        guard !attributeNames.isEmpty else { return }
        let rawValues = try copyRawAttributeValues(attributeNames as CFArray, options: options, file: file, line: line)
        for index in 0..<min(attributeNames.count, CFArrayGetCount(rawValues)) {
            body(index, Accessibility.decodeMultipleAttributeEntry(cfArrayObject(rawValues, at: index), file: file, line: line))
        }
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
            try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: 0), as: N0.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: 1), as: N1.AttributeValue.self, file: file, line: line)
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
            try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: 0), as: N0.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: 1), as: N1.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: 2), as: N2.AttributeValue.self, file: file, line: line)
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
            try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: 0), as: N0.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: 1), as: N1.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: 2), as: N2.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: 3), as: N3.AttributeValue.self, file: file, line: line)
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
            try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: 0), as: N0.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: 1), as: N1.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: 2), as: N2.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: 3), as: N3.AttributeValue.self, file: file, line: line),
            try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: 4), as: N4.AttributeValue.self, file: file, line: line)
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
            Accessibility.decodeOptionalAttribute(cfArrayObject(arr, at: 0), as: N0.AttributeValue.self),
            Accessibility.decodeOptionalAttribute(cfArrayObject(arr, at: 1), as: N1.AttributeValue.self)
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
            Accessibility.decodeOptionalAttribute(cfArrayObject(arr, at: 0), as: N0.AttributeValue.self),
            Accessibility.decodeOptionalAttribute(cfArrayObject(arr, at: 1), as: N1.AttributeValue.self),
            Accessibility.decodeOptionalAttribute(cfArrayObject(arr, at: 2), as: N2.AttributeValue.self)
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
            Accessibility.decodeOptionalAttribute(cfArrayObject(arr, at: 0), as: N0.AttributeValue.self),
            Accessibility.decodeOptionalAttribute(cfArrayObject(arr, at: 1), as: N1.AttributeValue.self),
            Accessibility.decodeOptionalAttribute(cfArrayObject(arr, at: 2), as: N2.AttributeValue.self),
            Accessibility.decodeOptionalAttribute(cfArrayObject(arr, at: 3), as: N3.AttributeValue.self)
        )
    }

    @available(macOS 14.0, *)
    private static func cfNames<First: AccessibilityAttributeName, each Rest: AccessibilityAttributeName>(
        _ first: KeyPath<Accessibility.Names, First>,
        _ rest: repeat KeyPath<Accessibility.Names, each Rest>
    ) -> [CFString] {
        let names = Accessibility.Names()
        var cfNames: [CFString] = [names[keyPath: first].cfValue]
        for key in repeat each rest {
            cfNames.append(names[keyPath: key].cfValue)
        }
        return cfNames
    }

    /// Fetch any number (1+) of typed attributes in a single IPC round-trip (macOS 14+).
    @available(macOS 14.0, *)
    public func fetchMany<First: AccessibilityAttributeName, each Rest: AccessibilityAttributeName>(
        _ first: KeyPath<Accessibility.Names, First>,
        _ rest: repeat KeyPath<Accessibility.Names, each Rest>,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> (First.AttributeValue, repeat (each Rest).AttributeValue) {
        let arr = try fetchRawCFArray(Self.cfNames(first, repeat each rest), options: .stopOnError, file: file, line: line)
        var index = 0
        func next<T>(_ type: T.Type) throws -> T {
            defer { index += 1 }
            return try Accessibility.decodeTypedAttribute(cfArrayObject(arr, at: index), as: type, file: file, line: line)
        }
        return (try next(First.AttributeValue.self), repeat try next((each Rest).AttributeValue.self))
    }

    /// Fetch any number (1+) of optional typed attributes in a single IPC round-trip (macOS 14+).
    /// Missing or unsupported attributes decode as `nil` instead of throwing.
    @available(macOS 14.0, *)
    public func fetchManyOptional<First: AccessibilityAttributeName, each Rest: AccessibilityAttributeName>(
        _ first: KeyPath<Accessibility.Names, First>,
        _ rest: repeat KeyPath<Accessibility.Names, each Rest>,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> (First.AttributeValue?, repeat (each Rest).AttributeValue?) {
        let arr = try fetchRawCFArray(Self.cfNames(first, repeat each rest), options: [], file: file, line: line)
        var index = 0
        func next<T>(_ type: T.Type) -> T? {
            defer { index += 1 }
            return Accessibility.decodeOptionalAttribute(cfArrayObject(arr, at: index), as: type)
        }
        return (next(First.AttributeValue.self), repeat next((each Rest).AttributeValue.self))
    }
}
