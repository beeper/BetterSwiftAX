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
    /// When `true` (the default), each dump uses an `Accessibility.DroppedAttributeRetryBudget` to stop
    /// retrying attribute names the batch fetch keeps dropping. Without it, every dropped name is
    /// re-read one IPC at a time on every element: on Font Book that is ~2,000 reads per dump, none
    /// of which succeed, and makes the dump ~50% slower. Set `false` for an app that answers a
    /// name only on a few late elements.
    public var adaptiveDroppedAttributeRetry = true

    public init(
        maxDepth: Int? = nil,
        indentation: String = "  ",
        excludedRoles: Set<String> = [],
        excludedAttributes: Set<String> = XMLDumper.defaultExcludedAttributes,
        intendingToExcludePII: Bool = false,
        includeActions: Bool = true,
        includeSections: Bool = true,
        shallow: Bool = false,
        adaptiveDroppedAttributeRetry: Bool = true
    ) {
        self.adaptiveDroppedAttributeRetry = adaptiveDroppedAttributeRetry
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

    private static let sectionsName = Accessibility.Names().sections.value

    private func writeCommentLine(_ text: String, whitespace: String, to output: inout some TextOutputStream) {
        output.write(whitespace)
        output.write(text.asComment)
        output.write("\n")
    }

    /// Writes `<role attr="..."> <!-- raw -->` and returns attributes that point at elements.
    private func writeOpenTag(
        role: String,
        element: Accessibility.Element,
        attributes: [String: Any],
        preamble: String?,
        whitespace: String,
        to output: inout some TextOutputStream
    ) -> [String: [Accessibility.Element]] {
        output.write(whitespace)
        if let preamble {
            output.write(preamble.asComment)
            output.write(" ")
        }
        output.write("<")
        output.write(role)
        let partitioned = Self.partitionAttributes(attributes)
        for (name, value) in partitioned.scalar {
            writeAttribute(to: &output, name: name, value: value)
        }
        output.write("> ")
        output.write(String(describing: element.raw).asComment)
        output.write("\n")
        return partitioned.elements
    }

    private func writeCloseTag(role: String, whitespace: String, to output: inout some TextOutputStream) {
        output.write(whitespace)
        output.write("</")
        output.write(role)
        output.write(">\n")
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
        var ancestors = Set<Accessibility.Element>()
        try dumpImpl(
            element,
            to: &output,
            depth: depth,
            indent: indent,
            shallow: shallow,
            preamble: preamble,
            ancestors: &ancestors,
            indentCache: &indentCache,
            retryBudget: adaptiveDroppedAttributeRetry ? Accessibility.DroppedAttributeRetryBudget() : nil
        )
    }

    private func dumpImpl(
        _ element: Accessibility.Element,
        to output: inout some TextOutputStream,
        depth: Int,
        indent: Int,
        shallow: Bool?,
        preamble: String?,
        ancestors: inout Set<Accessibility.Element>,
        indentCache: inout [String],
        retryBudget: Accessibility.DroppedAttributeRetryBudget?
    ) throws {
        let shallow = shallow ?? self.shallow
        let whitespace = indentString(indent, cache: &indentCache)

        if let maxDepth, depth >= maxDepth {
            writeCommentLine("⚠️ reached max depth (\(depth) >= \(maxDepth))", whitespace: whitespace, to: &output)
            return
        }

        // Fetch supported attribute names in 1 IPC, then batch-fetch all needed attribute values
        // (including role, children, and sections) in 1 single AXUIElementCopyMultipleAttributeValues IPC.
        var rawNames: CFArray?
        let namesStatus = AXUIElementCopyAttributeNames(element.raw, &rawNames)
        let supportedNames = (namesStatus == .success ? (rawNames as? [String]) : nil)

        var batchValues: [String: AnyObject]? = nil
        // Names requested only because the element didn't list them; fetched but never emitted.
        var unlisted: Set<String> = []
        if let supportedNames {
            var namesToFetch: [String] = []
            namesToFetch.reserveCapacity(supportedNames.count)
            var supportedRole = false
            var supportedChildren = false
            var supportedSections = false
            for name in supportedNames {
                switch name {
                case kAXRoleAttribute:
                    supportedRole = true
                    namesToFetch.append(name)
                case kAXChildrenAttribute:
                    supportedChildren = true
                    if !shallow || !excludedAttributes.contains(name) {
                        namesToFetch.append(name)
                    }
                case Self.sectionsName:
                    supportedSections = true
                    if (!shallow && includeSections) || !excludedAttributes.contains(name) {
                        namesToFetch.append(name)
                    }
                default:
                    if !excludedAttributes.contains(name) {
                        namesToFetch.append(name)
                    }
                }
            }
            // Always request role, children, and sections in the same batch IPC even if an element
            // omits them from AXUIElementCopyAttributeNames (e.g. AXSections is often unlisted).
            if !supportedRole { unlisted.insert(kAXRoleAttribute) }
            if !shallow && !supportedChildren { unlisted.insert(kAXChildrenAttribute) }
            if !shallow && includeSections && !supportedSections { unlisted.insert(Self.sectionsName) }
            batchValues = try? element.copyPresentAttributeValues(
                namesToFetch, alsoFetching: Array(unlisted), retryBudget: retryBudget
            )
        }

        let role: String
        if let batchedRole = batchValues?[kAXRoleAttribute] as? String {
            role = batchedRole
        } else {
            do {
                role = try element.role()
            } catch {
                writeCommentLine("⚠️ couldn't obtain role, skipping \(element): \(String(describing: error))", whitespace: whitespace, to: &output)
                return
            }
        }

        guard !excludedRoles.contains(role) else {
            return
        }

        // Some apps (e.g. Font Book) report trees in which an element is its own descendant; without
        // this the recursion only ends when the stack overflows. Shallow dumps never recurse, so an
        // element-valued attribute or section pointing back up the tree is still printed.
        if !shallow {
            if !ancestors.insert(element).inserted {
                writeCommentLine("⚠️ cycle detected", whitespace: whitespace, to: &output)
                return
            }
        }
        defer { if !shallow { ancestors.remove(element) } }

        // Attributes that contain ui elements (as opposed to string/rect/etc.) are emitted
        // as child XML elements instead of XML attributes. Only emit attributes reported by
        // supportedNames (not unlisted extras like AXSections that were piggybacked on the batch).
        var attributes = [String: Any]()
        if let batchValues {
            attributes.reserveCapacity(batchValues.count)
            for (name, value) in batchValues where !excludedAttributes.contains(name) && !unlisted.contains(name) {
                attributes[name] = value
            }
        } else if let supportedNames {
            // Fallback when AXUIElementCopyMultipleAttributeValues is unsupported on this element.
            for name in supportedNames where !excludedAttributes.contains(name) {
                if let value = try? element.attribute(Accessibility.Attribute<Any>.Name(name))() {
                    attributes[name] = value
                }
            }
        }
        let attributesPointingToElements = writeOpenTag(
            role: role, element: element, attributes: attributes,
            preamble: preamble, whitespace: whitespace, to: &output
        )
        let whitespace2 = indentString(indent + 1, cache: &indentCache)

        if !shallow {
            for (attributeContainingElementsName, containedElements) in attributesPointingToElements.sorted(by: { $0.key < $1.key }) {
                output.write(whitespace2)
                output.write("attribute containing elements".asComment)
                output.write(" <")
                output.write(attributeContainingElementsName)
                output.write(">\n")
                for contained in containedElements {
                    try dumpImpl(contained, to: &output, depth: depth + 1, indent: indent + 2, shallow: true, preamble: nil, ancestors: &ancestors, indentCache: &indentCache, retryBudget: retryBudget)
                }
                output.write(whitespace2)
                output.write("</")
                output.write(attributeContainingElementsName)
                output.write(">\n")
            }
        }

        defer { writeCloseTag(role: role, whitespace: whitespace, to: &output) }

        if includeActions, let actions = try? element.supportedActions(), !actions.isEmpty {
            let includeActionDesc = !excludedAttributes.contains(kAXDescriptionAttribute)
            for (index, action) in actions.sorted(by: { $0.name.value < $1.name.value }).enumerated() {
                output.write(whitespace2)
                output.write("actions[\(index)]".asComment)
                Self.writeAction(
                    action.name,
                    description: includeActionDesc ? { action.description } : nil,
                    excludingPII: intendingToExcludePII,
                    to: &output
                )
            }
        }

        guard !shallow else {
            // used to avoid following cycles endlessly, since sections can point back up the tree etc.
            writeCommentLine("...", whitespace: whitespace2, to: &output)
            return
        }

        let sections: [[String: Any]]?
        if includeSections {
            if let batchValues {
                sections = batchValues[Self.sectionsName] as? [[String: Any]]
            } else {
                sections = try? element.sections() as [[String: Any]]
            }
        } else {
            sections = nil
        }

        if let sections {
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
                    try dumpImpl(sectionElement, to: &output, depth: depth + 1, indent: indent + 2, shallow: true, preamble: nil, ancestors: &ancestors, indentCache: &indentCache, retryBudget: retryBudget)
                    output.write(whitespace2)
                    output.write("</section>\n")
                } else {
                    output.write("></section>\n")
                }
            }
        }

        let children: [Accessibility.Element]?
        if let batchValues {
            children = batchValues[kAXChildrenAttribute].flatMap(Accessibility.convertFromAX)
        } else {
            children = try? element.children()
        }

        guard let children else { return }
        for (index, child) in children.enumerated() {
            try dumpImpl(child, to: &output, depth: depth + 1, indent: indent + 1, shallow: nil, preamble: "children[\(index)]", ancestors: &ancestors, indentCache: &indentCache, retryBudget: retryBudget)
        }
    }

    /// Dump the subtree with only `attributes` per element (no actions, sections, or element-valued
    /// attributes), which is several times faster than `dump(_:to:)`.
    ///
    /// By default each element costs one `AXUIElementCopyMultipleAttributeValues` IPC. Apps answer
    /// that faster in total than a single `AXUIElementCopyHierarchy` call for the whole tree (~2.4x
    /// on Messages). Passing `maxArrayCount` or `truncateStrings` uses `AXUIElementCopyHierarchy`
    /// instead, since those payload bounds are only available as its server-side options.
    public func dumpFast(
        _ element: Accessibility.Element,
        to output: inout some TextOutputStream,
        attributes: [String] = XMLDumper.defaultFastAttributes,
        maxArrayCount: Int? = nil,
        truncateStrings: Bool? = nil
    ) throws {
        if let maxDepth, maxDepth <= 0 {
            writeCommentLine("⚠️ reached max depth (0 >= \(maxDepth))", whitespace: "", to: &output)
            return
        }

        var requested = attributes.filter { !excludedAttributes.contains($0) }
        if !requested.contains(kAXRoleAttribute) {
            requested.append(kAXRoleAttribute)
        }
        if !shallow && !requested.contains(kAXChildrenAttribute) {
            requested.append(kAXChildrenAttribute)
        }

        // Names go in `alsoFetching` so nothing is retried: one IPC per element.
        let fetchOne: (Accessibility.Element) -> [String: AnyObject]? = {
            try? $0.copyPresentAttributeValues([], alsoFetching: requested)
        }
        let lookup: (Accessibility.Element) -> [String: AnyObject]?
        if maxArrayCount == nil && truncateStrings == nil {
            lookup = fetchOne
        } else {
            let options = Accessibility.HierarchyOptions(
                arrayAttributes: shallow ? nil : [kAXChildrenAttribute],
                maxArrayCount: maxArrayCount,
                maxDepth: maxDepth,
                truncateStrings: truncateStrings
            )
            let hierarchy = try element.copyHierarchy(requesting: requested, options: options)
            lookup = { Self.snapshotAttributes(in: hierarchy, for: $0, orFetch: fetchOne) }
        }

        var indentCache = [""]
        var ancestors = Set<Accessibility.Element>()
        dumpSnapshotNode(
            element,
            lookup: lookup,
            to: &output,
            depth: 0,
            indent: 0,
            preamble: nil,
            ancestors: &ancestors,
            indentCache: &indentCache
        )
    }

    /// Writes one `<action …></action>` line. Some action names (custom actions, e.g. Messages'
    /// conversation menu) look like
    ///
    ///     "Name:Pin <NAME OF A CHAT>
    ///     Target:0x0
    ///     Selector:(null)"
    ///
    /// (yes, including the newlines), and their description repeats that user content. With
    /// `excludingPII`, both are left out and `description` is never called.
    internal static func writeAction(
        _ name: Accessibility.Action.Name,
        description: (() -> String)?,
        excludingPII: Bool,
        to output: inout some TextOutputStream
    ) {
        output.write("<action")
        if !(excludingPII && name.mayContainUserContent) {
            writeAttribute(to: &output, name: "name", value: name.value)
            if let description {
                writeAttribute(to: &output, name: "description", value: description())
            }
        }
        output.write("></action>\n")
    }

    /// Attribute values for `element` from a bounded `copyHierarchy` result. Elements the snapshot
    /// is missing or marks uninspectable (`{ "incmplt": true }`) are read with `fetch` instead, so their
    /// subtree is still dumped. Those reads are not bound by `maxArrayCount` / `truncateStrings`,
    /// which only `AXUIElementCopyHierarchy` enforces.
    internal static func snapshotAttributes(
        in hierarchy: Accessibility.HierarchyResult,
        for element: Accessibility.Element,
        orFetch fetch: (Accessibility.Element) -> [String: AnyObject]?
    ) -> [String: AnyObject]? {
        guard let snapshot = hierarchy.snapshot(for: element), !snapshot.isIncomplete else {
            return fetch(element)
        }
        var result: [String: AnyObject] = [:]
        snapshot.forEachAttributeValue { name, value in result[name] = value }
        return result
    }

    private func dumpSnapshotNode(
        _ element: Accessibility.Element,
        lookup: (Accessibility.Element) -> [String: AnyObject]?,
        to output: inout some TextOutputStream,
        depth: Int,
        indent: Int,
        preamble: String?,
        ancestors: inout Set<Accessibility.Element>,
        indentCache: inout [String]
    ) {
        let whitespace = indentString(indent, cache: &indentCache)

        if let maxDepth, depth >= maxDepth {
            writeCommentLine("⚠️ reached max depth (\(depth) >= \(maxDepth))", whitespace: whitespace, to: &output)
            return
        }

        guard let values = lookup(element) else {
            return
        }

        let role = values[kAXRoleAttribute] as? String ?? "AXUnknown"
        guard !excludedRoles.contains(role) else {
            return
        }

        if !ancestors.insert(element).inserted {
            writeCommentLine("⚠️ cycle detected", whitespace: whitespace, to: &output)
            return
        }
        defer { ancestors.remove(element) }

        var attributes = [String: Any]()
        for (name, value) in values where !excludedAttributes.contains(name) {
            attributes[name] = value
        }
        _ = writeOpenTag(
            role: role, element: element, attributes: attributes,
            preamble: preamble, whitespace: whitespace, to: &output
        )
        defer { writeCloseTag(role: role, whitespace: whitespace, to: &output) }

        guard !shallow else {
            writeCommentLine("...", whitespace: indentString(indent + 1, cache: &indentCache), to: &output)
            return
        }

        guard let rawChildren = values[kAXChildrenAttribute],
              let children = [Accessibility.Element](axRaw: rawChildren)
        else {
            return
        }
        for (index, child) in children.enumerated() {
            dumpSnapshotNode(
                child,
                lookup: lookup,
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
        adaptiveDroppedAttributeRetry: Bool = true,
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
            adaptiveDroppedAttributeRetry: adaptiveDroppedAttributeRetry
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
