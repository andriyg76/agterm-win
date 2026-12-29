import Foundation
import AgtermWinKit
import agtermCore

/// ServerSave is one Ctrl+Alt+click on a file a server holds, from the click until its copy is saved or failed: the host
/// and the path as clicked, which the Save dialog names, and the panel over the clicked session (upstream #1472).
@MainActor
struct ServerSave {
    let host: String
    let raw: String
    let session: UUID
    let hud: NativeRemoteAttachHud

    /// maxShownPath bounds the clicked path in the dialog, whose middle is cut past it.
    private static let maxShownPath = 300

    /// shownPath is the clicked path as the dialog and the failure panel show it.
    var shownPath: String {
        let half = Self.maxShownPath / 2
        return raw.count > Self.maxShownPath ? "\(raw.prefix(half))…\(raw.suffix(half))" : raw
    }

    /// source names the file for the dialog: two paths can end in the same name.
    var source: String { "\(shownPath) on \(host)" }
}

/// ServerOpeners is this window's side of the `open` rules that run on a server's files and of the saves of them, as a
/// Mac's `RemoteOpeners`: the clicks waiting for the server's offer, the terminal each was clicked in, and each copy in
/// flight. A timeout, a refusal and the copy can race for one click, so each goes through `finish`, and only the caller
/// that retired it acts.
@MainActor
final class ServerOpeners {
    private final class WeakTerminal {
        weak var terminal: NativeTerminal?
        init(_ terminal: NativeTerminal?) { self.terminal = terminal }
    }

    private(set) lazy var book = PendingOpenerClicks()
    let staging = OpenerStaging()
    private var terminals: [UUID: WeakTerminal] = [:]
    private var transfers: [UUID: ReplicaPageServeClient] = [:]
    /// saves outlive their click's retirement until `takeSave`, so whoever retired it can still report on it.
    private var saves: [UUID: ServerSave] = [:]

    /// record books a click in `terminal` when an `open` rule takes a name the path may resolve to; nil sends it plain.
    func record(raw: String, connection: UUID, session: UUID, terminal: NativeTerminal?) -> (click: UUID, selectors: [String])? {
        defer { prune() }
        guard let click = book.record(raw: raw, connection: connection, session: session, rules: Keys.keymap.keymap.openers) else {
            return nil
        }
        terminals[click] = WeakTerminal(terminal)
        return (click, book.selectors(for: click))
    }

    func accept(_ snapshot: PresentationLinkSnapshot, connection: UUID,
                session: UUID) -> (entry: PendingOpenerClicks.Entry, rule: FileOpener)? {
        defer { prune() }
        return book.accept(snapshot, connection: connection, session: session)
    }

    /// record books the click `save` came from; nil when its path names no file.
    func record(_ save: ServerSave, connection: UUID) -> UUID? {
        guard let click = book.recordSave(raw: save.raw, connection: connection, session: save.session) else { return nil }
        saves[click] = save
        return click
    }

    /// acceptSave takes the one offer a booked save may get and returns that save.
    func acceptSave(_ snapshot: PresentationLinkSnapshot, connection: UUID, session: UUID) -> ServerSave? {
        book.acceptSave(snapshot, connection: connection, session: session).flatMap { saves[$0.click] }
    }

    func save(for click: UUID) -> ServerSave? { saves[click] }

    /// takeSave hands over the save of a retired click, to be finished or reported once; nil for a click of a rule.
    func takeSave(_ click: UUID) -> ServerSave? { saves.removeValue(forKey: click) }

    func terminal(for click: UUID) -> NativeTerminal? { terminals[click]?.terminal }

    func begin(_ click: UUID, channel: ReplicaPageServeClient) { transfers[click] = channel }

    /// transfers says whether `channel` still carries `click`'s file, false once anything ended either.
    func transfers(_ click: UUID, on channel: ReplicaPageServeClient) -> Bool { transfers[click] === channel }

    /// endTransfer closes a click's channel, leaving the click booked for what runs on the copy.
    func endTransfer(_ click: UUID) {
        transfers.removeValue(forKey: click)?.close()
    }

    /// finish retires `click` and ends its transfer; the entry only for the caller that retired it.
    @discardableResult
    func finish(_ click: UUID) -> PendingOpenerClicks.Entry? {
        guard let entry = book.retire(click) else { return nil }
        endTransfer(click)
        prune()
        return entry
    }

    /// teardown ends every click of a stream that went away and returns the ones whose copy was in flight and every save.
    func teardown(connection: UUID) -> [PendingOpenerClicks.Entry] {
        let gone = book.teardown(connection: connection)
        for entry in gone { endTransfer(entry.click) }
        prune()
        return gone.filter { $0.inFlight || $0.saves }
    }

    /// overdue retires the copies still reading past the read deadline and the saves no offer reached, and returns them,
    /// for the caller to report; a click whose bytes all arrived is being staged and is left to it.
    func overdue() -> [PendingOpenerClicks.Entry] {
        book.expire()
        let late = book.overdue().filter { (!$0.inFlight || transfers[$0.click] != nil) && finish($0.click) != nil }
        prune()
        return late
    }

    var isIdle: Bool { book.isEmpty && terminals.isEmpty && transfers.isEmpty && saves.isEmpty }

    // the book also expires clicks inside record and accept without naming them, so the side tables follow it
    private func prune() {
        terminals = terminals.filter { book.contains($0.key) }
        for click in transfers.keys where !book.contains(click) { endTransfer(click) }
    }
}
