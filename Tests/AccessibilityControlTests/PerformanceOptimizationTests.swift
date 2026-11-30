import AppKit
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

    @Test func decodeMultipleAttributeEntryTreatsCFNullAsNoValue() {
        let null: AnyObject = kCFNull
        if case .failure(let error) = Accessibility.decodeMultipleAttributeEntry(null, file: #fileID, line: #line) {
            #expect(error.code == .noValue)
        } else {
            Issue.record("Expected .failure(.noValue) for kCFNull")
        }
        // An `Any`-typed attribute would accept NSNull as a value, so this is the case that matters.
        #expect(Accessibility.decodeOptionalAttribute(null, as: Any.self) == nil)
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

    private static var finderPID: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier
    }

    @Test(.enabled(if: Accessibility.isTrusted() && finderPID != nil, "needs Accessibility permission and Finder"))
    func duplicateSubscriptionsSucceedAndCancelIndependently() throws {
        // A single AXObserver rejects a second registration of the same (element, notification) with
        // notificationAlreadyRegistered; the pool must not surface that to callers.
        let app = Accessibility.Element(pid: try #require(Self.finderPID))
        let first = try app.observe(.focusedWindowChanged) { _ in }
        let second = try app.observe(.focusedWindowChanged) { _ in }

        // Cancelling the pooled registration frees it on the shared observer (same run loop, so the
        // removal is synchronous) without touching the dedicated one.
        first.cancel()
        let third = try app.observe(.focusedWindowChanged) { _ in }
        second.cancel()
        third.cancel()
    }
}

@Suite("Cached Names, Scoped Timeouts, and CFDictionary Snapshot Lookups")
struct AdditionalPerfTests {
    @Test func standardNamesReusePreBridgedCFStringInstances() {
        let a = Accessibility.Names().role.cfValue
        let b = Accessibility.Names().role.cfValue
        #expect(Unmanaged.passUnretained(a).toOpaque() == Unmanaged.passUnretained(b).toOpaque())

        let p1 = Accessibility.Names().position.cfValue
        let p2 = Accessibility.Names().position.cfValue
        #expect(Unmanaged.passUnretained(p1).toOpaque() == Unmanaged.passUnretained(p2).toOpaque())
    }

    @Test func withMessagingTimeoutRunsBodyAndReportsErrorsAtCallerLocation() throws {
        let current = Accessibility.Element(pid: getpid())
        let result = try current.withMessagingTimeout(0.25) { 42 }
        #expect(result == 42)

        let expectedLine = UInt(#line) + 2
        expectCallerLocation(expectedLine: expectedLine) {
            _ = try current.withMessagingTimeout(-1) { 0 }
        }
    }

    @Test func hierarchyResultCFDictionaryLookupsWorkDirectly() throws {
        let root = Accessibility.Element(pid: getpid())
        let child = Accessibility.Element.systemWide
        let perElement: NSDictionary = [
            kAXRoleAttribute: ["value": "AXApplication"] as NSDictionary,
            kAXChildrenAttribute: ["value": [child.raw] as NSArray, "count": 5] as NSDictionary,
            kAXTitleAttribute: ["error": NSNumber(value: AXError.noValue.rawValue)] as NSDictionary,
        ]
        let incompleteDict: NSDictionary = ["incmplt": true]
        var keyCallbacks = kCFTypeDictionaryKeyCallBacks
        var valueCallbacks = kCFTypeDictionaryValueCallBacks
        let raw = try #require(CFDictionaryCreateMutable(nil, 2, &keyCallbacks, &valueCallbacks))
        CFDictionarySetValue(raw, Unmanaged.passUnretained(root.raw).toOpaque(), Unmanaged.passUnretained(perElement).toOpaque())
        CFDictionarySetValue(raw, Unmanaged.passUnretained(child.raw).toOpaque(), Unmanaged.passUnretained(incompleteDict).toOpaque())

        let hierarchy = Accessibility.HierarchyResult(raw: raw as NSDictionary)
        let snap = try #require(hierarchy.snapshot(for: root))
        #expect(!snap.isIncomplete)
        #expect(snap.entry(for: kAXRoleAttribute)?.stringValue == "AXApplication")
        #expect(snap.entry(for: kAXChildrenAttribute as CFString)?.elementValues == [child])
        #expect(snap.entry(for: kAXChildrenAttribute as CFString)?.count == 5)
        #expect(snap.entry(for: kAXTitleAttribute)?.isError == true)
        #expect(snap.entry(for: kAXTitleAttribute)?.error == .noValue)

        let childSnap = try #require(hierarchy.snapshot(for: child))
        #expect(childSnap.isIncomplete)

        // dumpFast's bounded mode reads complete snapshots directly and falls back for incomplete or
        // missing ones instead of printing an empty <AXUnknown>.
        var fetched: [Accessibility.Element] = []
        let fetch: (Accessibility.Element) -> [String: AnyObject]? = { element in
            fetched.append(element)
            return [kAXRoleAttribute: "AXGroup" as NSString]
        }
        let rootValues = XMLDumper.snapshotAttributes(in: hierarchy, for: root, orFetch: fetch)
        #expect((rootValues?[kAXRoleAttribute] as? String) == "AXApplication")
        #expect(fetched.isEmpty)

        let childValues = XMLDumper.snapshotAttributes(in: hierarchy, for: child, orFetch: fetch)
        #expect((childValues?[kAXRoleAttribute] as? String) == "AXGroup")
        let missing = Accessibility.Element(pid: -1)
        _ = XMLDumper.snapshotAttributes(in: hierarchy, for: missing, orFetch: fetch)
        #expect(fetched == [child, missing])
    }

    @Test func variadicFetchManyReportsCallerLocationOnInvalidElement() {
        if #available(macOS 14.0, *) {
            let invalid = Accessibility.Element(pid: -1)
            let expectedLine = UInt(#line) + 2
            expectCallerLocation(expectedLine: expectedLine) {
                _ = try invalid.fetchMany(\.role, \.title, \.identifier, \.position, \.size, \.isEnabled)
            }
        }
    }
}
