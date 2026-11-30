import ApplicationServices
import Foundation
import Testing
@testable import AccessibilityControl

@Suite("XMLDumper")
struct XMLDumpTests {
    @Test func escapesSpecialCharactersAndWhitespace() {
        let input = "a&b \"c\" <d> \r\n\t"
        #expect(input.xmlEscaped == "a&amp;b &quot;c&quot; &lt;d&gt; &#13;&#10;&#9;")
    }

    @Test func sanitizesDoubleHyphensInComments() {
        for raw in ["--", "---", "----", "foo--bar---baz"] {
            let comment = raw.asComment
            #expect(comment.hasPrefix("<!-- "))
            #expect(comment.hasSuffix(" -->"))
            let inner = String(comment.dropFirst(5).dropLast(4))
            #expect(!inner.contains("--"))
        }
    }

    @Test func partitionAttributesKeepsNonElementAndHeterogeneousArrays() {
        let el1 = Accessibility.Element.systemWide
        let el2 = Accessibility.Element(pid: getpid())

        let input: [String: Any] = [
            "AXStrings": ["one", "two"],
            "AXEmpty": [Any](),
            "AXMixed": [el1.raw, "not-an-element"] as [Any],
            "AXElementArray": [el1.raw, el2.raw] as [Any],
            "AXSingleElement": el1.raw,
            "AXTitle": "Hello",
        ]

        let (scalar, elements) = XMLDumper.partitionAttributes(input)

        #expect(scalar.map(\.name) == ["AXEmpty", "AXMixed", "AXStrings", "AXTitle"])
        #expect(elements.keys.sorted() == ["AXElementArray", "AXSingleElement"])
        #expect(elements["AXElementArray"]?.count == 2)
        #expect(elements["AXSingleElement"]?.count == 1)
    }

    @Test func formatAttributeUsesStructDescriptionAndEscapes() throws {
        let rawPoint = try #require(CGPoint(x: 10, y: 20).axRaw())
        let formattedPoint = XMLDumper.formatAttribute(name: "AXPosition", value: rawPoint)
        #expect(formattedPoint.hasPrefix("AXPosition=\""))
        #expect(formattedPoint.contains("point"))

        let formattedText = XMLDumper.formatAttribute(name: "AXValue", value: "line1\n\"line2\"")
        #expect(formattedText == "AXValue=\"line1&#10;&quot;line2&quot;\"")
    }

    @Test func dumpRespectsMaxDepthZero() throws {
        var output = ""
        try Accessibility.Element.systemWide.dumpXML(to: &output, maxDepth: 0)
        #expect(output.contains("reached max depth (0 >= 0)"))
    }

    @Test func excludingPIIHidesCustomActionNameAndDescription() {
        func line(_ name: String, excludingPII: Bool, describedAs desc: String?) -> (String, calls: Int) {
            var calls = 0
            var out = ""
            let description: (() -> String)? = desc.map { d in { calls += 1; return d } }
            XMLDumper.writeAction(.init(name), description: description, excludingPII: excludingPII, to: &out)
            return (out, calls)
        }
        let custom = "Name:Pin Someone\nTarget:0x0\nSelector:(null)"

        // Custom action, PII excluded: neither name nor description, and no description lookup.
        let hidden = line(custom, excludingPII: true, describedAs: "Pin Someone")
        #expect(hidden.0 == "<action></action>\n")
        #expect(hidden.calls == 0)

        // Standard actions are kept even when PII is excluded.
        let press = line("AXPress", excludingPII: true, describedAs: "press")
        #expect(press.0 == "<action name=\"AXPress\" description=\"press\"></action>\n")

        // Without the PII flag, custom actions print in full; a nil description is skipped.
        let shown = line(custom, excludingPII: false, describedAs: "Pin Someone")
        #expect(shown.0.contains("description=\"Pin Someone\""))
        #expect(shown.0.contains("name=\"Name:Pin Someone&#10;"))
        #expect(line("AXPress", excludingPII: false, describedAs: nil).0 == "<action name=\"AXPress\"></action>\n")
    }

    @Test func readsAppKitCustomActionDescriptionFromName() {
        let parse = Accessibility.Action.appKitCustomActionDescription
        #expect(parse("Name:Pin\nTarget:0x600000c1e2c0\nSelector:(null)") == "Pin")
        #expect(parse("Name:\nTarget:0x0\nSelector:(null)") == "")
        #expect(parse("Name:Has: colons\nTarget:0x0\nSelector:performAction:") == "Has: colons")
        // Anything else takes the IPC path.
        #expect(parse("AXPress") == nil)
        #expect(parse("Name:Pin") == nil)
        #expect(parse("Name:Two\nlines\nTarget:0x0\nSelector:(null)") == nil)
        #expect(parse("Name:Pin\nSelector:(null)\nTarget:0x0") == nil)
    }

    @Test func retryBudgetGivesUpOnlyOnNamesThatNeverSucceed() {
        let budget = Accessibility.DroppedAttributeRetryBudget(giveUpAfter: 2)
        #expect(budget.shouldRetry("AXSubrole"))
        budget.record("AXSubrole", succeeded: false)
        #expect(budget.shouldRetry("AXSubrole"))
        budget.record("AXSubrole", succeeded: false)
        #expect(!budget.shouldRetry("AXSubrole"))

        // One success keeps a name retried no matter how many failures follow.
        budget.record("AXCustomRotors", succeeded: true)
        for _ in 0..<10 { budget.record("AXCustomRotors", succeeded: false) }
        #expect(budget.shouldRetry("AXCustomRotors"))
    }

    @Test func customActionNamesMayContainUserContent() {
        #expect(!Accessibility.Action.Name("AXPress").mayContainUserContent)
        #expect(Accessibility.Action.Name("Name:Pin\nTarget:0x0\nSelector:(null)").mayContainUserContent)
    }
}
