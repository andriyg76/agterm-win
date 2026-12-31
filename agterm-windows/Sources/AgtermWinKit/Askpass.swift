import Foundation

/// Askpass is agterm-win's answer to what a server window's ssh asks (#588): a key passphrase, a password, a host key.
/// ssh runs with `SSH_ASKPASS` naming agterm's helper and `SSH_ASKPASS_REQUIRE=force`, so it asks the helper instead of
/// a console that a hidden command does not have; the helper passes the question to agterm over a pipe of its own and
/// prints the answer. Upstream has no such path: a Mac's remotes run with `BatchMode=yes` and rely on the agent, so
/// this is a recorded Windows divergence.
public enum Askpass {
    /// pipeVariable names the pipe of the running agterm the helper asks.
    public static let pipeVariable = "AGTERM_ASKPASS"
    /// tokenVariable is the asking window's token: random, so no other program can ask for a window by guessing it.
    public static let tokenVariable = "AGTERM_ASKPASS_TOKEN"
    public static let helperName = "agterm-askpass.exe"
    /// shownLimit bounds the prompt a server can make the dialog show.
    public static let shownLimit = 300

    /// Kind is what a prompt asks for. Only OpenSSH's own passphrase prompt and password-auth prompt are kept for the
    /// window; a host key and anything a server asks (keyboard-interactive, a one-time code) are asked every time.
    public enum Kind: Equatable, Sendable {
        case passphrase(key: String)
        case password(account: String)
        case hostKey
        case other

        /// keepKey is the window's key for a kept answer, nil for a kind never kept.
        public var keepKey: String? {
            switch self {
            case .passphrase(let key): "passphrase:" + key
            case .password(let account): "password:" + account
            case .hostKey, .other: nil
            }
        }
    }

    /// kind reads OpenSSH's fixed wording. Keyboard-interactive prompts start with `(user@host) ` since OpenSSH 8.4, so
    /// a server's own "Password:" never reads as password auth.
    public static func kind(of prompt: String) -> Kind {
        let line = prompt.trimmingCharacters(in: .newlines)
        if line.contains("Are you sure you want to continue connecting (yes/no") { return .hostKey }
        guard !line.contains("\n"), !line.hasPrefix("(") else { return .other }
        if line.hasPrefix("Enter passphrase for key '"), line.hasSuffix("': ") || line.hasSuffix("':") {
            let start = line.index(line.startIndex, offsetBy: "Enter passphrase for key '".count)
            guard let end = line.range(of: "':", options: .backwards)?.lowerBound, start < end else { return .other }
            return .passphrase(key: String(line[start..<end]))
        }
        if line.hasSuffix("'s password: ") || line.hasSuffix("'s password:") {
            let account = String(line[..<line.range(of: "'s password:", options: .backwards)!.lowerBound])
            guard account.contains("@"), !account.contains(where: { $0.isWhitespace || "'()".contains($0) }) else { return .other }
            return .password(account: account)
        }
        return .other
    }

    /// shown is a prompt as the dialog shows it: plain text with no control or direction-changing characters, so a
    /// server's text cannot pass for agterm's own wording, cut to `shownLimit`.
    public static func shown(_ prompt: String) -> String {
        let scalars = prompt.unicodeScalars.filter { scalar in
            if scalar == "\n" { return true }
            if scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format { return false }
            return !(0x202A...0x202E).contains(scalar.value) && !(0x2066...0x2069).contains(scalar.value)
        }
        let text = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > shownLimit ? String(text.prefix(shownLimit)) + "…" : text
    }

    /// environment adds what lets a window's remote command ask: the helper, the pipe and the window's token, carried into
    /// WSL too (the helper's path translated), to `inherited`.
    public static func environment(helper: String, pipe: String, token: String, inherited: [String: String]) -> [String: String] {
        var environment = inherited
        environment["SSH_ASKPASS"] = helper
        environment["SSH_ASKPASS_REQUIRE"] = "force"
        environment[pipeVariable] = pipe
        environment[tokenVariable] = token
        let carried = ["SSH_ASKPASS/p", "SSH_ASKPASS_REQUIRE", pipeVariable, tokenVariable]
        let wslenv = (inherited.first { $0.key.uppercased() == "WSLENV" }?.value ?? "").split(separator: ":").map(String.init)
        let kept = wslenv.filter { entry in !carried.contains { $0.split(separator: "/")[0] == entry.split(separator: "/")[0] } }
        environment.keys.filter { $0.uppercased() == "WSLENV" }.forEach { environment[$0] = nil }
        environment["WSLENV"] = (kept + carried).joined(separator: ":")
        return environment
    }

    /// allowingPrompts lets ssh ask: `BatchMode=yes` turns askpass off as well, so a window that can ask runs agtermCore's
    /// own ssh (`ssh -T|-tt -o BatchMode=yes …`, RemoteSession.sshArguments) with `BatchMode=no`. A remotes.conf
    /// command is the user's and keeps its words, and a command with no window keeps `BatchMode=yes`, so nothing waits on
    /// a question there.
    public static func allowingPrompts(_ argv: [String]) -> [String] {
        guard argv.count > 3, argv[0] == "ssh", ["-T", "-tt"].contains(argv[1]), argv[2] == "-o", argv[3] == "BatchMode=yes" else { return argv }
        var argv = argv
        argv[3] = "BatchMode=no"
        return argv
    }

    /// untrusted and cancelled are why a window's logins wait for Retry (AskpassBook.held).
    public static let untrusted = "the host key was not trusted"
    public static let cancelled = "login cancelled"

    /// heldNotice is the strip of a window whose logins wait for Retry after `reason` (AskpassBook.held).
    public static func heldNotice(host: String, reason: String) -> String {
        reason == untrusted ? L10n.t("askpass.heldKey", ["host": host]) : L10n.t("askpass.heldLogin", ["host": host])
    }

    /// answered and refused are the first byte of agterm's reply; an answer's bytes follow the first and end with the pipe.
    public static let answered: UInt8 = 0x41
    public static let refused: UInt8 = 0x52
}

/// AskpassWindows counts the server windows of each host that let its commands ask (#588): two origin windows of one Mac
/// share the host's token, kept answers and questions, which go only when the last of them closes.
public struct AskpassWindows {
    private var open: [String: Set<String>] = [:]

    public init() {}

    /// opened records `window` as one of `host`'s; again is harmless (Retry).
    public mutating func opened(_ host: String, window: String) { open[host, default: []].insert(window) }

    /// closed drops `window` from `host`'s and answers whether it was the last, so the host's askpass goes with it.
    public mutating func closed(_ host: String, window: String) -> Bool {
        open[host]?.remove(window)
        guard open[host]?.isEmpty ?? true else { return false }
        open[host] = nil
        return true
    }
}

/// AskpassWaiting is a question on screen and the identical ones asked meanwhile, which wait for its answer (#588). Its
/// footnote counts them all, as the mock-up's does; a lone question has none.
@MainActor
public final class AskpassWaiting<Question: AnyObject> {
    public let first: Question
    public private(set) var waiting: [Question] = []
    public var dismiss: (() -> Void)?
    public var footnote: ((String?) -> Void)?

    public init(_ first: Question) { self.first = first }

    /// count is the connections that wait for this answer, the one on screen included.
    public var count: Int { 1 + waiting.count }

    /// wait adds an identical question that waits for this one's answer.
    public func wait(_ question: Question) {
        waiting.append(question)
        counted()
    }

    /// leave takes the first waiting question that matches away, as its helper ended, and nil when none does.
    public func leave(where matches: (Question) -> Bool) -> Question? {
        guard let index = waiting.firstIndex(where: matches) else { return nil }
        let gone = waiting.remove(at: index)
        counted()
        return gone
    }

    /// footnote is the dialog's line for `count` connections waiting.
    public static func footnote(count: Int) -> String? { count > 1 ? L10n.plural("askpass.waiting", count: count) : nil }

    private func counted() { footnote?(Self.footnote(count: count)) }
}

/// AskpassBook is one server window's questions and the answers it keeps. `Secret` is the kept answer, encrypted by the
/// app; the book only decides when one is used, asked for or dropped.
@MainActor
public final class AskpassBook<Secret: AnyObject> {
    /// Decision is what a request gets: a kept answer, a question to the user, or a refusal with its reason.
    public enum Decision {
        case answer(Secret)
        /// ask shows the question; `again` says the last answer did not work.
        case ask(again: Bool)
        case refuse(String)
    }

    private var kept: [String: Secret] = [:]
    /// served are the askers each prompt went to, so the same ssh asking the same prompt again means its answer failed.
    private var served: [String: Set<UInt64>] = [:]
    /// held is why the window asks nothing more: the user cancelled or refused a host key, until Retry.
    public private(set) var held: String?

    public init() {}

    public func decide(prompt: String, asker: UInt64) -> Decision {
        if let held { return .refuse(held) }
        let kind = Askpass.kind(of: prompt)
        let again = served[prompt, default: []].contains(asker)
        if let key = kind.keepKey, let secret = kept[key] {
            guard again else {
                served[prompt, default: []].insert(asker)
                return .answer(secret)
            }
            kept[key] = nil
        }
        return .ask(again: again)
    }

    /// answered records the user's answer for `asker`: kept when its kind is, nil for Cancel, which holds the window.
    public func answered(prompt: String, asker: UInt64, secret: Secret?) {
        guard let secret else {
            held = Askpass.kind(of: prompt) == .hostKey ? Askpass.untrusted : Askpass.cancelled
            return
        }
        served[prompt, default: []].insert(asker)
        if let key = Askpass.kind(of: prompt).keepKey { kept[key] = secret }
    }

    /// reset drops every kept answer and the hold: Retry, Stop and the window closing.
    public func reset() {
        kept = [:]
        served = [:]
        held = nil
    }

    /// keeps reports whether an answer is kept for `prompt`.
    public func keeps(_ prompt: String) -> Bool {
        Askpass.kind(of: prompt).keepKey.map { kept[$0] != nil } ?? false
    }
}
