import AgtermWinKit
import Testing
import agtermCore

struct SshLinkTests {
    @Test func aLinkGivesItsUserHostAndPort() {
        #expect(SshLink.parse("ssh://dev@build.example.com:2222") == SshLink(user: "dev", host: "build.example.com", port: 2222))
        #expect(SshLink.parse("SSH://host/") == SshLink(user: nil, host: "host", port: nil))
        #expect(SshLink.parse("ssh://10.0.0.5") == SshLink(user: nil, host: "10.0.0.5", port: nil))
        #expect(SshLink.parse("ssh://me@[fe80::1%25eth0]:22")?.host == "fe80::1%eth0")
        #expect(SshLink.parse("ssh://[::1]") == SshLink(user: nil, host: "::1", port: nil))
    }

    @Test func connectionParametersAreDroppedAndTheUserDecoded() {
        #expect(SshLink.parse("ssh://dev;fingerprint=ssh-dss-c1-b1-30@host") == SshLink(user: "dev", host: "host", port: nil))
        #expect(SshLink.parse("ssh://jane%40corp.example@host")?.user == "jane@corp.example")
    }

    @Test func anythingSshWouldReadAsAnOptionOrAShellWouldSplitIsRefused() {
        for raw in ["ssh://-oProxyCommand=calc@host", "ssh://user@-oProxyCommand=calc", "ssh://us%20er@host", "ssh://user@ho st",
                    "ssh://user@host:0", "ssh://user@host:70000", "ssh://user@host:22:33", "ssh://user@host/path", "ssh://host?x=1",
                    "ssh://", "ssh://user@", "http://host", "ssh://a\"b@host", "ssh://user@host;calc", "ssh://%2Doption@host",
                    "ssh://[::1", "ssh://[::1]x", "ssh://user@.host", "ssh://user@host:",
                    // cmd.exe expands %NAME%: a zone takes one `%` and plain characters only
                    "ssh://[::1%25PATH%25]", "ssh://[fe80::1%25]", "ssh://[fe80::1%25eth0&calc]", "ssh://[::1%PATH%]", "ssh://[::g1]"] {
            #expect(SshLink.parse(raw) == nil, "\(raw)")
        }
        #expect(SshLink.parse("ssh://" + String(repeating: "a", count: 2000)) == nil)
    }

    @Test func argumentsEndOptionsBeforeTheHost() {
        let link = SshLink(user: "dev", host: "box", port: 2200)
        #expect(link.arguments() == ["-p", "2200", "-l", "dev", "--", "box"])
        #expect(link.arguments(addKeys: true) == ["-o", "AddKeysToAgent=yes", "-p", "2200", "-l", "dev", "--", "box"])
        #expect(SshLink(user: nil, host: "box", port: nil).arguments() == ["--", "box"])
    }

    @Test func eachRunnerStartsSshItsWay() {
        let link = SshLink(user: "dev", host: "box", port: nil)
        #expect(SshRunner.remote("nowhere").commandLine(for: link) == nil)
        // a name remotes.conf does not define is an ssh destination: ssh runs there, interactive
        let jump = SshRunner.remote("jump").commandLine(for: link, remotes: RemoteCommands(takesDestinations: true)) ?? ""
        #expect(jump.hasPrefix("ssh -t jump "), "\(jump)")
        #expect(jump.contains("'ssh' '-l' 'dev' '--' 'box'"), "\(jump)")
        #expect(SshRunner.windows.commandLine(for: link, ssh: #"C:\Windows\System32\OpenSSH\ssh.exe"#)
            == #""C:\Windows\System32\OpenSSH\ssh.exe" -l dev -- box"#)
        #expect(SshRunner.wsl("Ubuntu-24.04").commandLine(for: link) == "wsl.exe -d Ubuntu-24.04 -e ssh -l dev -- box")
        #expect(SshRunner.docker("dev_box").commandLine(for: link) == "docker exec -it dev_box ssh -l dev -- box")
    }

    @Test func aPaneHoldsAFailedLogin() {
        let link = SshLink(user: nil, host: "box", port: 2222)
        #expect(SshRunner.windows.paneCommand(for: link, ssh: #"C:\ssh.exe"#) == #"cmd.exe /d /c ""C:\ssh.exe" -p 2222 -- box || pause""#)
        #expect(SshRunner.wsl("Ubuntu").paneCommand(for: link) == #"cmd.exe /d /c "wsl.exe -d Ubuntu -e ssh -p 2222 -- box || pause""#)
    }

    @Test func theRunnerRoundTripsThroughItsSetting() {
        for runner in [SshRunner.windows, .wsl("Ubuntu"), .docker("web-1"), .remote("build-box")] {
            #expect(SshRunner(stored: runner.stored) == runner)
        }
        #expect(SshRunner(stored: "windows") == .windows)
        #expect(SshRunner(stored: "wsl:-x") == nil)
        #expect(SshRunner(stored: "docker:a b") == nil)
        #expect(SshRunner(stored: "podman:x") == nil)
        #expect(SshRunner(stored: "remote:a b") == nil)
    }

    @Test func titleNamesTheSession() {
        #expect(SshLink(user: "dev", host: "box", port: 2222).title == "dev@box:2222")
        #expect(SshLink(user: nil, host: "::1", port: nil).title == "[::1]")
    }

    @Test func theLaunchedLinkIsAgtermsOwnFlag() {
        #expect(SshLink.launched(["agterm.exe", "--url", "ssh://box"]) == "ssh://box")
        #expect(SshLink.launched(["agterm.exe", "--url"]) == nil)
        #expect(SshLink.launched(["agterm.exe", "--", "tool.exe", "--url", "ssh://box"]) == nil)
        #expect(SshLink.handlerCommand(executable: #"C:\agterm\agterm.exe"#) == #""C:\agterm\agterm.exe" --url "%1""#)
    }

    @Test func cmdMetacharactersOfARemoteSurviveTheHeldPane() {
        #expect(SshRunner.cmdEscaped(#"ssh -o "ProxyCommand=a & b" host&x"#) == #"ssh -o "ProxyCommand=a & b" host^&x"#)
        #expect(SshRunner.cmdEscaped("ssh a|b (c)") == "ssh a^|b ^(c^)")
        #expect(SshRunner.cmdEscaped("ssh %HOME%") == nil)
        // a scoped IPv6 link's one `%` reaches ssh
        let scoped = SshLink.parse("ssh://[fe80::1%25eth0]")!
        #expect(SshRunner.windows.paneCommand(for: scoped, ssh: "ssh.exe")?.contains("-- fe80::1%eth0") == true)
    }

    @Test func aKeyCommandQuotesItsPath() {
        let command = SshTools.createKeyCommand(keyPath: #"C:\Users\o'neil\.ssh\id_ed25519"#)
        #expect(command.contains(#"'C:\Users\o''neil\.ssh\id_ed25519'"#))
        // the .ssh folder is made before ssh-keygen runs
        let made = command.range(of: "New-Item -ItemType Directory"), keygen = command.range(of: "ssh-keygen")
        #expect(made != nil && keygen != nil && made!.lowerBound < keygen!.lowerBound, "\(command)")
    }
}
