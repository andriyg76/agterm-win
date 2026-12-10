import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Settings ▸ Agent Status: the agent skill, each status's color and shape, the blocked sound, when typing clears a
/// status, and attention navigation.
extension SettingsWindow {
    static let statusResets: [(StatusReset, String)] = [StatusReset.firstKey, .enter, .never].map {
        ($0, L10n.t("settings.agentStatus.reset.\($0.rawValue)"))
    }
    static let statusControls: [(AgentStatus, color: Control, shape: Control)] = [
        (.active, .activeColor, .activeShape), (.blocked, .blockedColor, .blockedShape), (.completed, .completedColor, .completedShape),
    ]

    func addAgentStatus() {
        let settings = original.agentStatus
        addCaption(L10n.t("settings.agentStatus.skill"), 28, 48, 464)
        add("STATIC", L10n.t("settings.agentStatus.skillHint"), 0, 28, 70, 464, 36)
        add("BUTTON", L10n.t("settings.agentStatus.installSkill"), Self.push, 28, 112, 180, 28, id: Control.installSkill.rawValue)
        addCaption(L10n.t("settings.agentStatus.colors"), 28, 158, 464)
        for (index, (status, color, shape)) in Self.statusControls.enumerated() {
            let top = 184 + Int32(index) * 30
            add("STATIC", L10n.t("value.agentStatus.\(status.rawValue)"), 0, 28, top + 4, 120, 18)
            add("BUTTON", "", Self.push, 152, top, 100, 26, id: color.rawValue)
            let shapes = add("COMBOBOX", "", Self.dropList, 264, top + 1, 160, 300, id: shape.rawValue)
            fill(shapes, StatusShape.allCases.map { "\(StatusGlyph.character($0))  \(L10n.t("value.statusShape.\($0.rawValue)"))" },
                 selected: StatusShape.allCases.firstIndex(of: settings.shape(status)))
            if settings.hasColor(status) { statusColors[status] = settings.rgb(status) }
            showColor(status)
        }
        addCaption(L10n.t("settings.agentStatus.sound"), 28, 282, 464)
        add("STATIC", L10n.t("settings.agentStatus.blockedSound"), 0, 28, 310, 120, 18)
        let blockedSound = add("COMBOBOX", "", Self.dropList, 152, 306, 220, 300, id: Control.blockedSound.rawValue)
        fill(blockedSound, [L10n.t("settings.agentStatus.noSound")] + StatusSound.names.map(\.name),
             selected: original.blockedStatusSound.flatMap { name in StatusSound.names.firstIndex { $0.name == name } }.map { $0 + 1 })
        addCaption(L10n.t("settings.agentStatus.typing"), 28, 348, 464)
        add("STATIC", L10n.t("settings.agentStatus.statusReset"), 0, 28, 376, 120, 18)
        let statusReset = add("COMBOBOX", "", Self.dropList, 152, 372, 220, 200, id: Control.statusReset.rawValue)
        fill(statusReset, Self.statusResets.map(\.1), selected: Self.statusResets.firstIndex { $0.0 == settings.reset })
        addCaption(L10n.t("settings.agentStatus.navigation"), 28, 414, 464)
        check(add("BUTTON", L10n.t("settings.agentStatus.includesActive"), Self.toggle, 28, 440, 464, 22, id: Control.includesActive.rawValue),
              settings.includesActive)
        add("BUTTON", L10n.t("settings.agentStatus.resetDefaults"), Self.push, 28, 478, 140, 28, id: Control.resetStatus.rawValue)
    }

    /// agentStatus reads the Agent Status section's glyph, typing and navigation controls.
    var agentStatus: AgentStatusSettings {
        var settings = original.agentStatus
        for (status, _, shape) in Self.statusControls {
            let shapeRow = row(shape)
            settings.set(status, rgb: statusColors[status],
                         shape: StatusShape.allCases.indices.contains(shapeRow) ? StatusShape.allCases[shapeRow] : .circle)
        }
        let resetRow = row(.statusReset)
        let reset = Self.statusResets.indices.contains(resetRow) ? Self.statusResets[resetRow].0 : .firstKey
        settings.statusReset = reset == .firstKey ? nil : reset.rawValue
        settings.attentionIncludesActive = checked(.includesActive) ? true : nil
        return settings
    }

    /// blockedSoundName is the picked row's sound; row 0 is None.
    var blockedSoundName: String? {
        let soundRow = row(.blockedSound)
        return soundRow > 0 && soundRow <= StatusSound.names.count ? StatusSound.names[soundRow - 1].name : nil
    }

    /// showColor writes `status`'s color on its swatch as macOS's color well shows it, its hex value.
    private func showColor(_ status: AgentStatus) {
        guard let control = Self.statusControls.first(where: { $0.0 == status })?.color else { return }
        let rgb = statusColors[status] ?? AgentStatusSettings().rgb(status) ?? 0
        SetWindowTextW(item(control), Array(String(format: "#%06X", rgb).utf16) + [0])
    }

    /// pickColor opens the system color dialog on `status`'s color and keeps what it returns.
    private func pickColor(_ status: AgentStatus) {
        let rgb = statusColors[status] ?? AgentStatusSettings().rgb(status) ?? 0
        var custom = [COLORREF](repeating: 0xFFFFFF, count: 16)
        var dialog = CHOOSECOLORW()
        dialog.lStructSize = DWORD(MemoryLayout<CHOOSECOLORW>.size)
        dialog.hwndOwner = window
        dialog.rgbResult = COLORREF((rgb & 0xFF) << 16 | (rgb & 0xFF00) | (rgb >> 16) & 0xFF)
        dialog.Flags = DWORD(CC_RGBINIT | CC_FULLOPEN)
        let picked = custom.withUnsafeMutableBufferPointer { colors in
            dialog.lpCustColors = colors.baseAddress
            return ChooseColorW(&dialog)
        }
        guard picked else { return }
        let chosen = UInt32(dialog.rgbResult)
        statusColors[status] = (chosen & 0xFF) << 16 | (chosen & 0xFF00) | (chosen >> 16) & 0xFF
        showColor(status)
    }

    /// resetAgentStatus puts the glyphs, typing and navigation controls back to macOS's defaults, as its Reset does.
    private func resetAgentStatus() {
        statusColors = [:]
        for (status, _, shape) in Self.statusControls {
            showColor(status)
            SendMessageW(item(shape), UINT(CB_SETCURSEL), WPARAM(StatusShape.allCases.firstIndex(of: .circle) ?? 0), 0)
        }
        SendMessageW(item(.statusReset), UINT(CB_SETCURSEL), 0, 0)
        check(item(.includesActive), false)
    }

    /// agentStatusCommand answers Agent Status's controls; false for another section's.
    func agentStatusCommand(_ id: Int32, notification: Int32) -> Bool {
        switch id {
        case Control.installSkill.rawValue where notification == BN_CLICKED:
            let outcome = installAgentSkill()
            nt_message_box(UnsafeMutableRawPointer(window), Array(outcome.text.utf16) + [0], Array(outcome.title.utf16) + [0],
                           UINT(MB_OK) | UINT(outcome.warning ? MB_ICONWARNING : MB_ICONINFORMATION))
        case Control.activeColor.rawValue where notification == BN_CLICKED: pickColor(.active)
        case Control.blockedColor.rawValue where notification == BN_CLICKED: pickColor(.blocked)
        case Control.completedColor.rawValue where notification == BN_CLICKED: pickColor(.completed)
        case Control.resetStatus.rawValue where notification == BN_CLICKED: resetAgentStatus()
        case Control.blockedSound.rawValue where notification == CBN_SELCHANGE:
            if !loading, let name = blockedSoundName { StatusSoundPlayer.shared.preview(name) }
        default: return false
        }
        return true
    }
}
