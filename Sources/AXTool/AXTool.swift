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

func resolveTargetPID(bundleID: String, pid: pid_t?) throws -> pid_t {
    if let pid {
        guard NSRunningApplication(processIdentifier: pid) != nil else {
            throw ValidationError("Found no running application with pid \(pid).")
        }
        return pid
    }
    guard let runningApp = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
        throw ValidationError("Found no running applications with the bundle identifier \"\(bundleID)\".")
    }
    return runningApp.processIdentifier
}

extension AXTool {
    struct Dump: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Dump a running app's accessibility hierarchy as XML."
        )

        @Argument(help: "The bundle identifier of the app to target.")
        var bundleID = "com.apple.MobileSMS"

        @Option(name: [.customLong("pid")], help: "Target this process ID instead of the first app matching the bundle identifier (use for a separate instance launched with `open -n`).")
        var pid: pid_t?

        @Flag(name: [.customShort("s"), .customLong("no-sections")], help: "Skips dumping sections.")
        var excludeSections = false

        @Flag(name: [.customLong("no-actions")], help: "Skips dumping actions.")
        var excludeActions = false

        @Flag(name: [.customLong("adaptive-retry")], inversion: .prefixedNo, help: "Stops retrying attributes the batch fetch keeps dropping (see XMLDumper.adaptiveDroppedAttributeRetry).")
        var adaptiveRetry = true

        @Flag(name: [.customShort("f"), .customLong("fast")], help: "Dumps only a standard attribute set (no actions or sections), much faster.")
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
            let app = Accessibility.Element(pid: try resolveTargetPID(bundleID: bundleID, pid: pid))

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
                fast: fast,
                adaptiveDroppedAttributeRetry: adaptiveRetry
            )
            print(output)
        }
    }
}
