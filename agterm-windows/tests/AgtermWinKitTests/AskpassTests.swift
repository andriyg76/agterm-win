import AgtermWinKit
import Foundation
import Testing

/// What ssh asks a server window, and what the window keeps (#588). The prompts are those Windows OpenSSH 9.5 and WSL's
/// OpenSSH 10.6 gave the probe helper on win11 and winx64.
@MainActor
struct AskpassTests {
    private final class Secret {
        let value: String
        init(_ value: String) { self.value = value }
    }

    @Test func openSSHsOwnPromptsAreKeptAndEverythingElseIsAskedEveryTime() {
        #expect(Askpass.kind(of: #"Enter passphrase for key 'C:\Users\me\.ssh\id_ed25519': "#) == .passphrase(key: #"C:\Users\me\.ssh\id_ed25519"#))
        #expect(Askpass.kind(of: "Enter passphrase for key '/root/client_ed25519': ") == .passphrase(key: "/root/client_ed25519"))
        #expect(Askpass.kind(of: "probe@127.0.0.1's password: ") == .password(account: "probe@127.0.0.1"))
        let hostKey = """
            The authenticity of host '[127.0.0.1]:2298 ([127.0.0.1]:2298)' can't be established.
            ED25519 key fingerprint is: SHA256:0r23ND8W+39qbfnq0DJKxfUEQN1I4VMxCzyrYZ/jQmw
            This key is not known by any other names.
            Are you sure you want to continue connecting (yes/no/[fingerprint])?
            """
        #expect(Askpass.kind(of: hostKey) == .hostKey)
        // keyboard-interactive, a server's own text: never kept, whatever it says
        #expect(Askpass.kind(of: "(me@dev) Password: ") == .other)
        #expect(Askpass.kind(of: "(me@dev) Verification code: ") == .other)
        #expect(Askpass.kind(of: "Password: ") == .other)
        #expect(Askpass.kind(of: "me@dev's password: \nEnter passphrase for key 'x': ") == .other)
        #expect(Askpass.kind(of: "evil host's password: ") == .other)
        #expect(Askpass.Kind.hostKey.keepKey == nil && Askpass.Kind.other.keepKey == nil)
    }

    @Test func aServersTextIsShownPlainAndShort() {
        #expect(Askpass.shown("(me@dev) \u{202E}drowssap\u{202C} code:\u{0007} ") == "(me@dev) drowssap code:")
        #expect(Askpass.shown("a\u{2066}b\u{2069}c\u{200F}d") == "abcd")
        #expect(Askpass.shown("line 1\nline 2") == "line 1\nline 2")
        let long = Askpass.shown(String(repeating: "x", count: 1000))
        #expect(long.count == Askpass.shownLimit + 1 && long.hasSuffix("…"))
    }

    @Test func theEnvironmentCarriesTheHelperIntoWSLAndKeepsTheUsersOwnEntries() {
        let environment = Askpass.environment(helper: #"C:\agterm\agterm-askpass.exe"#, pipe: #"\\.\pipe\agterm-askpass-1-ab"#, token: "t1",
                                              inherited: ["Path": "C:\\Windows", "WslEnv": "USERPROFILE/p:SSH_ASKPASS/u"])
        #expect(environment["SSH_ASKPASS"] == #"C:\agterm\agterm-askpass.exe"#)
        #expect(environment["SSH_ASKPASS_REQUIRE"] == "force")
        #expect(environment[Askpass.pipeVariable] == #"\\.\pipe\agterm-askpass-1-ab"#)
        #expect(environment[Askpass.tokenVariable] == "t1")
        #expect(environment["WslEnv"] == nil)
        #expect(environment["WSLENV"] == "USERPROFILE/p:SSH_ASKPASS/p:SSH_ASKPASS_REQUIRE:AGTERM_ASKPASS:AGTERM_ASKPASS_TOKEN")
        #expect(environment["Path"] == "C:\\Windows")
        #expect(Askpass.environment(helper: "h", pipe: "p", token: "t", inherited: [:])["WSLENV"]
            == "SSH_ASKPASS/p:SSH_ASKPASS_REQUIRE:AGTERM_ASKPASS:AGTERM_ASKPASS_TOKEN")
    }

    @Test func onlyAWindowThatCanAskTurnsBatchModeOff() {
        let argv = ["ssh", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "host", "agtermctl version"]
        #expect(Askpass.allowingPrompts(argv) == ["ssh", "-T", "-o", "BatchMode=no", "-o", "ConnectTimeout=5", "host", "agtermctl version"])
        #expect(Askpass.allowingPrompts(["ssh", "-tt", "-o", "BatchMode=yes", "host"]) == ["ssh", "-tt", "-o", "BatchMode=no", "host"])
        // a user's own command keeps its words, BatchMode included
        let own = ["wsl", "-e", "ssh", "-o", "BatchMode=yes", "host", "echo", "BatchMode=yes"]
        #expect(Askpass.allowingPrompts(own) == own)
        #expect(Askpass.allowingPrompts(["ssh", "-o", "BatchMode=yes", "host"]) == ["ssh", "-o", "BatchMode=yes", "host"])
    }

    @Test func aKeptAnswerServesEverySshOnceAndTheSameSshAskingAgainDropsIt() {
        let book = AskpassBook<Secret>()
        let prompt = "Enter passphrase for key '/root/k': "
        guard case .ask(again: false) = book.decide(prompt: prompt, asker: 10) else { Issue.record("first asks"); return }
        book.answered(prompt: prompt, asker: 10, secret: Secret("s"))
        #expect(book.keeps(prompt))
        // the stream and the panes that log in after it
        guard case .answer(let kept) = book.decide(prompt: prompt, asker: 11), kept.value == "s" else { Issue.record("kept"); return }
        guard case .answer = book.decide(prompt: prompt, asker: 12) else { Issue.record("kept again"); return }
        // ssh 11 asks the same prompt again: the answer was wrong
        guard case .ask(again: true) = book.decide(prompt: prompt, asker: 11) else { Issue.record("wrong answer asks again"); return }
        #expect(!book.keeps(prompt))
    }

    @Test func aServersPromptAndAHostKeyAreNeverKept() {
        let book = AskpassBook<Secret>()
        for prompt in ["(me@dev) Verification code: ", "The authenticity of host 'h' can't be established.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? "] {
            book.answered(prompt: prompt, asker: 1, secret: Secret("yes"))
            #expect(!book.keeps(prompt))
            guard case .ask = book.decide(prompt: prompt, asker: 2) else { Issue.record("asked every time: \(prompt)"); return }
        }
    }

    @Test func cancelHoldsTheWindowUntilRetry() {
        let book = AskpassBook<Secret>()
        let prompt = "me@dev's password: "
        book.answered(prompt: prompt, asker: 1, secret: nil)
        guard case .refuse(let reason) = book.decide(prompt: prompt, asker: 2) else { Issue.record("held"); return }
        #expect(reason == "login cancelled")
        guard case .refuse = book.decide(prompt: "Enter passphrase for key 'k': ", asker: 3) else { Issue.record("held for every prompt"); return }
        book.reset()
        guard case .ask(again: false) = book.decide(prompt: prompt, asker: 2) else { Issue.record("Retry asks again"); return }
        book.answered(prompt: "The authenticity of host 'h' can't be established.\nAre you sure you want to continue connecting (yes/no)? ",
                      asker: 4, secret: nil)
        #expect(book.held == "the host key was not trusted")
    }

    /// The panes, the catalog stream and the reconnect of one window asking the same at once: one question shows, its
    /// footnote counts every connection waiting for it as they arrive and leave, and a lone one shows none.
    @Test func oneQuestionCountsEveryConnectionThatWaitsForIt() {
        let asked = Secret("stream")
        let shown = AskpassWaiting<Secret>(asked)
        var lines: [String?] = []
        shown.footnote = { lines.append($0) }
        #expect(shown.count == 1)
        #expect(AskpassWaiting<Secret>.footnote(count: 1) == nil)
        let panes = (1...3).map { Secret("pane \($0)") }
        panes.forEach(shown.wait)
        #expect(shown.count == 4)
        #expect(lines == ["2 connections wait for it", "3 connections wait for it", "4 connections wait for it"])
        // a pane's ssh that timed out leaves; another that never waited is not found
        #expect(shown.leave { $0 === panes[1] } === panes[1])
        #expect(shown.leave { $0 === asked } == nil)
        #expect(lines.last == "3 connections wait for it")
        #expect(shown.waiting.map(\.value) == ["pane 1", "pane 3"])
        _ = shown.leave { $0 === panes[0] }
        _ = shown.leave { $0 === panes[2] }
        #expect(lines.last == .some(nil))
        #expect(shown.first === asked)
    }

    /// Two origin windows of one Mac share the host's askpass: closing one leaves it to the other, the last takes it.
    @Test func aHostsAskpassStaysWhileAnotherOfItsWindowsIsOpen() {
        var windows = AskpassWindows()
        windows.opened("mac", window: "mac#A")
        windows.opened("mac", window: "mac#B")
        windows.opened("mac", window: "mac#B")
        windows.opened("linux", window: "linux")
        let closed = [windows.closed("mac", window: "mac#A"), windows.closed("mac", window: "mac#A"),
                      windows.closed("mac", window: "mac#B"), windows.closed("linux", window: "linux"),
                      windows.closed("never", window: "never")]
        #expect(closed == [false, false, true, true, true])
    }
}
