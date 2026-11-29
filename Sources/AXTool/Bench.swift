import AccessibilityControl
import AppKit
import ArgumentParser
import Foundation

extension AXTool {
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
            let pid: pid_t
            if let requested = self.pid {
                guard NSRunningApplication(processIdentifier: requested) != nil else {
                    throw ValidationError("Found no running application with pid \(requested).")
                }
                pid = requested
            } else {
                guard let runningApp = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
                    throw ValidationError("Found no running applications with the bundle identifier \"\(bundleID)\".")
                }
                pid = runningApp.processIdentifier
            }
            let app = Accessibility.Element(pid: pid)
            let iters = max(1, iterations)
            let warmups = max(0, warmup)

            // Collect a sample of elements once up front for per-element & hit-search benchmarks
            // (never prints any attribute values or identifiers).
            let sampleElements = Array(app.recursiveChildren().prefix(50))
            var midHitID: String?
            for elt in sampleElements.dropFirst(sampleElements.count / 2) {
                if let id = try? elt.identifier(), !id.isEmpty {
                    midHitID = id
                    break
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
                let detail = lastError.map { "error: \(String(describing: $0))" } ?? lastDetail
                print(String(
                    format: "%-38s %7.2f ms %7.2f ms %7.2f ms  (%@)",
                    (label as NSString).utf8String!, samples[samples.count / 2], samples.first!, samples.last!, detail
                ))
            }

            // 1. Per-element attribute reads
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

            measure("dumpProperties() x \(sampleElements.count) elts") {
                var attrCount = 0
                for elt in sampleElements {
                    attrCount += elt.dumpProperties().attributes.count
                }
                return "\(attrCount) attrs"
            }

            // 2. XML dumping
            measure("dumpXML (full)") {
                var sink = ""
                try app.dumpXML(to: &sink, excludingPII: true)
                return "\(sink.utf8.count) bytes"
            }

            measure("dumpXML (full, no actions/sections)") {
                var sink = ""
                try app.dumpXML(to: &sink, excludingPII: true, includeActions: false, includeSections: false)
                return "\(sink.utf8.count) bytes"
            }

            // 3. Tree traversal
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

            // 4. Observer setup/teardown across distinct elements.
            let observerTargets = Array(sampleElements.prefix(20))
            measure("\(observerTargets.count)x AXObserver add+cancel") {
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
        }
    }
}
