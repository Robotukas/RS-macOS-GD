import AppKit

/// What a hosted SwiftUI page exposes to an assistive app: every identifier or label under a hosting view, and where it is. SwiftUI builds its
/// accessibility tree only for a client that asks for it, so `enable()` says so, as an assistive app would. The nodes answer the accessibility
/// selectors without declaring the protocol, so they are asked by selector.
@MainActor
enum HostedAccessibility {
    static func enable() {
        NSApplication.shared.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXManualAccessibility"))
        NSApplication.shared.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
    }

    /// Every element's identifier and label with its frame in screen coordinates (the y axis grows upward: an element higher on the screen has the
    /// larger `maxY`). An element that has both an identifier and a label is listed under both; the first frame seen for a name is kept.
    static func frames(in host: NSView) -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        var seen = Set<ObjectIdentifier>()
        func ask(_ o: NSObject, _ name: String) -> Any? {
            let sel = NSSelectorFromString(name)
            guard o.responds(to: sel) else { return nil }
            return o.perform(sel)?.takeUnretainedValue()
        }
        func walk(_ any: Any) {
            guard let obj = any as? NSObject, seen.insert(ObjectIdentifier(obj)).inserted else { return }
            let frame = (obj.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue
            for name in ["accessibilityIdentifier", "accessibilityLabel"] {
                if let id = ask(obj, name) as? String, !id.isEmpty {
                    if out[id] == nil { out[id] = frame ?? .zero }
                }
            }
            for child in (ask(obj, "accessibilityChildren") as? [Any]) ?? [] { walk(child) }
            if let view = obj as? NSView { for sub in view.subviews { walk(sub) } }
        }
        walk(host)
        return out
    }

    static func identifiers(in host: NSView) -> Set<String> { Set(frames(in: host).keys) }
}
