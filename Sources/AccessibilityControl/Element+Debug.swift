import Foundation

public extension Accessibility.Element {
    struct Properties {
        public var actions: [(Accessibility.Action.Name, String)] = []
        public var attributes: [(Accessibility.Attribute<Any>.Name, Any)] = []
        public var parAttributes: [Accessibility.ParameterizedAttribute<Any, Any>.Name] = []
    }

    struct ElementDescription {
        public var path: [Int]
        public var properties: Properties
    }

    func dumpProperties() -> Properties {
        var props = Properties()
        for act in (try? supportedActions()) ?? [] {
            props.actions.append((act.name, act.description))
        }
        if let supportedAttrs = try? supportedAttributes() {
            let names = supportedAttrs.map(\.name.value)
            let values: [String: Any]
            if let batched = try? copyPresentAttributeValues(names) {
                values = batched
            } else {
                // Some elements reject the batch call while answering single reads (the system-wide
                // element fails with `invalidUIElement`), so read each attribute on its own.
                var single: [String: Any] = [:]
                for att in supportedAttrs {
                    if let value = try? att() { single[att.name.value] = value }
                }
                values = single
            }
            props.attributes.reserveCapacity(supportedAttrs.count)
            for att in supportedAttrs {
                props.attributes.append((att.name, values[att.name.value] as Any))
            }
        }
        for att in (try? supportedParameterizedAttributes()) ?? [] {
            props.parAttributes.append(att.name)
        }
        return props
    }

    private func _dumpRecursively(path: [Int], work: inout [ElementDescription]) {
        work.append(ElementDescription(path: path, properties: dumpProperties()))
        guard let children = try? self.children() else { return }
        for (idx, child) in children.enumerated() {
            child._dumpRecursively(path: path + [idx], work: &work)
        }
    }

    func dumpRecursively() -> [ElementDescription] {
        var ret: [ElementDescription] = []
        _dumpRecursively(path: [], work: &ret)
        return ret
    }

    func printAttributes<Target: TextOutputStream>(to ostream: inout Target) {
        let props = dumpProperties()
        for (name, description) in props.actions {
            print("[action] \(name): \(description)", to: &ostream)
        }
        for (name, value) in props.attributes {
            print("[regular] \(name): \(value)", to: &ostream)
        }
        for name in props.parAttributes {
            print("[parameterized] \(self): \(name)", to: &ostream)
        }
    }

    func printAttributes() {
        #if DEBUG
        var str = ""
        printAttributes(to: &str)
        print(str, terminator: "")
        #endif
    }

    private func _printRecursively<Target: TextOutputStream>(path: [Int], to ostream: inout Target) {
        print("ELEMENT [\(path.map(\.description).joined(separator: "."))] (\(self)):", to: &ostream)
        printAttributes(to: &ostream)
        guard let children = try? self.children() else { return }
        for (idx, child) in children.enumerated() {
            child._printRecursively(path: path + [idx], to: &ostream)
        }
    }

    func printRecursively<Target: TextOutputStream>(to ostream: inout Target) {
        _printRecursively(path: [], to: &ostream)
    }

    func printRecursively() {
        #if DEBUG
        var str = ""
        _printRecursively(path: [], to: &str)
        print(str, terminator: "")
        #endif
    }
}
