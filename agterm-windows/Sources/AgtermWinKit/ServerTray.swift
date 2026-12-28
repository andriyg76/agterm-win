import Foundation
import agtermCore

/// ServerTrayStatus is what agterm-server's tray icon knows about the server (#948): read from its socket, its process and
/// the state directory's lock, and from the last start the icon made.
public struct ServerTrayStatus: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case running(sessions: Int, clients: [ControlServerClient])
        case starting
        case stopping
        case stopped
        /// failed is a start the icon made that brought up no server; `reason` is its last line.
        case failed(reason: String)
        /// agtermServes is the state directory held with no agterm-server running: agterm on this PC serves the sessions.
        case agtermServes
    }

    public var state: State
    /// version is the server's own, from `version` while it runs, else the installed exe's.
    public var version: String
    /// update is a newer release `ServerUpdate.decide` offers; nil for none, a dev build or a copy a package manager owns.
    public var update: String?
    /// since is when the running server's process started.
    public var since: Date?

    public init(state: State, version: String, update: String? = nil, since: Date? = nil) {
        self.state = state
        self.version = version
        self.update = update
        self.since = since
    }

    public var connected: Int {
        guard case .running(_, let clients) = state else { return 0 }
        return clients.reduce(0) { $0 + $1.connections }
    }
}

/// ServerTray words and arranges the tray icon: its picture, its tooltip and its menu, as the mock-ups approved in #948.
public enum ServerTray {
    public enum Icon: String, Sendable { case running, stopped, failed, update }

    public enum Item: Equatable, Sendable {
        case open, pair, update(String), restart, stop, start, signIn(Bool), openAgterm, openLog, quit(serverRuns: Bool)
    }

    public static func icon(_ status: ServerTrayStatus) -> Icon {
        switch status.state {
        case .running: status.update == nil ? .running : .update
        case .failed: .failed
        case .starting, .stopping, .stopped, .agtermServes: .stopped
        }
    }

    /// summary is the state line under the menu's title, and the tooltip after "agterm-server: ".
    public static func summary(_ status: ServerTrayStatus) -> String {
        switch status.state {
        case .running(let sessions, _):
            var parts = ["Running", count(sessions, "session")]
            if status.connected > 0 { parts.append("\(status.connected) connected") }
            return parts.joined(separator: " · ")
        case .starting: return "Starting…"
        case .stopping: return "Stopping…"
        case .stopped: return "Stopped"
        case .failed: return "Failed to start"
        case .agtermServes: return "agterm on this PC serves the sessions"
        }
    }

    public static func title(_ status: ServerTrayStatus) -> String { "agterm-server \(status.version)" }

    /// tooltip stays inside the notification area's 127 characters.
    public static func tooltip(_ status: ServerTrayStatus) -> String {
        let text: String
        switch status.state {
        case .running where status.update != nil: text = "running · \(status.update!) available"
        case .failed: text = "failed to start · open for details"
        default: text = summary(status).prefix(1).lowercased() + summary(status).dropFirst()
        }
        return String(("agterm-server: " + text).prefix(127))
    }

    /// menu is the menu's sections, separated in the menu by lines, below its title and state line.
    public static func menu(_ status: ServerTrayStatus, signIn: Bool, agtermInstalled: Bool) -> [[Item]] {
        var first: [Item] = [.open]
        var server: [Item] = []
        switch status.state {
        case .running:
            first.append(.pair)
            if let update = status.update { first.append(.update(update)) }
            server = [.restart, .stop]
        case .stopped, .failed:
            first += [.start, .pair]
        case .starting, .stopping, .agtermServes:
            first.append(.pair)
        }
        var settings: [Item] = [.signIn(signIn)]
        if agtermInstalled { settings.append(.openAgterm) }
        settings.append(.openLog)
        let runs: Bool
        if case .running = status.state { runs = true } else { runs = false }
        return [first, server, settings, [.quit(serverRuns: runs)]].filter { !$0.isEmpty }
    }

    /// label is an item's text with its access key after `&`, and a tab before what Windows draws at the right.
    public static func label(_ item: Item) -> String {
        switch item {
        case .open: "&Open agterm-server"
        case .pair: "&Pair a phone…"
        case .update(let version): "&Update to \(version)"
        case .restart: "&Restart the server"
        case .stop: "&Stop the server…"
        case .start: "&Start the server"
        case .signIn: "Start when I sign &in"
        case .openAgterm: "Open &agterm"
        case .openLog: "Open the &log"
        case .quit(let serverRuns): serverRuns ? "&Quit the icon\tserver keeps running" : "&Quit the icon"
        }
    }

    /// Window is the text of the window's top: the state, a line under it, and a note that explains a state the server
    /// cannot leave by itself.
    /// WindowLabel is the text of the window's buttons and switch. The window's skin draws them itself, with no
    /// mnemonics, so none carries an "&" (the menu's labels do, where Windows draws them).
    public enum WindowLabel: String, CaseIterable, Sendable {
        case start = "Start"
        case restart = "Restart"
        case stop = "Stop\u{2026}"
        case pair = "Pair a phone\u{2026}"
        case remove = "Remove"
        case signIn = "Start agterm-server when I sign in to Windows"
        case openLog = "Open the log"
        case close = "Close"
    }

    public struct Window: Equatable, Sendable {
        public let heading: String
        public let detail: String
        public let note: String?
    }

    public static func window(_ status: ServerTrayStatus, now: Date = Date(), timeZone: TimeZone = .current) -> Window {
        let version = status.version.isEmpty ? "" : status.version
        switch status.state {
        case .running(let sessions, _):
            var parts = [version]
            if let since = status.since { parts.append("since " + ServerClientRow.since(since, now: now, timeZone: timeZone)) }
            parts.append(count(sessions, "session"))
            return Window(heading: "Running", detail: parts.filter { !$0.isEmpty }.joined(separator: " · "), note: nil)
        case .starting: return Window(heading: "Starting…", detail: version, note: nil)
        case .stopping: return Window(heading: "Stopping…", detail: version, note: nil)
        case .stopped:
            return Window(heading: "Stopped", detail: version.isEmpty ? "" : "Version \(version)",
                          note: "A paired phone reaches its sessions once the server runs.")
        case .failed(let reason):
            return Window(heading: "Failed to start", detail: ["Version \(version)", reason].filter { $0 != "Version " }.joined(separator: " · "),
                          note: nil)
        case .agtermServes:
            return Window(heading: "Stopped", detail: version.isEmpty ? "" : "Version \(version)",
                          note: "agterm on this PC already serves its sessions, so the server cannot take them. Quit agterm and start the server, or keep using agterm.")
        }
    }

    /// clientLine is one row of Connected now, as one line: "iPhone · 192.0.2.4 · since 09:02".
    public static func clientLine(_ client: ControlServerClient, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let row = ServerClientRow.row(client, now: now, timeZone: timeZone)
        return row.title + " · " + row.detail
    }

    /// introduction is the one notification the icon shows the first time it starts: where Windows put it, how to keep it
    /// in view, and that the server is stopped when it is. A click on it opens the taskbar's settings.
    public static func introduction(_ status: ServerTrayStatus) -> (title: String, text: String) {
        var text = "Its icon is under ^ on the taskbar. To keep it in view, drag it onto the taskbar, or click here and turn it on under Other system tray icons."
        switch status.state {
        case .stopped, .failed: text = "The server is stopped: start it from the icon's menu. " + text
        default: break
        }
        return ("agterm-server runs in the notification area", text)
    }

    /// stopQuestion is what Stop asks, or nil when nobody is connected and no session runs, and Stop stops at once.
    public static func stopQuestion(_ status: ServerTrayStatus) -> String? {
        guard case .running(let sessions, let clients) = status.state, sessions > 0 || !clients.isEmpty else { return nil }
        var paragraphs: [String] = []
        if !clients.isEmpty {
            let who = clients.map { client -> String in
                let row = ServerClientRow.row(client)
                let kind = row.kind == .unnamed && client.address != nil ? "a device" : row.title
                return client.address.map { "\(kind) (\($0))" } ?? kind
            }
            paragraphs.append("\(status.connected) connected now lose the connection: \(list(who)).")
        }
        var sessionsLine = sessions == 1 ? "The session keeps running." : "The \(sessions) sessions keep running."
        if sessions == 0 { sessionsLine = "" }
        paragraphs.append((sessionsLine + " When the server starts again it takes them back, and agterm on a Mac connects again by itself.")
            .trimmingCharacters(in: .whitespaces))
        paragraphs.append("Until then no phone or Mac reaches this PC's sessions. Signing out of Windows or restarting it still ends them.")
        return paragraphs.joined(separator: "\n\n")
    }

    private static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items.last!
    }

    private static func count(_ value: Int, _ noun: String) -> String { "\(value) \(noun)\(value == 1 ? "" : "s")" }
}
