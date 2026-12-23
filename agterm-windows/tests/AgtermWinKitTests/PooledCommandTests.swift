import Foundation
import Testing
@testable import AgtermWinKit

struct PooledCommandTests {
    @Test func splitsAShellCommand() throws {
        let argv = ["wsl.exe", "-d", "Ubuntu", "-e", "/bin/sh", "-c", "PATH=\"$PATH\" && agtermctl 'version' '--json'"]
        let split = try #require(PooledCommand.split(argv))
        #expect(split.shell == ["wsl.exe", "-d", "Ubuntu", "-e", "/bin/sh", "-s"])
        #expect(split.line == "PATH=\"$PATH\" && agtermctl 'version' '--json'")
    }

    @Test func leavesOtherShapesAlone() {
        // ssh's command is one quoted word: it runs as a process of its own
        #expect(PooledCommand.split(["ssh", "-T", "host", "'/bin/sh' '-c' 'agtermctl version'"]) == nil)
        #expect(PooledCommand.split(["/bin/sh", "-c", "x"]) == nil)
        #expect(PooledCommand.split(["wsl.exe", "-e", "/bin/sh", "-c", "a\nb"]) == nil)
        #expect(PooledCommand.split(["wsl.exe", "-e", "/bin/sh", "-c", ""]) == nil)
    }

    @Test func readsStdoutStatusAndStderr() throws {
        let token = "agterm-pool-1"
        let reply = Data("out\nmore\n\n\(token) 3\n err1\n err two\n\n\(token).\n".utf8)
        let done = try #require(PooledCommand.parse(reply, token: token))
        #expect(done.status == 3)
        #expect(done.stdout == "out\nmore\n")
        #expect(done.stderr == "err1\nerr two")
    }

    @Test func keepsStdoutWithNoNewlineAndEmptyStderr() throws {
        let token = "agterm-pool-2"
        let done = try #require(PooledCommand.parse(Data("{\"ok\":true}\n\(token) 0\n\(token).\n".utf8), token: token))
        #expect(done.status == 0)
        #expect(done.stdout == "{\"ok\":true}")
        #expect(done.stderr == "")
        let empty = try #require(PooledCommand.parse(Data("\n\(token) 0\n\(token).\n".utf8), token: token))
        #expect(empty.stdout == "")
    }

    @Test func keepsStderrThatDidNotEndItsLine() throws {
        let token = "agterm-pool-5"
        let done = try #require(PooledCommand.parse(Data("\n\(token) 1\n half\n\(token).\n".utf8), token: token))
        #expect(done.stderr == "half")
        let blank = try #require(PooledCommand.parse(Data("\n\(token) 1\n a\n \n b\n\n\(token).\n".utf8), token: token))
        #expect(blank.stderr == "a\n\nb")
    }

    @Test func refusesAnIncompleteReply() {
        let token = "agterm-pool-3"
        #expect(PooledCommand.parse(Data("out\n\(token) 0\n".utf8), token: token) == nil)
        #expect(PooledCommand.parse(Data("out\n".utf8), token: token) == nil)
        #expect(PooledCommand.parse(Data("\n\(token) x\n\(token).\n".utf8), token: token) == nil)
    }

    @Test func requestRunsTheLineInASubshellWithNoStdin() {
        let line = PooledCommand.request("agtermctl version", token: "agterm-pool-4")
        #expect(line.hasPrefix("( agtermctl version ) </dev/null 2>\"$E\";"))
        #expect(line.hasSuffix("printf '\\nagterm-pool-4.\\n'"))
        #expect(PooledCommand.ping(token: "agterm-pool-4") == "echo agterm-pool-4")
    }
}
