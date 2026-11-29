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

private func resolveTargetPID(bundleID: String, pid: pid_t?) throws -> pid_t {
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

        @Option(name: [.customLong("pid")], help: "Target this process ID instead of the first app matching the bundle identifier (use for a separate instance launched with `open -n`).")
        var pid: pid_t?

        @Option(name: [.customShort("n"), .customLong("iterations")], help: "Number of timed iterations per benchmark (reports median, min, max).")
        var iterations = 3

        @Option(name: [.customShort("w"), .customLong("warmup")], help: "Number of warmup iterations before timing.")
        var warmup = 1

        mutating func run() throws {
            guard Accessibility.isTrusted() else {
                throw ValidationError("Process is not trusted for Accessibility (System Settings -> Privacy & Security -> Accessibility).")
            }
            let pid = try resolveTargetPID(bundleID: bundleID, pid: self.pid)
            let app = Accessibility.Element(pid: pid)
            let iters = max(1, iterations)
            let warmups = max(0, warmup)

            // Collect a sample of elements once up front for per-element & hit-search benchmarks
            // (never prints any attribute values or identifiers).
            let sampleElements = Array(app.recursiveChildren().prefix(50))
            var midHitID: String?
            if !sampleElements.isEmpty {
                for elt in sampleElements.dropFirst(sampleElements.count / 2) {
                    if let id = try? elt.identifier(), !id.isEmpty {
                        midHitID = id
                        break
                    }
                }
            }

            print("Target: \(bundleID) (pid=\(pid), warmup=\(warmups), iterations=\(iters))")
            func pad(_ s: String, _ width: Int, left: Bool = false) -> String {
                let fill = String(repeating: " ", count: max(0, width - s.count))
                return left ? s + fill : fill + s
            }
            print("\(pad("Benchmark", 38, left: true)) \(pad("Median", 10)) \(pad("Min", 10)) \(pad("Max", 10))  Detail")
            print(String(repeating: "-", count: 88))

            func measure(_ label: String, _ block: () throws -> String) {
                for _ in 0..<warmups {
                    _ = try? block()
                }
                var samples: [Double] = []
                samples.reserveCapacity(iters)
                var lastDetail = ""
                var lastError: Error?
                for _ in 0..<iters {
                    let start = CFAbsoluteTimeGetCurrent()
                    do {
                        lastDetail = try block()
                    } catch {
                        lastError = error
                    }
                    samples.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
                }
                samples.sort()
                let median = samples[samples.count / 2]
                let minVal = samples.first ?? 0
                let maxVal = samples.last ?? 0
                let detail = lastError.map { "error: \(String(describing: $0))" } ?? lastDetail
                print(String(
                    format: "%-38s %7.2f ms %7.2f ms %7.2f ms  (%@)",
                    (label as NSString).utf8String!, median, minVal, maxVal, detail
                ))
            }

            // 1. Single-element multi-attribute reads (A/B)
            measure("5x single-attr IPC x \(sampleElements.count) elts") {
                var hits = 0
                for elt in sampleElements {
                    if (try? elt.role()) != nil { hits += 1 }
                    if (try? elt.subrole()) != nil { hits += 1 }
                    if (try? elt.identifier()) != nil { hits += 1 }
                    if (try? elt.position()) != nil { hits += 1 }
                    if (try? elt.size()) != nil { hits += 1 }
                }
                return "\(hits) values"
            }

            measure("batched fetchOptional x \(sampleElements.count) elts") {
                var hits = 0
                for elt in sampleElements {
                    if let (r, sr, pos, sz) = try? elt.fetchOptional(\.role, \.subrole, \.position, \.size) {
                        if r != nil { hits += 1 }
                        if sr != nil { hits += 1 }
                        if pos != nil { hits += 1 }
                        if sz != nil { hits += 1 }
                    }
                }
                return "\(hits) values (4 attrs/IPC)"
            }

            if #available(macOS 14.0, *) {
                measure("batched fetchManyOptional x \(sampleElements.count) elts") {
                    var hits = 0
                    for elt in sampleElements {
                        if let (r, sr, id, pos, sz) = try? elt.fetchManyOptional(\.role, \.subrole, \.identifier, \.position, \.size) {
                            if r != nil { hits += 1 }
                            if sr != nil { hits += 1 }
                            if id != nil { hits += 1 }
                            if pos != nil { hits += 1 }
                            if sz != nil { hits += 1 }
                        }
                    }
                    return "\(hits) values (5 attrs/IPC)"
                }
            }

            measure("dumpProperties() x \(sampleElements.count) elts") {
                var attrCount = 0
                for elt in sampleElements {
                    attrCount += elt.dumpProperties().attributes.count
                }
                return "\(attrCount) attrs"
            }

            // 2. Hierarchy snapshots & local lookup speed
            var cachedHierarchy: Accessibility.HierarchyResult?
            measure("copyHierarchy (standard attrs)") {
                let res = try app.copyHierarchy(
                    requesting: XMLDumper.defaultFastAttributes,
                    options: .init(arrayAttributes: [kAXChildrenAttribute])
                )
                cachedHierarchy = res
                return "\(res.elementCount) elements"
            }

            measure("copyHierarchy (maxArr=50, trunc)") {
                let res = try app.copyHierarchy(
                    requesting: XMLDumper.defaultFastAttributes,
                    options: .init(arrayAttributes: [kAXChildrenAttribute], maxArrayCount: 50, truncateStrings: true)
                )
                return "\(res.elementCount) elements"
            }

            if let hierarchy = cachedHierarchy {
                measure("HierarchyResult in-memory walk") {
                    let cfRole = kAXRoleAttribute as CFString
                    let cfChildren = kAXChildrenAttribute as CFString
                    var visited = Set<Accessibility.Element>()
                    var roles = 0
                    func walk(_ elt: Accessibility.Element) {
                        guard visited.insert(elt).inserted else { return }
                        guard let snap = hierarchy.snapshot(for: elt) else { return }
                        if snap.entry(for: cfRole)?.stringValue != nil { roles += 1 }
                        for child in snap.entry(for: cfChildren)?.elementValues ?? [] {
                            walk(child)
                        }
                    }
                    walk(app)
                    return "\(visited.count) nodes, \(roles) roles"
                }
            }

            // 3. XML dumping
            measure("dumpXML (full / batched IPC)") {
                var sink = ""
                try app.dumpXML(to: &sink, excludingPII: true, fast: false)
                return "\(sink.utf8.count) bytes"
            }

            measure("dumpXML (full, no actions/sections)") {
                var sink = ""
                try app.dumpXML(to: &sink, excludingPII: true, includeActions: false, includeSections: false, fast: false)
                return "\(sink.utf8.count) bytes"
            }

            measure("dumpXML (fast / 1 IPC)") {
                var sink = ""
                try app.dumpXML(to: &sink, excludingPII: true, fast: true)
                return "\(sink.utf8.count) bytes"
            }

            measure("dumpXML (fast, maxArr=50, trunc)") {
                var sink = ""
                try app.dumpXML(to: &sink, excludingPII: true, fast: true, maxArrayCount: 50, truncateStrings: true)
                return "\(sink.utf8.count) bytes"
            }

            // 4. Tree traversal & search
            measure("recursiveChildren() (full)") {
                var count = 0
                for _ in app.recursiveChildren() { count += 1 }
                return "\(count) elements"
            }

            measure("recursiveChildren() (first 25)") {
                var count = 0
                for _ in app.recursiveChildren().prefix(25) { count += 1 }
                return "\(count) elements"
            }

            measure("recursivelyFindChild (miss)") {
                let found = app.recursivelyFindChild(withID: "__betterswiftax_bench_nonexistent__")
                return found == nil ? "not found" : "found"
            }

            if let hitID = midHitID {
                measure("recursivelyFindChild (mid-tree hit)") {
                    let found = app.recursivelyFindChild(withID: hitID)
                    return found != nil ? "found" : "not found"
                }
            }

            let searchPredicateName = "AXUIElementsForSearchPredicate"
            var searchTarget: (element: Accessibility.Element, role: String)?
            for elt in app.recursiveChildren().prefix(200) {
                if let paramAttrs = try? elt.supportedParameterizedAttributes(),
                   paramAttrs.contains(where: { $0.name.value == searchPredicateName }) {
                    let role = (try? elt.role()) ?? "AXUnknown"
                    searchTarget = (elt, role)
                    break
                }
            }
            if let target = searchTarget {
                measure("searchElements (AXButton, limit 20)") {
                    let found = try target.element.searchElements(
                        matching: .init(searchKeys: ["AXButtonSearchKey"], resultsLimit: 20)
                    )
                    return "\(found.count) elements on \(target.role)"
                }
            } else {
                print("\(pad("searchElements (AXButton, limit 20)", 38, left: true)) \(pad("-", 10)) \(pad("-", 10)) \(pad("-", 10))  (skipped: no \(searchPredicateName) container)")
            }

            // 5. Observer setup/teardown (A/B) across distinct elements so the same (element, notification)
            // isn't rejected with .notificationAlreadyRegistered on the pooled observer.
            let observerTargets = Array(sampleElements.prefix(20))
            measure("\(observerTargets.count)x unpooled AXObserver add+cancel") {
                var tokens: [Accessibility.Observer.Token] = []
                tokens.reserveCapacity(observerTargets.count)
                for target in observerTargets {
                    let obs = try Accessibility.Observer(pid: pid)
                    if let tok = try? obs.observe(.uiElementDestroyed, for: target, callback: { _ in }) {
                        tokens.append(tok)
                    }
                }
                for tok in tokens { tok.cancel() }
                return "\(tokens.count) tokens"
            }

            measure("\(observerTargets.count)x pooled element.observe+cancel") {
                var tokens: [Accessibility.Observer.Token] = []
                tokens.reserveCapacity(observerTargets.count)
                for target in observerTargets {
                    if let tok = try? target.observe(.uiElementDestroyed, callback: { _ in }) {
                        tokens.append(tok)
                    }
                }
                for tok in tokens { tok.cancel() }
                return "\(tokens.count) tokens"
            }
        }
    }
}
