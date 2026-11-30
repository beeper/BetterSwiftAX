import ApplicationServices
import Testing
@testable import AccessibilityControl

@Suite("Element(erased:)")
struct ElementTests {
    @Test func acceptsElements() throws {
        let element = try #require(Accessibility.Element(erased: Accessibility.Element.systemWide.raw))
        #expect(element == .systemWide)
    }

    @Test func rejectsNonElements() throws {
        #expect(Accessibility.Element(erased: "string" as CFString) == nil)
        #expect(Accessibility.Element(erased: try #require(CGPoint.zero.axRaw())) == nil)
    }
}

@Suite("dumpProperties")
struct DumpPropertiesTests {
    @Test(.enabled(if: Accessibility.isTrusted(), "needs Accessibility permission"))
    func fallsBackToSingleReadsWhenBatchIsRejected() {
        let element = Accessibility.Element.systemWide
        // The system-wide element rejects AXUIElementCopyMultipleAttributeValues but answers single reads.
        #expect(throws: AccessibilityError.self) {
            try element.copyPresentAttributeValues([kAXRoleAttribute])
        }
        let role = element.dumpProperties().attributes.first { $0.0.value == kAXRoleAttribute }?.1
        #expect((role as? String) == "AXSystemWide")
    }
}

func expectCallerLocation(
    expectedLine: UInt,
    file: StaticString = #fileID,
    operation: () throws -> Void
) {
    do {
        try operation()
        Issue.record("Expected AccessibilityError to be thrown")
    } catch let error as AccessibilityError {
        #expect("\(error.file)" == "\(file)")
        #expect(error.line == expectedLine)
        #expect(!"\(error.file)".hasPrefix("/"))
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}

@Suite("Error call-site locations")
struct ErrorLocationTests {
    @Test func windowUsesFileIDAndCallerLine() {
        let expectedLine = UInt(#line) + 2
        expectCallerLocation(expectedLine: expectedLine) {
            _ = try Accessibility.Element.systemWide.window()
        }
    }

    @Test func elementMethodsReportCallerLocation() {
        let invalid = Accessibility.Element(pid: -1)

        let timeoutLine = UInt(#line) + 2
        expectCallerLocation(expectedLine: timeoutLine) {
            try invalid.setMessagingTimeout(-5)
        }

        let actionsLine = UInt(#line) + 2
        expectCallerLocation(expectedLine: actionsLine) {
            _ = try invalid.supportedActions()
        }

        let attrsLine = UInt(#line) + 2
        expectCallerLocation(expectedLine: attrsLine) {
            _ = try invalid.supportedAttributes()
        }

        let paramAttrsLine = UInt(#line) + 2
        expectCallerLocation(expectedLine: paramAttrsLine) {
            _ = try invalid.supportedParameterizedAttributes()
        }
    }

    @Test func parameterizedAttributeReportsCallerLocation() {
        let invalid = Accessibility.Element(pid: -1)
        let attr = invalid.parameterizedAttribute(
            Accessibility.ParameterizedAttribute<Int, String>.Name("AXNonExistentParameterizedAttr")
        )

        let callLine = UInt(#line) + 2
        expectCallerLocation(expectedLine: callLine) {
            _ = try attr(0)
        }
    }
}

@Suite("Breadth-first traversal")
struct TraversalTests {
    @Test func visitsInBreadthFirstOrderAndSupportsMultiPassIteration() {
        let tree: [Int: [Int]] = [
            0: [1, 2],
            1: [3, 4],
            2: [5],
            3: [],
            4: [6],
            5: [],
            6: [],
        ]

        let seq = breadthFirstTraverse(root: 0, maxTraversalComplexity: 100) { tree[$0] }
        let firstPass = Array(seq)
        let secondPass = Array(seq)

        #expect(firstPass == [0, 1, 2, 3, 4, 5, 6])
        #expect(secondPass == [0, 1, 2, 3, 4, 5, 6])
    }

    @Test func enforcesComplexityBudgetOnCyclesAndResetsAcrossPasses() {
        var limitHits = 0
        let seq = breadthFirstTraverse(
            root: 0,
            maxTraversalComplexity: 5,
            onLimitReached: { _, _ in limitHits += 1 }
        ) { node in
            [node + 1]
        }

        #expect(Array(seq) == [0, 1, 2, 3, 4])
        #expect(Array(seq) == [0, 1, 2, 3, 4])
        #expect(limitHits == 2)
    }

    @Test func handlesWideTreeWithQueueCompaction() {
        let children = Array(1...250)
        let seq = breadthFirstTraverse(root: 0, maxTraversalComplexity: 500) { node in
            node == 0 ? children : []
        }

        #expect(Array(seq) == [0] + children)
    }

    /// Complete tree of the given depth and fanout, labelled in BFS order (root 0).
    private static func completeTree(depth: Int, fanout: Int) -> [Int: [Int]] {
        var tree: [Int: [Int]] = [:]
        var level = [0]
        var next = 1
        for _ in 0..<depth {
            var newLevel: [Int] = []
            for node in level {
                tree[node] = Array(next..<(next + fanout))
                newLevel += tree[node]!
                next += fanout
            }
            level = newLevel
        }
        for node in level { tree[node] = [] }
        return tree
    }

    @Test(arguments: [1, 2, Int.max])
    func deferredExpansionPreservesBreadthFirstOrder(expansionBatch: Int) {
        let tree = Self.completeTree(depth: 4, fanout: 3)
        let seq = breadthFirstTraverse(root: 0, maxTraversalComplexity: 1_000, expansionBatch: expansionBatch) { tree[$0] }
        #expect(Array(seq) == Array(0..<tree.count))
    }

    @Test func prefixOnlyExpandsWhatItNeeds() {
        let tree = Self.completeTree(depth: 4, fanout: 3)
        var expansions = 0
        let unbounded = breadthFirstTraverse(root: 0, maxTraversalComplexity: 1_000, expansionBatch: .max) { node -> [Int]? in
            expansions += 1
            return tree[node]
        }
        // Expand [0] → 1...3, [1,2,3] → 4...12, [4...12] → 13...39. That's 13 expansions for 25 nodes,
        // where expanding every yielded node would cost 25.
        #expect(Array(unbounded.prefix(25)) == Array(0..<25))
        #expect(expansions == 13)

        // The default expands one at a time: 25 nodes are reachable after expanding 0...7.
        expansions = 0
        let byDefault = breadthFirstTraverse(root: 0, maxTraversalComplexity: 1_000) { node -> [Int]? in
            expansions += 1
            return tree[node]
        }
        #expect(Array(byDefault.prefix(25)) == Array(0..<25))
        #expect(expansions == 8)
    }

    @Test(arguments: [1, Int.max])
    func deferredExpansionHonorsComplexityBudget(expansionBatch: Int) {
        let tree = Self.completeTree(depth: 4, fanout: 3)
        var limitHits = 0
        let seq = breadthFirstTraverse(
            root: 0,
            maxTraversalComplexity: 7,
            expansionBatch: expansionBatch,
            onLimitReached: { _, _ in limitHits += 1 }
        ) { tree[$0] }
        // Same nodes a one-at-a-time BFS yields before spending its budget of 7 expansions.
        #expect(Array(seq) == Array(0..<7))
        #expect(limitHits == 1)
    }
}
