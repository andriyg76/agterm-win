import AgtermWinKit
import agtermCore
import Foundation
import WinSDK

/// A selection made anywhere opens its folded workspace and parent on screen without saving them open (`SidebarReveal`),
/// and a group the selection left folds back: at once after a key or a command, after a click once a second click can no
/// longer follow, and never under a drag or an open rename, as a Mac's sidebar does (upstream #1411).
extension NativeShell {
    private var windowStores: [AppStore] { [localStore] + servers.map(\.remote.store) }

    /// revealSelection opens the groups holding the selected session when the selection or its place changed, unless a
    /// `session select --no-reveal` chose it and it has not moved since, then folds what the selection left.
    func revealSelection(changed: Bool) {
        guard let selected, let store = windowStores.first(where: { $0.session(withID: selected) != nil }) else { return }
        let reveal = SidebarReveal.of(store)
        let moved = reveal.state.moved(selected, in: store)
        guard changed || moved else { return }
        if moved, revealHeld == selected, !changed { revealHeld = nil }
        if revealHeld != selected {
            revealHeld = nil
            if reveal.state.reveal(selected, in: store) { setNeedsRebuild() }
        } else {
            reveal.state.placed(selected, in: store)
        }
        foldBack()
    }

    /// foldBack folds the revealed groups the selection left in every tree of the window, or waits until rows may move.
    func foldBack() {
        let wait = foldWait
        guard wait <= 0 else {
            foldGeneration += 1
            let generation = foldGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.foldGeneration == generation else { return }
                    self.foldBack()
                }
            }
            return
        }
        var folded = false
        for store in windowStores {
            let reveal = SidebarReveal.of(store)
            let holds = selected.map { store.session(withID: $0) != nil && store.selectedSessionID == $0 } ?? false
            if reveal.state.fold(reveal.state.left(store, holdsSelection: holds)) { folded = true }
        }
        if folded { setNeedsRebuild() }
    }

    /// foldWait is how long rows must stay put: a second click can still follow the last row click, a mouse button is
    /// down for a drag, or a rename is open. Zero once they may move.
    private var foldWait: TimeInterval {
        let interval = Double(GetDoubleClickTime()) / 1000
        let sinceClick = ProcessInfo.processInfo.systemUptime - lastRowClick
        if sinceClick < interval { return interval - sinceClick }
        return GetAsyncKeyState(VK_LBUTTON) < 0 || ownRenaming != nil || ownDragSource != nil ? interval : 0
    }

    /// noteSidebarOpen tells each tree's store what the sidebar shows open, which its visible steps read.
    func noteSidebarOpen() {
        for store in windowStores { SidebarReveal.of(store).state.note(store) }
    }

    /// keptFold drops a reveal of the row the user folded or unfolded, so the row shows the fold just saved.
    func keptFold(_ id: Foundation.UUID) {
        for store in windowStores where SidebarReveal.of(store).state.fold([id]) { setNeedsRebuild() }
    }
}
