import Foundation
import AgtermWinKit
import Testing

/// Only ssh gets the overlapped stderr pipe that lets Windows OpenSSH exit after a failed login (#588).
struct SshErrorPipeTests {
    @Test func sshByNameOrPathGetsIt() {
        #expect(SshErrorPipe.applies(to: "ssh -T -o BatchMode=no host agterm-server"))
        #expect(SshErrorPipe.applies(to: #""C:\Windows\System32\OpenSSH\ssh.exe" -tt host"#))
        #expect(SshErrorPipe.applies(to: "SSH.EXE host"))
    }

    @Test func otherProgramsKeepTheirPipe() {
        #expect(!SshErrorPipe.applies(to: "wsl.exe -d Ubuntu -- agterm-server"))
        #expect(!SshErrorPipe.applies(to: "docker exec -i box ssh host"))
        #expect(!SshErrorPipe.applies(to: #""C:\tools\ssh-agent.exe""#))
        #expect(!SshErrorPipe.applies(to: ""))
    }
}

/// The backstop ends a login only when it never completed and ssh wrote a fatal line (#588).
struct SshLoginEndTests {
    private func lines(_ text: String) -> [String] {
        var split = SshLoginEnd.Lines()
        return split.take(text + "\n")
    }

    @Test func aFailedLoginIsToldInSshsOwnWords() {
        let stderr = "agterm-askpass: read \\\\.\\pipe\\agterm-askpass-1-ab: No process is on the other end of the pipe.\r\nHost key verification failed.\r\n"
        #expect(SshLoginEnd.reason(stderr) == "Host key verification failed.")
        #expect(SshLoginEnd.reason("u@h: Permission denied (publickey,password).") == "u@h: Permission denied (publickey,password).")
        // a WSL distribution or a wrapper that does not answer is not an ssh login, so its own text is kept
        #expect(SshLoginEnd.reason("wsl.exe exited 1") == nil)
        #expect(SshLoginEnd.reason("Connection refused") == nil)
    }

    @Test func aRetryStartedAfterTheFatalLineIsNotEnded() {
        let before: [WindowsRestore.Process] = [.init(pid: 10, parent: 1, executable: "cmd.exe"), .init(pid: 11, parent: 10, executable: "ssh.exe")]
        let sshes = SshLoginEnd.sshes(in: SshLoginEnd.tree(of: 10, in: before))
        // the first ssh exited and the wrapper started another
        #expect(sshes == [11])
        // the first ssh exited (its held handle says so, so it is not passed) and the wrapper started another
        let after: [WindowsRestore.Process] = [.init(pid: 10, parent: 1, executable: "cmd.exe"), .init(pid: 15, parent: 10, executable: "ssh.exe")]
        #expect(SshLoginEnd.hung([], in: after).isEmpty)
    }

    @Test func onlyOurOwnFrameCompletesTheLogin() {
        #expect(SshLoginEnd.isProtocol(Data(#"{"type":"hello","epoch":1}"#.utf8)))
        #expect(SshLoginEnd.isProtocol(Data(#"  {"type":"snapshot"}"#.utf8)))
        #expect(!SshLoginEnd.isProtocol(Data("Welcome to Ubuntu 24.04".utf8)))
        #expect(!SshLoginEnd.isProtocol(Data()))
    }

    @Test func linesComeWholeAcrossChunks() {
        var split = SshLoginEnd.Lines()
        #expect(split.take("Host key verif") == [])
        #expect(split.take("ication failed.\r\nnext") == ["Host key verification failed."])
        #expect(split.take("\n") == ["next"])
    }

    @Test func aFatalLineBeforeAnyOutputEndsTheLogin() {
        #expect(SshLoginEnd.ends(lines: lines("No ED25519 host key is known for [h]:22\r\nHost key verification failed.\r\n"), sawOutput: false))
        #expect(SshLoginEnd.ends(lines: lines("agterm@h: Permission denied (publickey,password).\n"), sawOutput: false))
    }

    @Test func theTreeIsTheChildAndEverythingUnderIt() {
        let snapshot: [WindowsRestore.Process] = [
            .init(pid: 4, parent: 0, executable: "System"),
            .init(pid: 10, parent: 1, executable: "cmd.exe"),
            .init(pid: 11, parent: 10, executable: "ssh.exe"),
            .init(pid: 12, parent: 11, executable: "conhost.exe"),
            .init(pid: 20, parent: 2, executable: "docker.exe"),
        ]
        #expect(SshLoginEnd.tree(of: 10, in: snapshot).map(\.pid) == [10, 11, 12])
        #expect(SshLoginEnd.sshes(in: SshLoginEnd.tree(of: 10, in: snapshot)) == [11])
        #expect(SshLoginEnd.sshes(in: SshLoginEnd.tree(of: 20, in: snapshot)).isEmpty)
        #expect(SshLoginEnd.hung([11], in: snapshot).map(\.pid) == [11, 12])
        #expect(SshLoginEnd.tree(of: 99, in: snapshot).isEmpty)
    }

    @Test func aFatalLineWithSeveralSshesEndsNone() {
        let side: [WindowsRestore.Process] = [.init(pid: 10, parent: 1, executable: "cmd.exe"), .init(pid: 11, parent: 10, executable: "ssh.exe"),
                                              .init(pid: 13, parent: 10, executable: "ssh.exe")]
        #expect(SshLoginEnd.failed(in: SshLoginEnd.tree(of: 10, in: side)).isEmpty)
        let one: [WindowsRestore.Process] = [.init(pid: 10, parent: 1, executable: "cmd.exe"), .init(pid: 11, parent: 10, executable: "ssh.exe")]
        #expect(SshLoginEnd.failed(in: SshLoginEnd.tree(of: 10, in: one)) == [11])
    }

    @Test func aReusedPidNeverLoopsNorReachesAboveTheRoot() {
        // pid 1, reused, names conhost as its parent, so the parent links run in a loop through the wrapper
        let snapshot: [WindowsRestore.Process] = [
            .init(pid: 10, parent: 1, executable: "cmd.exe"),
            .init(pid: 11, parent: 10, executable: "ssh.exe"),
            .init(pid: 12, parent: 11, executable: "conhost.exe"),
            .init(pid: 1, parent: 12, executable: "agterm.exe"),
        ]
        let hung = SshLoginEnd.hung([11], in: snapshot).map(\.pid)
        #expect(hung.contains(11))
        #expect(!hung.contains(10))
        #expect(!hung.contains(1))
    }

    @Test func outputFirstOrNoFatalLineNeverDoes() {
        #expect(!SshLoginEnd.ends(lines: lines("Connection closed by 10.0.0.1 port 22\n"), sawOutput: true))
        #expect(!SshLoginEnd.ends(lines: lines("Warning: Permanently added 'h' (ED25519) to the list of known hosts.\n"), sawOutput: false))
        #expect(!SshLoginEnd.ends(lines: lines(""), sawOutput: false))
        // a wrapper's own retry text is not ssh's wording
        #expect(!SshLoginEnd.ends(lines: lines("proxy: Connection refused, retrying\n"), sawOutput: false))
        #expect(SshLoginEnd.ends(lines: lines("ssh: connect to host h port 22: Connection refused\r\n"), sawOutput: false))
    }
}
