import ApplicationServices
import Foundation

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

private enum CachedSearchNames {
    static let elementsForSearchPredicate = Accessibility.Names.ParameterizedAttributeName<CFDictionary, [Accessibility.Element]>("AXUIElementsForSearchPredicate")
    static let elementCountForSearchPredicate = Accessibility.Names.ParameterizedAttributeName<CFDictionary, Int>("AXUIElementCountForSearchPredicate")
}

extension Accessibility.Names {
    var elementsForSearchPredicate: ParameterizedAttributeName<CFDictionary, [Accessibility.Element]> {
        CachedSearchNames.elementsForSearchPredicate
    }
    var elementCountForSearchPredicate: ParameterizedAttributeName<CFDictionary, Int> {
        CachedSearchNames.elementCountForSearchPredicate
    }
}

extension Accessibility.Element {
    /// Execute a server-side search inside the target process using `AXUIElementsForSearchPredicate`.
    ///
    /// Note: call this on a container that advertises `"AXUIElementsForSearchPredicate"` in
    /// `supportedParameterizedAttributes()` (typically `AXWebArea`, `AXScrollArea`, or `AXWindow`),
    /// not on the root `AXApplication` element.
    public func searchElements(
        matching predicate: Accessibility.SearchPredicate,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> [Accessibility.Element] {
        var result: AnyObject?
        try Accessibility.check(
            AXUIElementCopyParameterizedAttributeValue(
                raw,
                CachedSearchNames.elementsForSearchPredicate.cfValue,
                predicate.toCFDictionary(),
                &result
            ),
            file: file,
            line: line
        )
        guard let result else { return [] }
        return try Accessibility.convertFromAX(result)
            .orThrow(AccessibilityError(.failure, file: file, line: line))
    }

    /// Count matching elements inside the target process using `AXUIElementCountForSearchPredicate`.
    public func searchElementCount(
        matching predicate: Accessibility.SearchPredicate,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> Int {
        try self.elementCountForSearchPredicate(predicate.toCFDictionary(), file: file, line: line)
    }
}
