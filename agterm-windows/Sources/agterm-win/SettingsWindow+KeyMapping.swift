import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Settings ▸ Key Mapping: the keyboard layout held while agterm is active, the config folder (kept on Save), and the
/// keymap's and hooks' problems with their Reload buttons, which act at once.
extension SettingsWindow {
    static let readOnSave = "The keymap in this folder is read on Save."

    func addKeyMapping() {
        addCaption("Keyboard Layout", 28, 48, 464)
        add("STATIC", "Lock in agterm", 0, 28, 76, 120, 18)
        let inputLayout = add("COMBOBOX", "", Self.dropList, 152, 72, 340, 300, id: Control.inputLayout.rawValue)
        fill(inputLayout, ["Off"] + layoutRows.map(\.name),
             selected: original.keyMapping.terminalInputSource.flatMap { id in layoutRows.firstIndex { $0.id == id } }.map { $0 + 1 })
        addCaption("Config Directory", 28, 114, 464)
        add("EDIT", "", Int32(ES_AUTOHSCROLL) | Int32(ES_READONLY) | Self.tabStop, 28, 138, 464, 24, id: Control.configDirectory.rawValue,
            exStyle: Int32(WS_EX_CLIENTEDGE))
        add("BUTTON", "Choose\u{2026}", Self.push, 28, 170, 92, 26, id: Control.chooseConfig.rawValue)
        add("BUTTON", "Use Default", Self.push, 128, 170, 100, 26, id: Control.defaultConfig.rawValue)
        add("STATIC", "The folder holding keymap.conf, hooks.conf, profiles.properties, remote.properties and "
            + "restore-denylist.conf. Save reloads the keymap, hooks and remote commands from it.", 0, 28, 204, 464, 36)
        addCaption("Diagnostics", 28, 246, 464)
        add("EDIT", "", Int32(ES_MULTILINE) | Int32(ES_READONLY) | Int32(WS_VSCROLL) | Self.tabStop, 28, 270, 464, 92,
            id: Control.keymapDiagnostics.rawValue, exStyle: Int32(WS_EX_CLIENTEDGE))
        add("BUTTON", "Reload", Self.push, 28, 368, 92, 28, id: Control.reloadKeymap.rawValue)
        addCaption("Hooks", 28, 406, 464)
        add("EDIT", "", Int32(ES_MULTILINE) | Int32(ES_READONLY) | Int32(WS_VSCROLL) | Self.tabStop, 28, 430, 464, 72,
            id: Control.hooksDiagnostics.rawValue, exStyle: Int32(WS_EX_CLIENTEDGE))
        add("BUTTON", "Reload", Self.push, 28, 508, 92, 28, id: Control.reloadHooks.rawValue)
    }

    /// layoutRows are the installed layouts, plus a saved one Windows no longer has, so the list still shows the choice.
    private var layoutRows: [InputLayoutLock.Layout] {
        guard let saved = original.keyMapping.terminalInputSource, !layouts.contains(where: { $0.id == saved }) else { return layouts }
        return layouts + [InputLayoutLock.Layout(id: saved, name: "\(saved) (unavailable)")]
    }

    /// keyMapping reads the Key Mapping section's layout lock and folder.
    var keyMapping: KeyMappingSettings {
        var settings = original.keyMapping
        let layoutRow = row(.inputLayout)
        settings.terminalInputSource = layoutRows.indices.contains(layoutRow - 1) ? layoutRows[layoutRow - 1].id : nil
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
            : diagnostics.isEmpty ? "No issues." : diagnostics.joined(separator: "\r\n")
        SetWindowTextW(item(.keymapDiagnostics), Array(problems.utf16) + [0])
        let hooks = NativeApp.hooks.diagnostics.map(KeyMappingSettings.diagnosticLine)
        SetWindowTextW(item(.hooksDiagnostics), Array((hooks.isEmpty ? "No issues." : hooks.joined(separator: "\r\n")).utf16) + [0])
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
        case Control.chooseConfig.rawValue where notification == BN_CLICKED:
            if let path = pickFolder("Choose the folder holding keymap.conf", start: configPath) { useConfig(path) }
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
