import NativeShim
import WinSDK

/// PanelAccess publishes what a custom-painted panel shows to UI Automation through the shim
/// (`nt_panel_access_set`), only when it changed, and maps an element's action back to what the panel does with it.
@MainActor
struct PanelAccess {
    struct Element: Equatable {
        enum Kind: Int32 { case text = 0, button, check, radio, group, combo }
        /// Action is what Invoke, Toggle or Select on the element does in the panel.
        enum Action: Equatable { case button(Int), choice(Int), row(Int, value: Int) }

        var kind: Kind
        var parent = -1
        var name: String
        /// value is a list's value, else the element's help text
        var value: String?
        var accessKey: String?
        var rect: RECT
        var on = false
        var enabled = true
        var action: Action?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.kind == rhs.kind && lhs.parent == rhs.parent && lhs.name == rhs.name && lhs.value == rhs.value
                && lhs.accessKey == rhs.accessKey && lhs.on == rhs.on && lhs.enabled == rhs.enabled && lhs.action == rhs.action
                && (lhs.rect.left, lhs.rect.top, lhs.rect.right, lhs.rect.bottom) == (rhs.rect.left, rhs.rect.top, rhs.rect.right, rhs.rect.bottom)
        }
    }

    private var published: (name: String, elements: [Element], focus: Int)?
    private var generation: Int64 = 0

    mutating func publish(_ window: HWND?, name: String, elements: [Element], focus: Int?) {
        guard let window else { return }
        let focus = focus ?? -1
        if let published, published.name == name, published.elements == elements, published.focus == focus { return }
        published = (name, elements, focus)
        var buffers: [UnsafeMutablePointer<UInt16>] = []
        defer { buffers.forEach { $0.deallocate() } }
        func wide(_ text: String?) -> UnsafePointer<UInt16>? {
            guard let text else { return nil }
            let units = Array(text.utf16) + [0]
            let buffer = UnsafeMutablePointer<UInt16>.allocate(capacity: units.count)
            buffer.initialize(from: units, count: units.count)
            buffers.append(buffer)
            return UnsafePointer(buffer)
        }
        var records = elements.map { element in
            nt_panel_element(kind: element.kind.rawValue, parent: Int32(element.parent), name: wide(element.name), value: wide(element.value),
                             access_key: wide(element.accessKey),
                             rect: (element.rect.left, element.rect.top, element.rect.right, element.rect.bottom),
                             on: element.on ? 1 : 0, enabled: element.enabled ? 1 : 0)
        }
        let title = wide(name)
        generation = nt_panel_access_set(UnsafeMutableRawPointer(window), title, &records, Int32(records.count), Int32(focus))
    }

    /// action is what the element `index` of the content `generation` names does, nil once the panel changed.
    func action(_ index: Int, generation: Int64) -> Element.Action? {
        guard generation == self.generation, let elements = published?.elements, elements.indices.contains(index) else { return nil }
        return elements[index].action
    }

    static func drop(_ window: HWND?) {
        if let window { nt_panel_access_drop(UnsafeMutableRawPointer(window)) }
    }
}
