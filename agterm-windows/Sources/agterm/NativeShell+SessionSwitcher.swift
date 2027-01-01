import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// The Ctrl+Tab recent-session switcher and the title bar's recent-sessions menu, macOS's `SessionSwitcher` and
/// `WindowContentView+RecentSessions`. The switcher shows its frozen list in the palette's panel without the field, so
/// the terminal keeps the keyboard and the message loop drives the highlight.
extension NativeShell {
    /// handleSessionSwitch takes the switcher's keys before any window sees them: the terminal never gets Ctrl+Tab.
    static func handleSessionSwitch(_ message: MSG) -> Bool {
        let down = message.message == UINT(WM_KEYDOWN) || message.message == UINT(WM_SYSKEYDOWN)
        guard down || message.message == UINT(WM_KEYUP) || message.message == UINT(WM_SYSKEYUP),
              let shell = NativeApp.shell(for: GetAncestor(message.hwnd, UINT(GA_ROOT))) else { return false }
        let held = { (key: Int32) in GetKeyState(key) < 0 }
        guard let key = SessionSwitcher.key(virtualKey: Int32(truncatingIfNeeded: message.wParam), down: down, control: held(VK_CONTROL),
                                            shift: held(VK_SHIFT), alt: held(VK_MENU), win: held(VK_LWIN) || held(VK_RWIN),
                                            active: shell.switcher.isActive) else { return false }
        switch key {
        case .cycle(let reverse):
            guard shell.canSwitchSessions else {
                shell.cancelSessionSwitch()
                return true
            }
            if shell.switcher.isActive {
                shell.switcher.advance(reverse: reverse)
                shell.showSessionSwitch()
            } else {
                shell.beginSessionSwitch()
            }
            return true
        case .cancel:
            shell.cancelSessionSwitch()
            return true
        case .release:
            shell.commitSessionSwitch()
            return false
        }
    }

    /// pageCtrlTab runs the switcher for a Ctrl-Tab pressed in a page, which the message loop never sees: one agterm took
    /// from the page, or one a `--ctrl-tab` page left unused (upstream #1520). With Control still down the window takes the
    /// keyboard, so its release commits as over a terminal; a press whose Control is already up switches at once.
    func pageCtrlTab(reverse: Bool) {
        guard canSwitchSessions else {
            cancelSessionSwitch()
            return
        }
        if switcher.isActive {
            switcher.advance(reverse: reverse)
            showSessionSwitch()
        } else {
            // a first press starts at the previous session either way, as over a terminal
            beginSessionSwitch()
        }
        guard switcher.isActive else { return }
        if GetAsyncKeyState(VK_CONTROL) < 0 {
            SetFocus(window)
        } else {
            commitSessionSwitch()
        }
    }

    var canSwitchSessions: Bool {
        SessionSwitcher.canSwitch(zoomed: zoomed, dashboardOpen: dashboard != nil, modalPending: pickController.modalPending,
                                  paletteOpen: paletteMode != nil || pickPalette != nil)
    }

    /// recentMenuSessions are the recent-sessions menu's rows, which also enable its button.
    var recentMenuSessions: [Foundation.UUID] {
        SessionSwitcher.menuCandidates(recent: recentSessions, navigable: tagged, selected: selected)
    }

    private func beginSessionSwitch() {
        switcher.begin(SessionSwitcher.candidates(recent: recentSessions, navigable: tagged))
        guard switcher.isActive else { return }
        log(.trace, "native shell: session switch over \(switcher.ordered.count) session(s)")
        showSessionSwitch()
    }

    private func showSessionSwitch() {
        guard let palette else { return }
        let lines = switcher.ordered.map { id in
            let (title, subtitle) = switchRow(id)
            return (Array(title.utf16) + [0], Array(subtitle.utf16) + [0], Array(statusText(id).utf16) + [0], true)
        }
        let (left, top, width) = paletteFrame
        nt_palette_show_list(palette, left, top, width)
        withPaletteRows(lines) { nt_palette_set_rows(palette, $0, Int32(lines.count), Int32(switcher.highlighted)) }
    }

    private func commitSessionSwitch() {
        defer { cancelSessionSwitch() }
        guard canSwitchSessions, let target = switcher.commitTarget(open: Set(tagged)) else { return }
        log("native shell: session switch to \(target)")
        select(target, records: true)
        focus()
    }

    func cancelSessionSwitch() {
        guard switcher.isActive else { return }
        switcher.end()
        if let palette, paletteMode == nil, pickPalette == nil { nt_palette_close(palette) }
    }

    /// showRecentSessions opens the recent-sessions button's menu under it and selects the session picked.
    func showRecentSessions(under button: TitleBar.Button) {
        let ids = recentMenuSessions
        var point = POINT(x: titleBar.span(of: button).left, y: titleBar.height)
        ClientToScreen(window, &point)
        let entries = NativeMenu.recentSessions(ids.map { id in
            let (title, subtitle) = switchRow(id)
            return (title: title, detail: [subtitle, statusText(id)].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
        })
        guard case .recentSession(let index)? = showMenu(entries, owner: window, at: point), ids.indices.contains(index),
              tagged.contains(ids[index]) else { return }
        select(ids[index], records: true)
        focus()
    }

    /// switchRow is a session's title and its place: the named workspace, under the server's label for a server session.
    private func switchRow(_ id: Foundation.UUID) -> (String, String) {
        let title = name(of: id) ?? ""
        if local(id) != nil {
            let workspace = localStore.workspace(forSession: id)
            return (title, workspace?.isRoot == false ? workspace?.name ?? "" : "")
        }
        for server in servers {
            guard let workspace = server.remote.store.workspace(forSession: id) else { continue }
            return (title, workspace.isRoot ? server.label : "\(server.label) \u{00B7} \(workspace.name)")
        }
        return (title, "")
    }

    private func statusText(_ id: Foundation.UUID) -> String {
        guard let status = agentStatus(of: id), status != .idle else { return "" }
        return status.rawValue.capitalized
    }
}
