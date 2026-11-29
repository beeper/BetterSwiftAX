import ApplicationServices
import Foundation

@inline(__always)
private func writeAttribute(to output: inout some TextOutputStream, name: String, value: Any?) {
    guard let value else { return }
    output.write(" ")
    output.write(XMLDumper.formatAttribute(name: name, value: value))
}

public struct XMLDumper {
    public static let defaultExcludedAttributes: Set<String> = [
        // children are printed specially, so we don't need to print them out as attributes
        "AXChildren", "AXChildrenInNavigationOrder",

        // avoid redundantly printing parent elements, which can quickly bloat the result
        "AXTopLevelUIElement", "AXMenuItemPrimaryUIElement", "AXParent", "AXWindow",
    ]

    /// Standard attribute set used by `dumpFast` (single-IPC `AXUIElementCopyHierarchy`).
    public static let defaultFastAttributes: [String] = [
        kAXRoleAttribute,
        kAXSubroleAttribute,
        kAXRoleDescriptionAttribute,
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXIdentifierAttribute,
        kAXValueAttribute,
        kAXHelpAttribute,
        kAXEnabledAttribute,
        kAXFocusedAttribute,
        kAXSelectedAttribute,
        kAXPositionAttribute,
        kAXSizeAttribute,
        "AXFrame",
        kAXChildrenAttribute,
    ]

    static var attributesLikelyToContainPII: Set<String> {
        [
            kAXHelpAttribute,
            kAXDescriptionAttribute,
            kAXTitleAttribute,

            // text entry area values
            kAXValueAttribute,

            kAXLabelValueAttribute,
            kAXSelectedTextAttribute,
            kAXPlaceholderValueAttribute,
            kAXFilenameAttribute,
            kAXDocumentAttribute,
        ]
    }

    public var maxDepth: Int? = nil
    public var indentation = "  "
    public var excludedRoles: Set<String> = []
    public var excludedAttributes: Set<String> = XMLDumper.defaultExcludedAttributes
    public var intendingToExcludePII = false
    public var includeActions = true
    public var includeSections = true
    public var shallow = false

    public init(
        maxDepth: Int? = nil,
        indentation: String = "  ",
        excludedRoles: Set<String> = [],
        excludedAttributes: Set<String> = XMLDumper.defaultExcludedAttributes,
        intendingToExcludePII: Bool = false,
        includeActions: Bool = true,
        includeSections: Bool = true,
        shallow: Bool = false
    ) {
        self.maxDepth = maxDepth
        self.indentation = indentation
        self.excludedRoles = excludedRoles
        self.excludedAttributes = excludedAttributes
        self.intendingToExcludePII = intendingToExcludePII
        self.includeActions = includeActions
        self.includeSections = includeSections
        self.shallow = shallow
    }

    private func indentString(_ level: Int, cache: inout [String]) -> String {
        while cache.count <= level {
            cache.append(cache.last.map { $0 + indentation } ?? "")
        }
        return cache[level]
    }

    public func dump(
        _ element: Accessibility.Element,
        to output: inout some TextOutputStream,
        depth: Int = 0,
        indent: Int = 0,
        shallow: Bool? = nil,
        preamble: String? = nil,
    ) throws {
        var indentCache = [""]
        try dumpImpl(
            element,
            to: &output,
            depth: depth,
            indent: indent,
            shallow: shallow,
            preamble: preamble,
            indentCache: &indentCache
        )
    }

    private func dumpImpl(
        _ element: Accessibility.Element,
        to output: inout some TextOutputStream,
        depth: Int,
        indent: Int,
        shallow: Bool?,
        preamble: String?,
        indentCache: inout [String]
    ) throws {
        let shallow = shallow ?? self.shallow
        let whitespace = indentString(indent, cache: &indentCache)

        if let maxDepth {
            guard depth < maxDepth else {
                output.write(whitespace)
                output.write("⚠️ reached max depth (\(depth) >= \(maxDepth))".asComment)
                output.write("\n")
                return
            }
        }

        // Fetch supported attribute names in 1 IPC, then batch-fetch all needed attribute values
        // (including role, children, and sections) in 1 single AXUIElementCopyMultipleAttributeValues IPC.
        var rawNames: CFArray?
        let namesStatus = AXUIElementCopyAttributeNames(element.raw, &rawNames)
        let supportedNames = (namesStatus == .success ? (rawNames as? [String]) : nil)

        var batchValues: [String: AnyObject] = [:]
        var hasChildrenAttr = false
        var hasSectionsAttr = false

        if let supportedNames {
            var namesToFetch: [String] = []
            namesToFetch.reserveCapacity(supportedNames.count + 1)
            var requestedRole = false
            for name in supportedNames {
                if name == kAXRoleAttribute {
                    requestedRole = true
                    namesToFetch.append(name)
                } else if name == kAXChildrenAttribute {
                    if !shallow {
                        hasChildrenAttr = true
                        namesToFetch.append(name)
                    }
                } else if name == "AXSections" {
                    if !shallow && includeSections {
                        hasSectionsAttr = true
                        namesToFetch.append(name)
                    } else if !excludedAttributes.contains(name) {
                        namesToFetch.append(name)
                    }
                } else if !excludedAttributes.contains(name) {
                    namesToFetch.append(name)
                }
            }
            if !requestedRole {
                namesToFetch.append(kAXRoleAttribute)
            }
            if let fetched = try? element.copyPresentAttributeValues(namesToFetch) {
                batchValues = fetched
            }
        }

        let role: String
        if let batchedRole = batchValues[kAXRoleAttribute] as? String {
            role = batchedRole
        } else {
            do {
                role = try element.role()
            } catch {
                output.write(whitespace)
                output.write("⚠️ couldn't obtain role, skipping \(element): \(String(describing: error))".asComment)
                output.write("\n")
                return
            }
        }

        guard !excludedRoles.contains(role) else {
            return
        }

        output.write(whitespace)
        if let preamble {
            output.write(preamble.asComment)
            output.write(" ")
        }
        output.write("<")
        output.write(role)

        // Extract children and sections from the batch before partitioning attributes for XML emission
        let rawChildren = hasChildrenAttr ? batchValues[kAXChildrenAttribute] : nil
        let rawSections = hasSectionsAttr ? batchValues["AXSections"] : nil

        // Keep track of attributes that contain ui elements (as opposed to string/rect/etc.),
        // so we can emit them as child XML elements instead of XML attributes.
        var attributesPointingToElements = [String: [Accessibility.Element]]()

        if supportedNames != nil {
            var attributes = [String: Any]()
            attributes.reserveCapacity(batchValues.count)
            for (name, value) in batchValues where !excludedAttributes.contains(name) {
                attributes[name] = value
            }

            let partitioned = Self.partitionAttributes(attributes)
            attributesPointingToElements = partitioned.elements

            for (name, value) in partitioned.scalar {
                writeAttribute(to: &output, name: name, value: value)
            }
        }

        // closing angle bracket of the opening tag
        output.write("> ")
        output.write(String(describing: element.raw).asComment)
        output.write("\n")
        let whitespace2 = indentString(indent + 1, cache: &indentCache)

        if !shallow {
            for (attributeContainingElementsName, containedElements) in attributesPointingToElements.sorted(by: { $0.key < $1.key }) {
                output.write(whitespace2)
                output.write("attribute containing elements".asComment)
                output.write(" <")
                output.write(attributeContainingElementsName)
                output.write(">\n")
                for contained in containedElements {
                    try dumpImpl(contained, to: &output, depth: depth + 1, indent: indent + 2, shallow: true, preamble: nil, indentCache: &indentCache)
                }
                output.write(whitespace2)
                output.write("</")
                output.write(attributeContainingElementsName)
                output.write(">\n")
            }
        }

        defer {
            output.write(whitespace)
            output.write("</")
            output.write(role)
            output.write(">\n")
        }

        if includeActions, let actions = try? element.supportedActions(), !actions.isEmpty {
            let includeActionDesc = !excludedAttributes.contains(kAXDescriptionAttribute)
            for (index, action) in actions.sorted(by: { $0.name.value < $1.name.value }).enumerated() {
                output.write(whitespace2)
                output.write("actions[\(index)]".asComment)
                output.write("<action")

                let actionName = action.name.value
                // some action names (maybe menu items?) are weird and look something like:
                //
                // "Name:Pin <NAME OF A CHAT>
                // Target:0x0
                // Selector:(null)"
                //
                // (yes, including the newlines.) skip these if we are intending to exclude PII
                if (intendingToExcludePII && actionName.hasPrefix("AX")) || !intendingToExcludePII {
                    writeAttribute(to: &output, name: "name", value: actionName)
                }

                if includeActionDesc {
                    writeAttribute(to: &output, name: "description", value: action.description)
                }
                output.write("></action>\n")
            }
        }

        guard !shallow else {
            // used to avoid following cycles endlessly, since sections can point back up the tree etc.
            output.write(whitespace2)
            output.write("...".asComment)
            output.write("\n")
            return
        }

        if includeSections, let sections = rawSections as? [[String: Any]] {
            let includeSectionDesc = !excludedAttributes.contains(kAXDescriptionAttribute)
            for (index, section) in sections.enumerated() {
                output.write(whitespace2)
                output.write("[\(index)]".asComment)
                output.write(" <section")
                writeAttribute(to: &output, name: "uniqueID", value: section["SectionUniqueID"])
                if includeSectionDesc {
                    writeAttribute(to: &output, name: "description", value: section["SectionDescription"])
                }

                if let rawObject = section["SectionObject"],
                   let sectionElement = Accessibility.Element(erased: rawObject as AnyObject) {
                    output.write(">\n")
                    try dumpImpl(sectionElement, to: &output, depth: depth + 1, indent: indent + 2, shallow: true, preamble: nil, indentCache: &indentCache)
                    output.write(whitespace2)
                    output.write("</section>\n")
                } else {
                    output.write("></section>\n")
                }
            }
        }

        let children: [Accessibility.Element]?
        if let rawChildren {
            children = Accessibility.convertFromAX(rawChildren)
        } else if supportedNames == nil {
            children = try? element.children()
        } else {
            children = nil
        }

        guard let children else { return }
        for (index, child) in children.enumerated() {
            try dumpImpl(child, to: &output, depth: depth + 1, indent: indent + 1, shallow: nil, preamble: "children[\(index)]", indentCache: &indentCache)
        }
    }

    /// Dump the entire subtree in a **single IPC round-trip** using `AXUIElementCopyHierarchy`.
    ///
    /// This is typically 50x–200x faster than `dump(_:to:)` on large UI trees because it fetches
    /// `attributes` for every element in one call instead of querying each element individually.
    public func dumpFast(
        _ element: Accessibility.Element,
        to output: inout some TextOutputStream,
        attributes: [String] = XMLDumper.defaultFastAttributes,
        maxArrayCount: Int? = nil,
        truncateStrings: Bool? = nil
    ) throws {
        if let maxDepth, maxDepth <= 0 {
            output.write("⚠️ reached max depth (0 >= \(maxDepth))".asComment)
            output.write("\n")
            return
        }

        var requested = attributes.filter { !excludedAttributes.contains($0) }
        if !requested.contains(kAXRoleAttribute) {
            requested.append(kAXRoleAttribute)
        }
        if !shallow && !requested.contains(kAXChildrenAttribute) {
            requested.append(kAXChildrenAttribute)
        }

        let options = Accessibility.HierarchyOptions(
            arrayAttributes: shallow ? nil : [kAXChildrenAttribute],
            maxArrayCount: maxArrayCount,
            maxDepth: maxDepth,
            truncateStrings: truncateStrings
        )
        let hierarchy = try element.copyHierarchy(requesting: requested, options: options)

        var indentCache = [""]
        var ancestors = Set<Accessibility.Element>()
        dumpHierarchyNode(
            element,
            hierarchy: hierarchy,
            to: &output,
            depth: 0,
            indent: 0,
            preamble: nil,
            ancestors: &ancestors,
            indentCache: &indentCache
        )
    }

    private func dumpHierarchyNode(
        _ element: Accessibility.Element,
        hierarchy: Accessibility.HierarchyResult,
        to output: inout some TextOutputStream,
        depth: Int,
        indent: Int,
        preamble: String?,
        ancestors: inout Set<Accessibility.Element>,
        indentCache: inout [String]
    ) {
        let whitespace = indentString(indent, cache: &indentCache)

        if let maxDepth, depth >= maxDepth {
            output.write(whitespace)
            output.write("⚠️ reached max depth (\(depth) >= \(maxDepth))".asComment)
            output.write("\n")
            return
        }

        guard let snapshot = hierarchy.snapshot(for: element) else {
            return
        }

        let role = snapshot.entry(for: kAXRoleAttribute as CFString)?.stringValue ?? "AXUnknown"
        guard !excludedRoles.contains(role) else {
            return
        }

        if !ancestors.insert(element).inserted {
            output.write(whitespace)
            output.write("⚠️ cycle detected".asComment)
            output.write("\n")
            return
        }
        defer { ancestors.remove(element) }

        output.write(whitespace)
        if let preamble {
            output.write(preamble.asComment)
            output.write(" ")
        }
        output.write("<")
        output.write(role)

        var attributes = [String: Any]()
        for name in snapshot.attributeNames where !excludedAttributes.contains(name) {
            if let value = snapshot.entry(for: name)?.value {
                attributes[name] = value
            }
        }
        let partitioned = Self.partitionAttributes(attributes)
        for (name, value) in partitioned.scalar {
            writeAttribute(to: &output, name: name, value: value)
        }

        output.write("> ")
        output.write(String(describing: element.raw).asComment)
        output.write("\n")

        defer {
            output.write(whitespace)
            output.write("</")
            output.write(role)
            output.write(">\n")
        }

        guard !shallow else {
            output.write(indentString(indent + 1, cache: &indentCache))
            output.write("...".asComment)
            output.write("\n")
            return
        }

        guard let children = snapshot.entry(for: kAXChildrenAttribute as CFString)?.elementValues else {
            return
        }
        for (index, child) in children.enumerated() {
            dumpHierarchyNode(
                child,
                hierarchy: hierarchy,
                to: &output,
                depth: depth + 1,
                indent: indent + 1,
                preamble: "children[\(index)]",
                ancestors: &ancestors,
                indentCache: &indentCache
            )
        }
    }

    internal static func formatAttribute(name: String, value: Any) -> String {
        // structs look _much nicer_ than their default description
        let text = Accessibility.Struct(erased: value as AnyObject).map { "\($0)" } ?? "\(value)"
        return "\(name)=\(text.xmlEscaped.quoted)"
    }

    internal static func partitionAttributes(
        _ attributes: [String: Any]
    ) -> (scalar: [(name: String, value: Any)], elements: [String: [Accessibility.Element]]) {
        var scalar = [(name: String, value: Any)]()
        var elements = [String: [Accessibility.Element]]()

        for (name, value) in attributes.sorted(by: { $0.key < $1.key }) {
            if let array = value as? [Any], let first = array.first {
                // check one item before converting all of them, since most arrays aren't element arrays
                guard Accessibility.Element(erased: first as AnyObject) != nil else {
                    scalar.append((name, value))
                    continue
                }
                let converted = array.compactMap { Accessibility.Element(erased: $0 as AnyObject) }
                if converted.count == array.count {
                    elements[name, default: []].append(contentsOf: converted)
                    continue
                }
            } else if let element = Accessibility.Element(erased: value as AnyObject) {
                elements[name, default: []].append(element)
                continue
            }

            scalar.append((name, value))
        }

        return (scalar, elements)
    }
}

public extension Accessibility.Element {
    func dumpXML(
        to output: inout some TextOutputStream,
        shallow: Bool = false,
        maxDepth: Int? = nil,
        excludingPII: Bool = false,
        excludingElementsWithRoles excludedRoles: Set<String> = [],
        excludingAttributes excludedAttributes: Set<String> = XMLDumper.defaultExcludedAttributes,
        includeActions: Bool = true,
        includeSections: Bool = true,
        fast: Bool = false,
        maxArrayCount: Int? = nil,
        truncateStrings: Bool? = nil,
    ) throws {
        var excludedAttributes = excludedAttributes
        if excludingPII {
            excludedAttributes.formUnion(XMLDumper.attributesLikelyToContainPII)
        }

        let dumper = XMLDumper(
            maxDepth: maxDepth,
            excludedRoles: excludedRoles,
            excludedAttributes: excludedAttributes,
            intendingToExcludePII: excludingPII,
            includeActions: includeActions,
            includeSections: includeSections,
            shallow: shallow,
        )
        if fast {
            try dumper.dumpFast(
                self,
                to: &output,
                maxArrayCount: maxArrayCount,
                truncateStrings: truncateStrings
            )
        } else {
            try dumper.dump(self, to: &output)
        }
    }
}

// MARK: -

extension String {
    var xmlEscaped: String {
        // Fast path: scan UTF-8 bytes without allocating when no escaping is needed.
        var needsEscaping = false
        for byte in utf8 {
            if byte == 0x26 || byte == 0x22 || byte == 0x3C || byte == 0x3E
                || byte == 0x0D || byte == 0x0A || byte == 0x09 {
                needsEscaping = true
                break
            }
        }
        guard needsEscaping else { return self }

        var escaped = ""
        escaped.reserveCapacity(utf8.count + 8)
        for scalar in unicodeScalars {
            switch scalar {
            case "&": escaped += "&amp;"
            case "\"": escaped += "&quot;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\r": escaped += "&#13;"
            case "\n": escaped += "&#10;"
            case "\t": escaped += "&#9;"
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }

    var quoted: String {
        "\"\(self)\""
    }

    /// Splits every `--` run (illegal inside XML comments) as `- - -`.
    var xmlCommentSanitized: String {
        // Fast path: scan UTF-8 bytes for consecutive '-' (0x2D) without allocating.
        var prevDash = false
        var needsSanitizing = false
        for byte in utf8 {
            if byte == 0x2D {
                if prevDash {
                    needsSanitizing = true
                    break
                }
                prevDash = true
            } else {
                prevDash = false
            }
        }
        guard needsSanitizing else { return self }

        var sanitized = ""
        sanitized.reserveCapacity(utf8.count + 4)
        var lastWasDash = false
        for scalar in unicodeScalars {
            if scalar == "-" {
                if lastWasDash {
                    sanitized += " "
                }
                lastWasDash = true
            } else {
                lastWasDash = false
            }
            sanitized.unicodeScalars.append(scalar)
        }
        return sanitized
    }

    var asComment: String {
        "<!-- \(xmlCommentSanitized) -->"
    }
}
