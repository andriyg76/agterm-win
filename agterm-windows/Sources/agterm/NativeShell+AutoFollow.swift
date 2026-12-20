import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// Settings ▸ Agent Status' auto-follow and cross-window attention navigation, which `AutoFollow` and `AttentionWalk`
/// decide over what each window's sidebar lists.
extension NativeShell {
    static let autoFollowTimer: UINT_PTR = 0xA6EC

    /// noteInput counts a key or a click in a window as the person's activity, which holds that window's auto-follow off.
    static func noteInput(_ message: MSG) {
        switch Int32(message.message) {
        case WM_KEYDOWN, WM_SYSKEYDOWN, WM_LBUTTONDOWN, WM_RBUTTONDOWN, WM_MBUTTONDOWN, WM_MOUSEWHEEL, WM_NCLBUTTONDOWN:
            NativeApp.shell(for: GetAncestor(message.hwnd, UINT(GA_ROOT)))?.noteUserActivity()
        default: break
        }
    }

    func noteUserActivity() {
        localStore.noteUserActivity()
        autoFollow.noteInput(now: Date())
    }

    /// applyAutoFollow takes the window's Agent Status choices; the store keeps them for `tree`'s read-back only, the window fires.
    func applyAutoFollow() {
        let agentStatus = settings.agentStatus, timeout = agentStatus.autoFollow.timeout
        autoFollow.set(timeout: timeout, stayOnActive: agentStatus.autoFollowStayOnActive ?? false, now: Date())
        localStore.autoFollowDrivenByHost = true
        localStore.setAutoFollow(timeout: timeout, stayOnActive: agentStatus.autoFollowStayOnActive ?? false)
        localStore.attentionNavigationAcrossWindows = agentStatus.acrossWindows
        guard let window else { return }
        if timeout == nil { KillTimer(window, Self.autoFollowTimer) } else { SetTimer(window, Self.autoFollowTimer, 1000, nil) }
    }

    func tickAutoFollow() {
        let rows = tagged.map { id in
            let session = hudStore(id)?.session(withID: id)
            return AutoFollow.Row(id: id, status: agentStatus(of: id), changedAt: session?.statusChangedAt, since: session?.statusSince)
        }
        let suppressed = paletteMode != nil || pickPalette != nil || ownRenaming != nil
        guard let target = autoFollow.tick(now: Date(), current: selected, rows: rows, suppressed: suppressed) else { return }
        log("native shell: auto-follow selects blocked session [\(target)]")
        let indicator = agentIndicator(of: target)
        select(target, records: false)
        revealStatusPane(target, indicator)
        if GetForegroundWindow() == window { focus() }
    }

    /// stepAttentionAcrossWindows walks every open window in order, raising the one it lands in; false when it found none.
    func stepAttentionAcrossWindows(forward: Bool) -> Bool {
        let shells = NativeApp.windowOrder
        let windows = shells.map { shell in
            AttentionWalk.Window(id: shell.windowID, sessions: shell.tagged.map { id in
                (id, shell.settings.agentStatus.stops(shell.agentStatus(of: id)))
            })
        }
        guard let step = AttentionWalk.step(from: windowID, selected: selected, in: windows, forward: forward),
              let owner = shells.first(where: { $0.windowID == step.window }) else { return false }
        let indicator = owner.agentIndicator(of: step.session)
        owner.select(step.session, records: true)
        owner.revealStatusPane(step.session, indicator)
        if owner === self { focus() } else { NativeApp.raise(owner) }
        return true
    }
}
