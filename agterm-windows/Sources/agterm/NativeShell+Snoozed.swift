import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// The Snoozed button and Go to Snoozed…: every open window's snoozed sessions, soonest return first, as a Mac's
/// `WindowLibrary.snoozedAcrossWindows` lists them.
extension NativeShell {
    struct SnoozedEntry {
        let shell: NativeShell
        let store: AppStore
        let session: Session
        let owner: Session
        let until: Date
    }

    static var snoozedRows: [SnoozedEntry] {
        var seen = Set<ObjectIdentifier>()
        return NativeApp.shells.flatMap { shell in
            shell.dashboardStores.filter { seen.insert(ObjectIdentifier($0)).inserted }.flatMap { store in
                store.snoozedSessions().compactMap { session -> SnoozedEntry? in
                    guard let owner = store.snoozeOwner(of: session), let until = owner.snooze?.until else { return nil }
                    return SnoozedEntry(shell: shell, store: store, session: session, owner: owner, until: until)
                }
            }
        }.sorted { $0.until < $1.until }
    }

    /// showSnoozed opens the Snoozed list under its title bar button, or under the bar's left end when the button is
    /// hidden, and runs the action picked on the row it was built for.
    func showSnoozed() {
        let entries = Self.snoozedRows
        let left = titleBar.shows(.snoozed) ? titleBar.span(of: .snoozed).left : titleBar.appIcon.right
        var point = POINT(x: left, y: titleBar.height)
        ClientToScreen(window, &point)
        let rows = entries.map { entry in
            let workspace = entry.store.workspace(forSession: entry.session.id)?.name ?? ""
            let host = entry.store === entry.shell.localStore ? "" : entry.shell.server(of: entry.session.id)?.label ?? ""
            let mode = entry.owner.id == entry.session.id ? entry.store.snoozeMode(of: entry.owner)?.summary ?? "" : L10n.t("shell.snoozedWithParent")
            let back = SnoozeReturnTime(entry.until, now: Date()).inText
            return NativeMenu.SnoozedRow(title: entry.store.listLabel(for: entry.session),
                                         detail: [host, workspace, mode, back].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "),
                                         editsParent: entry.owner.id != entry.session.id,
                                         wakesParent: entry.store.hasSnoozedParent(entry.session), mode: entry.store.snoozeMode(of: entry.owner))
        }
        guard case .snoozed(let index, let action)? = showMenu(NativeMenu.snoozed(rows), owner: window, at: point),
              entries.indices.contains(index) else { return }
        runSnoozed(action, on: entries[index])
    }

    /// runSnoozed acts on a row unless its snooze ended while the list was open, as a Mac's `canActOnSnoozed` checks.
    private func runSnoozed(_ action: NativeMenu.SnoozedAction, on entry: SnoozedEntry) {
        let store = entry.store
        guard let session = store.session(withID: entry.session.id), store.snoozeOwner(of: session)?.id == entry.owner.id else { return }
        switch action {
        case .open:
            _ = entry.shell.reveal(session.id)
        case .unsnooze:
            store.unsnooze([session.id])
        case .snoozeFor(let name):
            guard let seconds = SessionSnooze.preset(name) else { return }
            _ = store.snooze([entry.owner.id], until: Date().addingTimeInterval(seconds))
        case .wakeMode(let mode):
            _ = store.setSnoozeMode(entry.owner.id, mode: mode)
        }
    }
}
