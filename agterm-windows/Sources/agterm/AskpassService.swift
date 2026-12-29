import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// AskpassService answers what a server window's ssh asks (#588): it serves the askpass pipe, gives each remote with an
/// open server window a token and the environment that lets its commands ask, and shows each question in that window.
/// One question per (window, prompt) is on screen: an identical one asked meanwhile waits for it. Cancel and a refused
/// host key hold the window's logins until Retry.
@MainActor
final class AskpassService {
    static let shared = AskpassService()

    private var pipe: String?
    private var failed = false
    private var books: [String: AskpassBook<SealedSecret>] = [:]

    /// Question is one helper's request, waiting for an answer.
    private final class Question {
        let connection: UnsafeMutableRawPointer
        let host: String
        let prompt: String
        let asker: UInt64
        var answered = false

        init(connection: UnsafeMutableRawPointer, host: String, prompt: String, asker: UInt64) {
            self.connection = connection
            self.host = host
            self.prompt = prompt
            self.asker = asker
        }
    }

    /// Shown is a question on screen and the identical ones that wait for its answer.
    private typealias Shown = AskpassWaiting<Question>

    private var shown: [String: Shown] = [:]
    /// placed is the server window each shown question is up in, by the question's key.
    private var placed: [String: String] = [:]
    /// leaving is a window that is closing: no question is asked in it any more.
    private var leaving: String?

    private static func key(_ host: String, _ prompt: String) -> String { host + "\u{0}" + prompt }

    // MARK: the environment

    /// windows are the open server windows of each host: its two origin windows of one Mac share what it keeps.
    private var windows = AskpassWindows()

    /// open lets `host`'s commands ask from now on: its server window `window` opened. Retry calls it again.
    func open(_ host: String, window: String) {
        windows.opened(host, window: window)
        guard let pipe = start(), let helper = Self.helper else { return }
        AskpassAccess.shared.open(host, pipe: pipe, helper: helper)
    }

    /// forget drops `host`'s kept answers, its token and its questions once `window`, its last open window, closed or
    /// stopped; while another window of `host` stays open they stay with it.
    func forget(_ host: String, window: String) {
        guard windows.closed(host, window: window) else { return move(from: window) }
        AskpassAccess.shared.close(host)
        books[host]?.reset()
        books[host] = nil
        for (key, question) in shown where question.first.host == host {
            shown[key] = nil
            question.dismiss?()
            ([question.first] + question.waiting).forEach(refuse)
        }
    }

    /// leave is server window `window` closing, before its dialogs go: what is up in it is asked again in another window
    /// of the same host, or refused when none is open, since its dialog going is no Cancel, which would hold the host's
    /// logins in the window that stays.
    func leave(_ window: String) { move(from: window) }

    private func move(from window: String) {
        leaving = window
        defer { leaving = nil }
        for (key, open) in shown where placed[key] == window {
            shown[key] = nil
            placed[key] = nil
            open.dismiss?()
            log("askpass: \(open.first.host): its question moves on from the closing window")
            decide(open.first)
            if let now = shown[key] { open.waiting.forEach(now.wait) } else { open.waiting.forEach(decide) }
        }
    }

    /// resume lifts the hold Cancel left on `host`, for its window's Retry; what was kept stays.
    func resume(_ host: String) {
        guard let book = books[host], book.held != nil else { return }
        book.reset()
    }

    /// helper is the helper ssh runs: the one beside agterm.exe, or for a packaged agterm a copy in the package's own
    /// per-user folder, since WSL may not run a program under C:\Program Files\WindowsApps (exec is refused there:
    /// "ssh_askpass: exec(…): Permission denied", seen on winx64 with winget's exe) while Windows' ssh may.
    private static let helper: String? = {
        guard let folder = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        let beside = folder.appendingPathComponent(Askpass.helperName)
        guard FileManager.default.fileExists(atPath: beside.path) else { return nil }
        var family = [UInt16](repeating: 0, count: 256)
        guard nt_package_family(&family, UInt32(family.count)) != 0,
              let local = ProcessInfo.processInfo.environment["LOCALAPPDATA"] else { return beside.path }
        // the Packages folder itself is not redirected, so ssh and WSL see this path as written
        let copy = URL(fileURLWithPath: local).appendingPathComponent("Packages")
            .appendingPathComponent(String(decodingCString: family, as: UTF16.self))
            .appendingPathComponent("LocalCache").appendingPathComponent("askpass").appendingPathComponent(Askpass.helperName)
        do {
            let wanted = try Data(contentsOf: beside)
            if (try? Data(contentsOf: copy)) != wanted {
                try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                try wanted.write(to: copy, options: .atomic)
                log("askpass: the packaged helper is copied to \(copy.path)")
            }
            return copy.path
        } catch {
            log(.warn, "askpass: could not copy the helper out of the package (\(error)); WSL commands cannot ask")
            return beside.path
        }
    }()

    private func window(for host: String) -> NativeShell? {
        NativeApp.shells.first { shell in
            shell.serverName.map { $0 != leaving && NativeControl.serverParts($0).name == host } ?? false
        }
    }

    /// logins are the login holds of `host`'s server windows: the book they share refuses for all of them, so a Cancel
    /// holds every one, each with its own Retry.
    private func logins(_ host: String) -> [LoginPause] {
        NativeApp.shells.flatMap { shell in
            shell.servers.filter { NativeControl.serverParts($0.name).name == host }.map(\.remote.logins)
        }
    }

    private func start() -> String? {
        if let pipe { return pipe }
        guard !failed, let helper = Self.helper else { return nil }
        var name = [UInt16](repeating: 0, count: 128)
        let asked: nt_askpass_fn = { _, connection, request, length, asker in
            guard let connection, let request else { return }
            let data = Data(bytes: request, count: Int(length))
            let handle = UInt(bitPattern: connection)
            DispatchQueue.main.async { MainActor.assumeIsolated { AskpassService.shared.received(UnsafeMutableRawPointer(bitPattern: handle)!, data, asker: asker) } }
        }
        let gone: nt_askpass_gone_fn = { _, connection in
            guard let connection else { return }
            let handle = UInt(bitPattern: connection)
            DispatchQueue.main.async { MainActor.assumeIsolated { AskpassService.shared.helperGone(UnsafeMutableRawPointer(bitPattern: handle)!) } }
        }
        let refused: nt_askpass_refused_fn = { _, image, helper, why in
            func text(_ wide: UnsafePointer<UInt16>?) -> String { wide.map { String(decodingCString: $0, as: UTF16.self) } ?? "" }
            let line = "askpass: a client was refused, \(text(why)): it runs '\(text(image))', the helper is '\(text(helper))'"
            DispatchQueue.main.async { log(.warn, line) }
        }
        let wide = Array(helper.utf16) + [0]
        let started = nt_askpass_start(wide, asked, gone, refused, nil, &name, UInt32(name.count))
        guard started != 0 else {
            failed = true
            log(.warn, "askpass: the pipe did not start; ssh questions are not asked in this run")
            return nil
        }
        pipe = String(decodingCString: name, as: UTF16.self)
        log("askpass: serving \(pipe!)")
        return pipe
    }

    // MARK: questions

    private func received(_ connection: UnsafeMutableRawPointer, _ data: Data, asker: UInt64) {
        let line = data.prefix { $0 != UInt8(ascii: "\n") }
        guard let request = try? JSONDecoder().decode(HelperRequest.self, from: line),
              let host = AskpassAccess.shared.host(token: request.token) else {
            log(.warn, "askpass: a question with no window's token, refused")
            return nt_askpass_refuse(connection)
        }
        let question = Question(connection: connection, host: host, prompt: request.prompt, asker: asker)
        if let open = shown[Self.key(host, request.prompt)] {
            open.wait(question)
            return
        }
        decide(question)
    }

    private func decide(_ question: Question) {
        let book = books[question.host] ?? AskpassBook()
        books[question.host] = book
        switch book.decide(prompt: question.prompt, asker: question.asker) {
        case .answer(let secret):
            log("askpass: \(question.host): \(Self.what(question.prompt)) answered from this window's kept answer")
            question.answered = true
            secret.answer(question.connection)
        case .refuse(let reason):
            log("askpass: \(question.host): \(Self.what(question.prompt)) refused: \(reason)")
            refuse(question)
        case .ask(let again):
            guard let shell = window(for: question.host) else { return refuse(question) }
            ask(question, again: again, in: shell)
        }
    }

    private func ask(_ question: Question, again: Bool, in shell: NativeShell) {
        let key = Self.key(question.host, question.prompt)
        let open = Shown(question)
        shown[key] = open
        placed[key] = shell.serverName
        let label = NativeControl.serverParts(question.host).name
        log("askpass: \(question.host): asking \(Self.what(question.prompt))" + (again ? " again, the last answer did not work" : ""))
        if Askpass.kind(of: question.prompt) == .hostKey {
            open.dismiss = shell.presentDismissible(Self.hostKeyDialog(label, prompt: question.prompt)) { [weak self, weak open] answer in
                guard let open else { return }
                self?.hostKeyAnswered(key, open, trusted: answer.buttonID == "trust")
            }
            return
        }
        let dialog = shell.presentSecret(Self.secretDialog(label, prompt: question.prompt, again: again)) { [weak self, weak open] answer, secret in
            guard let open else { return }
            self?.secretAnswered(key, open, secret: answer.buttonID == "connect" ? secret : nil)
        }
        open.dismiss = dialog.dismiss
        open.footnote = dialog.footnote
    }

    /// secretAnswered is `open`'s dialog answered; a dialog whose question went on without it (its window closed) is not.
    private func secretAnswered(_ key: String, _ open: Shown, secret: SealedSecret?) {
        guard shown[key] === open else { return }
        shown[key] = nil
        let first = open.first
        books[first.host]?.answered(prompt: first.prompt, asker: first.asker, secret: secret)
        guard let secret else {
            log("askpass: \(first.host): \(Self.what(first.prompt)) cancelled; the window's logins wait for Retry")
            refuse(first)
            logins(first.host).forEach { $0.hold(cancelled: Askpass.cancelled) }
            open.waiting.forEach(refuse)
            return
        }
        if !first.answered {
            first.answered = true
            secret.answer(first.connection)
        }
        // the identical questions that waited: a kept answer serves them, another kind is asked again
        open.waiting.forEach(decide)
    }

    private func hostKeyAnswered(_ key: String, _ open: Shown, trusted: Bool) {
        guard shown[key] === open else { return }
        shown[key] = nil
        let first = open.first
        if !first.answered {
            first.answered = true
            let word = Array((trusted ? "yes" : "no").utf8)
            word.withUnsafeBufferPointer { nt_askpass_answer_text(first.connection, $0.baseAddress, UInt32($0.count)) }
        }
        log("askpass: \(first.host): host key " + (trusted ? "trusted by the user" : "not trusted; the window's logins wait for Retry"))
        if trusted {
            // ssh wrote it to known_hosts: the waiting sshes may not ask again, and those that do are asked
            open.waiting.forEach(decide)
        } else {
            books[first.host]?.answered(prompt: first.prompt, asker: first.asker, secret: nil)
            logins(first.host).forEach { $0.hold(cancelled: Askpass.untrusted) }
            open.waiting.forEach(refuse)
        }
    }

    /// helperGone is a helper that ended before its answer (ssh timed out or was stopped): its question goes, and the
    /// next waiting one takes its place on screen.
    private func helperGone(_ connection: UnsafeMutableRawPointer) {
        for (key, open) in shown {
            if let gone = open.leave(where: { $0.connection == connection }) {
                refuse(gone)
                return
            }
            guard open.first.connection == connection else { continue }
            shown[key] = nil
            open.dismiss?()
            refuse(open.first)
            if let next = open.waiting.first {
                let rest = Array(open.waiting.dropFirst())
                decide(next)
                if let now = shown[key] { rest.forEach(now.wait) } else { rest.forEach(decide) }
            }
            return
        }
    }

    /// refuse replies to a question once; the shim frees the connection after any reply.
    private func refuse(_ question: Question) {
        guard !question.answered else { return }
        nt_askpass_refuse(question.connection)
        question.answered = true
    }

    /// what names a prompt in the log, never its text: a server's own prompt can carry anything.
    private static func what(_ prompt: String) -> String {
        switch Askpass.kind(of: prompt) {
        case .passphrase: "a key passphrase"
        case .password: "a password"
        case .hostKey: "a host key"
        case .other: "a server's question"
        }
    }

    private struct HelperRequest: Decodable {
        let token: String
        let prompt: String
    }

    // MARK: the dialogs

    static func secretDialog(_ host: String, prompt: String, again: Bool) -> AppDialog {
        let kind = Askpass.kind(of: prompt)
        let (title, note, wrong): (String, String, String) = switch kind {
        case .passphrase:
            ("\(host) asks for a key passphrase",
             "Kept in memory, encrypted, for this window only, until it closes; never saved. Loading the key into ssh-agent (ssh-add) avoids this question.",
             "That passphrase did not work. Type it again.")
        case .password:
            ("\(host) asks for a password",
             "Kept in memory, encrypted, for this window only, until it closes; never saved. A key in ssh-agent avoids this question.",
             "That password did not work. Type it again.")
        case .hostKey, .other:
            ("\(host) asks", "This answer is not kept.", "That answer did not work. Type it again.")
        }
        var message = Askpass.shown(prompt)
        if again { message += "\n\n" + wrong }
        message += "\n\n" + note
        var dialog = AppDialog(caption: host, title: title, message: message,
                               buttons: [ControlAskButton(id: "connect", label: "Connect"), ControlAskButton(id: "cancel", label: "Cancel")],
                               defaultID: "connect", cancelID: "cancel", field: AskInputForm(mode: .line))
        dialog.fieldName = Askpass.shown(prompt)
        return dialog
    }

    static func hostKeyDialog(_ host: String, prompt: String) -> AppDialog {
        let lines = Askpass.shown(prompt).split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.contains("Are you sure you want to continue connecting") }
        let message = lines.joined(separator: "\n")
            + "\n\nCompare the fingerprint with the host's own (ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub there). "
            + "Trust adds it to your known_hosts; it is never trusted on its own."
        return AppDialog(caption: host, title: "ssh has not seen \(host) before", message: message,
                         buttons: [ControlAskButton(id: "trust", label: "Trust and Connect"), ControlAskButton(id: "no", label: "Don't Connect")],
                         defaultID: "no", cancelID: "no")
    }
}

/// AskpassAccess is what a remote command needs to ask, read from any thread as commands start: the pipe, the helper and
/// each open server window's token.
final class AskpassAccess: @unchecked Sendable {
    static let shared = AskpassAccess()
    private let lock = NSLock()
    private var pipe: String?
    private var helper: String?
    private var tokens: [String: String] = [:]

    func open(_ host: String, pipe: String, helper: String) {
        lock.withLock {
            self.pipe = pipe
            self.helper = helper
            if tokens[host] == nil { tokens[host] = Self.newToken() }
        }
    }

    func close(_ host: String) { lock.withLock { tokens[host] = nil } }

    func host(token: String) -> String? { lock.withLock { tokens.first { $0.value == token }?.key } }

    /// environment is `inherited` with what lets a command for `host` ask, nil while `host` has no server window or the
    /// pipe does not run: that command keeps BatchMode=yes and asks nothing.
    func environment(host: String, inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String]? {
        lock.withLock {
            guard let pipe, let helper, let token = tokens[host] else { return nil }
            return Askpass.environment(helper: helper, pipe: pipe, token: token, inherited: inherited)
        }
    }

    /// prepared is the command line and environment for `argv` run for `host`: agtermCore's own ssh may ask once it can.
    func prepared(_ argv: [String], host: String, inherited: [String: String]? = nil) -> (argv: [String], environment: [String: String]?) {
        guard let environment = environment(host: host, inherited: inherited ?? ProcessInfo.processInfo.environment) else {
            return (argv, inherited)
        }
        return (Askpass.allowingPrompts(argv), environment)
    }

    private static func newToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<2).map { _ in String(format: "%016llx", generator.next() as UInt64) }.joined()
    }
}
