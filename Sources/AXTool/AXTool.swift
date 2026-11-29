import AccessibilityControl
import AppKit
import ArgumentParser
import Foundation

@main
struct AXTool: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Exercise functionality in BetterSwiftAX.",
        subcommands: [Dump.self, Bench.self]
    )
}

extension AXTool {
    struct Dump: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Dump a running app's accessibility hierarchy as XML."
        )

        @Argument(help: "The bundle identifier of the app to target.")
        var bundleID = "com.apple.MobileSMS"

        @Flag(name: [.customShort("s"), .customLong("no-sections")], help: "Skips dumping sections.")
        var excludeSections = false

        @Flag(name: [.customLong("no-actions")], help: "Skips dumping actions.")
        var excludeActions = false

        @Flag(name: [.customShort("f"), .customLong("fast")], help: "Uses single-IPC AXUIElementCopyHierarchy for a much faster dump.")
        var fast = false

        @Option(name: [.customShort("x"), .customLong("exclude-role")], help: "Skips dumping UI elements with the given role.")
        var excludedRoles = [String]()

        @Option(name: [.customShort("a"), .customLong("exclude-attribute")], help: "Skips dumping the named UI element attribute.")
        var excludedAttributes = Array(XMLDumper.defaultExcludedAttributes)

        @Option(name: [.customShort("d"), .customLong("max-depth")], help: "Skips dumping elements surpassing the specified depth.")
        var maxDepth: Int?

        @Flag(name: [.customShort("p"), .customLong("no-pii")], help: "Attempts to omit PII from the output.")
        var excludingPII = false

        mutating func run() throws {
            guard let runningApp = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
                throw ValidationError("Found no running applications with the bundle identifier \"\(bundleID)\".")
            }
            let app = Accessibility.Element(pid: runningApp.processIdentifier)

            var output = ""
            print("<?xml version=\"1.0\" encoding=\"UTF-8\" ?>", to: &output)

            try app.dumpXML(
                to: &output,
                maxDepth: maxDepth,
                excludingPII: excludingPII,
                excludingElementsWithRoles: Set(excludedRoles),
                excludingAttributes: Set(excludedAttributes),
                includeActions: !excludeActions,
                includeSections: !excludeSections,
                fast: fast
            )
            print(output)
        }
    }

    struct Bench: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Benchmark AX operations against a running app (prints timings & counts only, never content)."
        )

        @Argument(help: "The bundle identifier of the app to target.")
        var bundleID = "com.apple.MobileSMS"

        mutating func run() throws {
            guard Accessibility.isTrusted() else {
                throw ValidationError("Process is not trusted for Accessibility (System Settings -> Privacy & Security -> Accessibility).")
            }
            guard let runningApp = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
                throw ValidationError("Found no running applications with the bundle identifier \"\(bundleID)\".")
            }
            let app = Accessibility.Element(pid: runningApp.processIdentifier)

            func measure(_ label: String, _ block: () throws -> String) {
                let start = CFAbsoluteTimeGetCurrent()
                do {
                    let detail = try block()
                    let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
                    print(String(format: "%-32s %8.2f ms  (%@)", (label as NSString).utf8String!, ms, detail))
                } catch {
                    let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
                    print(String(format: "%-32s %8.2f ms  (error: %@)", (label as NSString).utf8String!, ms, String(describing: error)))
                }
            }

            measure("copyHierarchy (standard attrs)") {
                let res = try app.copyHierarchy(
                    requesting: XMLDumper.defaultFastAttributes,
                    options: .init(arrayAttributes: [kAXChildrenAttribute])
                )
                return "\(res.elementCount) elements"
            }

            measure("dumpXML (fast / 1 IPC)") {
                var sink = ""
                try app.dumpXML(to: &sink, excludingPII: true, fast: true)
                return "\(sink.utf8.count) bytes"
            }

            measure("dumpXML (full / batched IPC)") {
                var sink = ""
                try app.dumpXML(to: &sink, excludingPII: true, fast: false)
                return "\(sink.utf8.count) bytes"
            }

            measure("recursiveChildren()") {
                var count = 0
                for _ in app.recursiveChildren() { count += 1 }
                return "\(count) elements"
            }

            measure("recursivelyFindChild (miss)") {
                let found = app.recursivelyFindChild(withID: "__betterswiftax_bench_nonexistent__")
                return found == nil ? "not found" : "found"
            }
        }
    }
}
