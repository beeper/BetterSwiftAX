import ApplicationServices
import Foundation
import Testing
@testable import AccessibilityControl

@Suite("Element Hashable & Value Semantics")
struct ElementHashableTests {
    @Test func systemWideAndPIDElementsHashConsistently() {
        let a = Accessibility.Element.systemWide
        let b = Accessibility.Element(raw: AXUIElementCreateSystemWide())
        #expect(a == b)
        #expect(a.hashValue == b.hashValue)

        let pid = getpid()
        let p1 = Accessibility.Element(pid: pid)
        let p2 = Accessibility.Element(pid: pid)
        #expect(p1 == p2)
        #expect(p1.hashValue == p2.hashValue)

        var set = Set<Accessibility.Element>()
        set.insert(a)
        set.insert(b)
        set.insert(p1)
        set.insert(p2)
        #expect(set.count == 2)
    }
}

@Suite("Batch Attribute Fetching & Search Predicates")
struct BatchAndSearchTests {
    @Test func decodeMultipleAttributeEntryDistinguishesAXErrorSentinels() throws {
        var code = AXError.attributeUnsupported
        let errVal = try #require(AXValueCreate(.axError, &code))
        let decodedErr = Accessibility.decodeMultipleAttributeEntry(errVal, file: #fileID, line: #line)
        if case .failure(let error) = decodedErr {
            #expect(error.code == .attributeUnsupported)
        } else {
            Issue.record("Expected .failure for AXValue(.axError)")
        }

        let strVal: AnyObject = "AXButton" as NSString
        let decodedOk = Accessibility.decodeMultipleAttributeEntry(strVal, file: #fileID, line: #line)
        if case .success(let value) = decodedOk {
            #expect((value as? String) == "AXButton")
        } else {
            Issue.record("Expected .success for normal string value")
        }

        #expect(Accessibility.decodeOptionalAttribute(errVal, as: String.self) == nil)
        #expect(Accessibility.decodeOptionalAttribute(strVal, as: String.self) == "AXButton")
    }

    @Test func batchFetchEmptyNamesReturnsEmptyWithoutIPC() throws {
        let invalid = Accessibility.Element(pid: -1)
        #expect(try invalid.copyAttributeValues([String]()).isEmpty)
        #expect(try invalid.copyAttributeValues([CFString]()).isEmpty)
        #expect(try invalid.copyPresentAttributeValues([]).isEmpty)
    }

    @Test func batchFetchReportsCallerLocationOnInvalidElement() {
        let invalid = Accessibility.Element(pid: -1)
        let expectedLine = UInt(#line) + 2
        expectCallerLocation(expectedLine: expectedLine) {
            _ = try invalid.fetch(\.role, \.title)
        }
    }

    @Test func searchPredicateSerializesOptions() {
        let root = Accessibility.Element(pid: getpid())
        let single = Accessibility.SearchPredicate(
            searchKeys: ["AXButtonSearchKey"],
            direction: .previous,
            startElement: root,
            resultsLimit: 10,
            searchText: "Send",
            visibleOnly: true,
            immediateDescendantsOnly: false
        )
        let dict = single.toCFDictionary() as NSDictionary
        #expect((dict["AXDirection"] as? String) == "AXDirectionPrevious")
        #expect((dict["AXSearchKey"] as? String) == "AXButtonSearchKey")
        #expect((dict["AXResultsLimit"] as? Int) == 10)
        #expect((dict["AXSearchText"] as? String) == "Send")
        #expect((dict["AXVisibleOnly"] as? Bool) == true)
        #expect((dict["AXImmediateDescendantsOnly"] as? Bool) == false)

        let multi = Accessibility.SearchPredicate(searchKeys: ["AXButtonSearchKey", "AXLinkSearchKey"])
        let multiDict = multi.toCFDictionary() as NSDictionary
        #expect((multiDict["AXSearchKey"] as? [String]) == ["AXButtonSearchKey", "AXLinkSearchKey"])
    }

    @Test func dumpFastRespectsMaxDepthZero() throws {
        var output = ""
        try XMLDumper(maxDepth: 0).dumpFast(.systemWide, to: &output)
        #expect(output == "<!-- ⚠️ reached max depth (0 >= 0) -->\n")
    }

    @Test func xmlEscapedAndCommentSanitizedFastPaths() {
        let clean = "AXStaticText_123"
        #expect(clean.xmlEscaped == clean)
        #expect(clean.xmlCommentSanitized == clean)
        #expect("a-b-c".xmlCommentSanitized == "a-b-c")
        #expect("a--b".xmlCommentSanitized == "a- -b")
        #expect("a&b\"c<d>e\tf\ng\rh".xmlEscaped == "a&amp;b&quot;c&lt;d&gt;e&#9;f&#10;g&#13;h")
    }
}

@Suite("ObserverPool")
struct ObserverPoolTests {
    @Test func poolsObserverPerPIDRunLoopAndModeAndReleasesWhenUnused() throws {
        let pid = getpid()
        weak var weakFirst: Accessibility.Observer?

        do {
            let obs1 = try ObserverPool.shared.observer(pid: pid, on: .current, mode: .common, file: #fileID, line: #line)
            let obs2 = try ObserverPool.shared.observer(pid: pid, on: .current, mode: .common, file: #fileID, line: #line)
            let obsDefaultMode = try ObserverPool.shared.observer(pid: pid, on: .current, mode: .default, file: #fileID, line: #line)

            #expect(obs1 === obs2)
            #expect(obs1 !== obsDefaultMode)
            weakFirst = obs1
        }

        // Once all strong references are dropped, the pooled observer must deallocate cleanly.
        #expect(weakFirst == nil)
    }
}
