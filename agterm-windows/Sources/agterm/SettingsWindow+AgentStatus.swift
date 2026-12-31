import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Settings ▸ Agent Status: the agent skill, each status's color and shape, the blocked sound, when typing clears a
/// status, and attention navigation.
extension SettingsWindow {
    static var statusResets: [(StatusReset, String)] {
        [(.firstKey, L10n.t("value.badgeReset.firstKey")), (.enter, L10n.t("value.badgeReset.enter")), (.never, L10n.t("value.badgeReset.never"))]
    }
    static var autoFollows: [(AppSettings.AutoFollowAttention, String)] {
        [(.off, L10n.t("value.badgeReset.never")), (.s5, L10n.t("value.autoFollow.seconds", ["seconds": "5"])),
         (.s10, L10n.t("value.autoFollow.seconds", ["seconds": "10"])), (.s30, L10n.t("value.autoFollow.seconds", ["seconds": "30"])),
         (.s60, L10n.t("value.autoFollow.seconds", ["seconds": "60"])), (.m5, L10n.t("value.autoFollow.minutes", ["minutes": "5"]))]
    }
    static let statusControls: [(AgentStatus, color: Control, shape: Control)] = [
        (.active, .activeColor, .activeShape), (.blocked, .blockedColor, .blockedShape), (.completed, .completedColor, .completedShape),
    ]

    func addAgentStatus() {
        let settings = original.agentStatus
        addCaption(L10n.t("settings.agentStatus.skill"), 28, 48, 464)
        add("STATIC", L10n.t("settings.agentStatus.skillHint"), 0, 28, 70, 464, 36)
        add("BUTTON", L10n.t("settings.agentStatus.installSkill"), Self.push, 28, 112, 180, 28, id: Control.installSkill.rawValue)
        add("BUTTON", L10n.t("settings.agentStatus.installHooks"), Self.push, 220, 112, 180, 28, id: Control.installHooks.rawValue)
        addCaption(L10n.t("settings.agentStatus.colors"), 28, 158, 464)
        for (index, (status, color, shape)) in Self.statusControls.enumerated() {
            let top = 184 + Int32(index) * 30
            add("STATIC", L10n.t("value.status.\(status.rawValue)"), 0, 28, top + 4, 120, 18)
            add("BUTTON", "", Self.push, 152, top, 100, 26, id: color.rawValue)
            let shapes = add("COMBOBOX", "", Self.dropList, 264, top + 1, 160, 300, id: shape.rawValue)
            fill(shapes, StatusShape.allCases.map { "\(StatusGlyph.character($0))  \(L10n.t("value.shape.\($0.rawValue)"))" },
                 selected: StatusShape.allCases.firstIndex(of: settings.shape(status)))
            if settings.hasColor(status) { statusColors[status] = settings.rgb(status) }
            showColor(status)
        }
        addCaption(L10n.t("settings.agentStatus.sound"), 28, 282, 464)
        add("STATIC", L10n.t("settings.agentStatus.blockedSound"), 0, 28, 310, 120, 18)
        let blockedSound = add("COMBOBOX", "", Self.dropList, 152, 306, 220, 300, id: Control.blockedSound.rawValue)
        fill(blockedSound, [L10n.t("value.none")] + StatusSound.names.map { StatusSound.label($0.name) },
             selected: original.blockedStatusSound.flatMap { name in StatusSound.names.firstIndex { $0.name == name } }.map { $0 + 1 })
        addCaption(L10n.t("settings.agentStatus.typing"), 28, 348, 464)
        add("STATIC", L10n.t("settings.agentStatus.statusReset"), 0, 28, 376, 120, 18)
        let statusReset = add("COMBOBOX", "", Self.dropList, 152, 372, 220, 200, id: Control.statusReset.rawValue)
        fill(statusReset, Self.statusResets.map(\.1), selected: Self.statusResets.firstIndex { $0.0 == settings.reset })
        addCaption(L10n.t("settings.agentStatus.navigation"), 28, 414, 464)
        check(add("BUTTON", L10n.t("settings.agentStatus.includesActive"), Self.toggle, 28, 440, 464, 22, id: Control.includesActive.rawValue),
              settings.includesActive)
        check(add("BUTTON", L10n.t("settings.agentStatus.acrossWindows"), Self.toggle, 28, 466, 464, 22, id: Control.acrossWindows.rawValue),
              settings.acrossWindows)
        add("STATIC", L10n.t("settings.agentStatus.autoFollow"), 0, 28, 500, 200, 18)
        let autoFollow = add("COMBOBOX", "", Self.dropList, 232, 496, 160, 200, id: Control.autoFollow.rawValue)
        fill(autoFollow, Self.autoFollows.map(\.1), selected: Self.autoFollows.firstIndex { $0.0 == settings.autoFollow })
        // the Mac's toggle reads the other way round from the stored field: on is stayOnActive nil
        let away = add("BUTTON", L10n.t("settings.agentStatus.autoFollowAway"), Self.toggle, 28, 526, 464, 22, id: Control.autoFollowAway.rawValue)
        check(away, settings.autoFollowStayOnActive != true)
        EnableWindow(away, settings.autoFollow != .off)
        add("BUTTON", L10n.t("settings.agentStatus.reset"), Self.push, 28, 558, 140, 28, id: Control.resetStatus.rawValue)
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
        settings.attentionNavigationAcrossWindows = checked(.acrossWindows) ? true : nil
        settings.autoFollowAttention = selectedAutoFollow == .off ? nil : selectedAutoFollow.rawValue
        settings.autoFollowStayOnActive = checked(.autoFollowAway) ? nil : true
        return settings
    }

    private var selectedAutoFollow: AppSettings.AutoFollowAttention {
        let picked = row(.autoFollow)
        return Self.autoFollows.indices.contains(picked) ? Self.autoFollows[picked].0 : .off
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
        check(item(.acrossWindows), false)
        SendMessageW(item(.autoFollow), UINT(CB_SETCURSEL), 0, 0)
        check(item(.autoFollowAway), true)
        EnableWindow(item(.autoFollowAway), false)
    }

    /// agentStatusCommand answers Agent Status's controls; false for another section's.
    func agentStatusCommand(_ id: Int32, notification: Int32) -> Bool {
        switch id {
        case Control.installHooks.rawValue where notification == BN_CLICKED:
            guard Keys.isolatedState == nil else {
                AppDialogs.present(.notice(L10n.t("hooks.isolated")), owner: window)
                return true
            }
            NativeApp.settings.installAgentHooks = true
            NativeApp.saveSettings()
            installAgentHooks(version: NativeApp.version) { [weak self] result in
                AppDialogs.present(.notice(result), owner: self?.window)
            }
        case Control.installSkill.rawValue where notification == BN_CLICKED:
            let outcome = installAgentSkill()
            nt_message_box(UnsafeMutableRawPointer(window), Array(outcome.text.utf16) + [0], Array(outcome.title.utf16) + [0],
                           UINT(MB_OK) | UINT(outcome.warning ? MB_ICONWARNING : MB_ICONINFORMATION))
        case Control.activeColor.rawValue where notification == BN_CLICKED: pickColor(.active)
        case Control.blockedColor.rawValue where notification == BN_CLICKED: pickColor(.blocked)
        case Control.completedColor.rawValue where notification == BN_CLICKED: pickColor(.completed)
        case Control.resetStatus.rawValue where notification == BN_CLICKED: resetAgentStatus()
        case Control.autoFollow.rawValue where notification == CBN_SELCHANGE: EnableWindow(item(.autoFollowAway), selectedAutoFollow != .off)
        case Control.blockedSound.rawValue where notification == CBN_SELCHANGE:
            if !loading, let name = blockedSoundName { StatusSoundPlayer.shared.preview(name) }
        default: return false
        }
        return true
    }
}
