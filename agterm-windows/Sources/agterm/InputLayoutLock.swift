import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// InputLayoutLock selects Settings ▸ Key Mapping ▸ Layout in agterm while an agterm window is active, as macOS selects
/// its input source: Lock undoes a switch made there, Switch on focus keeps it, and leaving puts the earlier layout back
/// on the window that becomes active. A thread hook sees every window's activation and layout change, dialogs' included.
@MainActor
enum InputLayoutLock {
    struct Layout: Equatable {
        let id: String
        let name: String
    }

    private static var locked: HKL?
    private static var previous: HKL?
    private static var active = false
    private static var mode = InputSourceMode.lock
    private static var hook: HHOOK?

    /// layouts are the keyboard layouts installed in Windows, in its order.
    static var layouts: [Layout] {
        installed().map { Layout(id: KeyMappingSettings.layoutID(UInt(bitPattern: $0)), name: name(of: $0)) }
    }

    /// use selects the layout `id` names from now on, nothing for nil or a layout no longer installed.
    static func use(_ id: String?, mode: InputSourceMode) {
        let wanted = id.flatMap { id in installed().first { KeyMappingSettings.layoutID(UInt(bitPattern: $0)) == id } }
        self.mode = mode
        // the same layout while active keeps what leaving restores, and a switch Switch on focus let stand
        if active, wanted != nil, wanted == locked {
            if mode == .lock, let wanted, GetKeyboardLayout(0) != wanted { ActivateKeyboardLayout(wanted, 0) }
            return
        }
        locked = wanted
        if let id, locked == nil { log(.warn, "keyboard layout \(id) is not installed; Layout in agterm is off") }
        if locked != nil, hook == nil {
            hook = SetWindowsHookExW(WH_CALLWNDPROC, windowMessages, nil, GetCurrentThreadId())
            if hook == nil { log(.warn, "keyboard layout: hook failed: \(GetLastError())") }
        } else if locked == nil, let installed = hook {
            UnhookWindowsHookEx(installed)
            hook = nil
        }
        active = false
        previous = nil
        // Settings' OK runs with agterm in front, where no activation is coming
        if GetWindowThreadProcessId(GetForegroundWindow(), nil) == GetCurrentThreadId() { activated() }
    }

    fileprivate static func message(_ message: UINT, _ wParam: WPARAM) {
        switch Int32(message) {
        case WM_ACTIVATEAPP where wParam != 0: activated()
        case WM_ACTIVATEAPP: deactivated()
        default:
            // WM_INPUTLANGCHANGE: switching back inside the hook would run before the change finished
            guard active, locked != nil, mode == .lock else { return }
            DispatchQueue.main.async {
                guard active, mode == .lock, let locked, GetKeyboardLayout(0) != locked else { return }
                ActivateKeyboardLayout(locked, 0)
            }
        }
    }

    private static func activated() {
        guard !active, let locked else { return }
        active = true
        previous = GetKeyboardLayout(0)
        if previous != locked { ActivateKeyboardLayout(locked, 0) }
    }

    private static func deactivated() {
        guard active else { return }
        active = false
        guard let earlier = previous, earlier != locked else { return }
        previous = nil
        // the window taking over is foreground only once the activation finished
        DispatchQueue.main.async {
            guard let target = GetForegroundWindow(), GetWindowThreadProcessId(target, nil) != GetCurrentThreadId() else { return }
            PostMessageW(target, UINT(WM_INPUTLANGCHANGEREQUEST), 0, LPARAM(Int(bitPattern: UInt(bitPattern: earlier))))
        }
    }

    private static func installed() -> [HKL] {
        let count = GetKeyboardLayoutList(0, nil)
        guard count > 0 else { return [] }
        var list = [HKL?](repeating: nil, count: Int(count))
        let filled = GetKeyboardLayoutList(count, &list)
        return list.prefix(Int(max(filled, 0))).compactMap { $0 }
    }

    /// name is the layout's own name and its input language, as the Windows language bar lists them.
    private static func name(of layout: HKL) -> String {
        let value = UInt(bitPattern: layout)
        let language = DWORD(value & 0xFFFF), device = DWORD(value >> 16 & 0xFFFF)
        var units = [UInt16](repeating: 0, count: 128)
        let count = GetLocaleInfoW(language, LCTYPE(LOCALE_SLOCALIZEDDISPLAYNAME), &units, Int32(units.count))
        let languageName = count > 1 ? String(decoding: units.prefix(Int(count) - 1), as: UTF16.self) : String(format: "%04X", language)
        guard let text = layoutText(device: device) else { return languageName }
        return "\(text) \u{2014} \(languageName)"
    }

    private static let layoutsKey = #"SYSTEM\CurrentControlSet\Control\Keyboard Layouts"#

    /// layoutText reads the layout's name from its registry entry: its own id, or for a variant (0xFnnn) the entry whose
    /// Layout Id is nnn.
    private static func layoutText(device: DWORD) -> String? {
        let machine = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0002)))  // HKEY_LOCAL_MACHINE
        guard device & 0xF000 == 0xF000 else { return text(machine, String(format: "%08X", device), "Layout Text") }
        var key: HKEY?
        guard RegOpenKeyExW(machine, Array(layoutsKey.utf16) + [0], 0, 0x20019, &key) == 0, let key else { return nil }  // KEY_READ
        defer { RegCloseKey(key) }
        let wanted = String(format: "%04X", device & 0x0FFF)
        var index: DWORD = 0
        while true {
            var name = [UInt16](repeating: 0, count: 16)
            var length = DWORD(name.count)
            guard RegEnumKeyExW(key, index, &name, &length, nil, nil, nil, nil) == 0 else { return nil }
            index += 1
            let klid = String(decoding: name.prefix(Int(length)), as: UTF16.self)
            if text(machine, klid, "Layout Id")?.uppercased() == wanted { return text(machine, klid, "Layout Text") }
        }
    }

    private static func text(_ root: HKEY?, _ klid: String, _ value: String) -> String? {
        var units = [UInt16](repeating: 0, count: 256)
        var size = DWORD(units.count * 2)
        let status = RegGetValueW(root, Array("\(layoutsKey)\\\(klid)".utf16) + [0], Array(value.utf16) + [0], DWORD(RRF_RT_REG_SZ), nil,
                                  &units, &size)
        guard status == 0 else { return nil }
        return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }
}

private let windowMessages: HOOKPROC = { code, wParam, lParam in
    if code == HC_ACTION, let info = UnsafePointer<CWPSTRUCT>(bitPattern: Int(lParam)),
       info.pointee.message == UINT(WM_ACTIVATEAPP) || info.pointee.message == UINT(WM_INPUTLANGCHANGE) {
        let message = info.pointee.message, argument = info.pointee.wParam
        MainActor.assumeIsolated { InputLayoutLock.message(message, argument) }
    }
    return CallNextHookEx(nil, code, wParam, lParam)
}
