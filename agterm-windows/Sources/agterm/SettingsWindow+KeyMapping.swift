import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Settings ▸ Key Mapping: the keyboard layout selected while agterm is active and its mode, the config folder (kept on Save), and the
/// keymap's and hooks' problems with their Reload buttons, which act at once.
extension SettingsWindow {
    static var readOnSave: String { L10n.t("settings.keyMapping.readOnSave") }

    func addKeyMapping() {
        addCaption(L10n.t("settings.keyMapping.keyboardLayout"), 28, 48, 464)
        add("STATIC", L10n.t("settings.keyMapping.layout"), 0, 28, 76, 120, 18)
        let inputLayout = add("COMBOBOX", "", Self.dropList, 152, 72, 340, 300, id: Control.inputLayout.rawValue)
        fill(inputLayout, [L10n.t("value.off")] + layoutRows.map(\.name),
             selected: original.keyMapping.terminalInputSource.flatMap { id in layoutRows.firstIndex { $0.id == id } }.map { $0 + 1 })
        add("STATIC", L10n.t("settings.keyMapping.mode"), 0, 28, 108, 120, 18)
        let mode = add("COMBOBOX", "", Self.dropList, 152, 104, 340, 200, id: Control.inputLayoutMode.rawValue)
        fill(mode, InputSourceMode.allCases.map { L10n.t("value.inputSourceMode.\($0.rawValue)") },
             selected: InputSourceMode.allCases.firstIndex(of: original.keyMapping.effectiveInputSourceMode))
        enableLayoutMode()
        addCaption(L10n.t("settings.keyMapping.configDirectory"), 28, 146, 464)
        add("EDIT", "", Int32(ES_AUTOHSCROLL) | Int32(ES_READONLY) | Self.tabStop, 28, 170, 464, 24, id: Control.configDirectory.rawValue,
            exStyle: Int32(WS_EX_CLIENTEDGE))
        add("BUTTON", L10n.t("settings.general.choose"), Self.push, 28, 202, 92, 26, id: Control.chooseConfig.rawValue)
        add("BUTTON", L10n.t("settings.keyMapping.useDefault"), Self.push, 128, 202, 100, 26, id: Control.defaultConfig.rawValue)
        add("STATIC", L10n.t("settings.keyMapping.configHint"), 0, 28, 236, 464, 36)
        addCaption(L10n.t("settings.keyMapping.diagnostics"), 28, 278, 464)
        add("EDIT", "", Int32(ES_MULTILINE) | Int32(ES_READONLY) | Int32(WS_VSCROLL) | Self.tabStop, 28, 302, 464, 76,
            id: Control.keymapDiagnostics.rawValue, exStyle: Int32(WS_EX_CLIENTEDGE))
        add("BUTTON", L10n.t("settings.keyMapping.reload"), Self.push, 28, 384, 92, 28, id: Control.reloadKeymap.rawValue)
        addCaption(L10n.t("settings.keyMapping.hooks"), 28, 422, 464)
        add("EDIT", "", Int32(ES_MULTILINE) | Int32(ES_READONLY) | Int32(WS_VSCROLL) | Self.tabStop, 28, 446, 464, 56,
            id: Control.hooksDiagnostics.rawValue, exStyle: Int32(WS_EX_CLIENTEDGE))
        add("BUTTON", L10n.t("settings.keyMapping.reload"), Self.push, 28, 508, 92, 28, id: Control.reloadHooks.rawValue)
    }

    /// enableLayoutMode offers Mode only while a layout is chosen, as macOS disables its picker for Off.
    private func enableLayoutMode() {
        EnableWindow(item(.inputLayoutMode), row(.inputLayout) > 0)
    }

    /// layoutRows are the installed layouts, plus a saved one Windows no longer has, so the list still shows the choice.
    private var layoutRows: [InputLayoutLock.Layout] {
        guard let saved = original.keyMapping.terminalInputSource, !layouts.contains(where: { $0.id == saved }) else { return layouts }
        return layouts + [InputLayoutLock.Layout(id: saved, name: L10n.t("settings.keyMapping.unavailable", ["layout": saved]))]
    }

    /// keyMapping reads the Key Mapping section's layout, its mode and the folder.
    var keyMapping: KeyMappingSettings {
        var settings = original.keyMapping
        let layoutRow = row(.inputLayout)
        settings.terminalInputSource = layoutRows.indices.contains(layoutRow - 1) ? layoutRows[layoutRow - 1].id : nil
        let mode = InputSourceMode.allCases.indices.contains(row(.inputLayoutMode)) ? InputSourceMode.allCases[row(.inputLayoutMode)] : .lock
        settings.inputSourceMode = mode == .lock ? nil : mode.rawValue
        settings.configDirectory = configDirectory
        return settings
    }

    /// showKeymap writes the keymap's folder and problems, and offers Use Default only for a folder of the user's. A folder
    /// not yet saved has no problems to show: its keymap is read on Save.
    func showKeymap() {
        SetWindowTextW(item(.configDirectory), Array(configPath.utf16) + [0])
        EnableWindow(item(.defaultConfig), configDirectory == nil ? false : true)
        let diagnostics = Keys.keymap.diagnostics.map(KeyMappingSettings.diagnosticLine)
        let problems = configDirectory != original.keyMapping.configDirectory ? Self.readOnSave
            : diagnostics.isEmpty ? L10n.t("settings.keyMapping.noIssues") : diagnostics.joined(separator: "\r\n")
        SetWindowTextW(item(.keymapDiagnostics), Array(problems.utf16) + [0])
        let hooks = NativeApp.hooks.diagnostics.map(KeyMappingSettings.diagnosticLine)
        SetWindowTextW(item(.hooksDiagnostics), Array((hooks.isEmpty ? L10n.t("settings.keyMapping.noIssues") : hooks.joined(separator: "\r\n")).utf16) + [0])
    }

    /// configPath is the chosen folder as Windows writes paths.
    private var configPath: String {
        var chosen = original.keyMapping
        chosen.configDirectory = configDirectory
        let folder = Keys.directory(chosen)
        return folder.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? folder.path
    }

    private func useConfig(_ directory: String?) {
        configDirectory = directory
        showKeymap()
    }

    /// keyMappingCommand answers Key Mapping's controls; false for another section's.
    func keyMappingCommand(_ id: Int32, notification: Int32) -> Bool {
        switch id {
        case Control.inputLayout.rawValue where notification == CBN_SELCHANGE: enableLayoutMode()
        case Control.chooseConfig.rawValue where notification == BN_CLICKED:
            if let path = pickFolder(L10n.t("settings.keyMapping.chooseTitle"), start: configPath) { useConfig(path) }
        case Control.defaultConfig.rawValue where notification == BN_CLICKED: useConfig(nil)
        case Control.reloadKeymap.rawValue where notification == BN_CLICKED:
            Keys.reload(owner: window, quiet: true)
            showKeymap()
        case Control.reloadHooks.rawValue where notification == BN_CLICKED:
            NativeApp.hooks.reload()
            showKeymap()
        default: return false
        }
        return true
    }
}
