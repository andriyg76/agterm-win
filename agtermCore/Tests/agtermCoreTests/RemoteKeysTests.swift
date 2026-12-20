import Foundation
import Testing
@testable import agtermCore

@Suite struct RemoteKeysTests {
    static let ed25519 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMHCtnLre6AZ/zDNVPpJEoGvjh0pksTSeh0RvKT546El"
    static let shim = #"C:\Users\me\AppData\Local\Programs\agterm\agterm-sh.exe"#
    static let day = Date(timeIntervalSince1970: 1_796_131_200)

    let file: URL

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("remote-keys-\(UUID().uuidString)")
        file = root.appendingPathComponent(".ssh/authorized_keys")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    private func contents() throws -> String { String(decoding: try Data(contentsOf: file), as: UTF8.self) }

    @Test func addKeepsOtherLinesAndReadsBackOnlyItsOwn() throws {
        let foreign = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAAgQC1 someone\r\n# agterm-remote:not-ours\n"
        let lookalike = "\(RemoteKeys.optionsPrefix)\\\"\(Self.shim)\\\"\" ssh-ed25519 "
            + "AAAAC3NzaC1lZDI1NTE5AAAAIPx8rkdyGPJ9vU0P1nN3oLnc7xUvbOl1zTx7Nh1i5cL3 agterm-remote:x:2026-01-01:hand"
        try Data((foreign + lookalike).utf8).write(to: file)
        let keys = RemoteKeys(file: file)
        guard case .added(let key) = try keys.add(try SSHPublicKey.parse(Self.ed25519 + " me@pc"), name: "laptop pc",
                                                  shim: Self.shim, shell: .cmd, now: Self.day) else {
            Issue.record("expected an added key")
            return
        }
        let line = #"restrict,pty,port-forwarding,permitopen="localhost:*",permitopen="127.0.0.1:*",permitopen="[::1]:*","#
            + #"permitlisten="localhost:*",permitlisten="127.0.0.1:*",permitlisten="[::1]:*","#
            + #"command="\"C:\Users\me\AppData\Local\Programs\agterm\agterm-sh.exe\"" "#
            + "\(Self.ed25519) agterm-remote:\(key.id.uuidString.lowercased()):\(AuthorizedPhones.day(Self.day)):laptoppc"
        #expect(try contents() == foreign + lookalike + "\n" + line + "\n")
        #expect(try keys.list() == [key])
        #expect(try AuthorizedPhones(file: file).list().isEmpty)
        #expect(try keys.remove(key.id) == key)
        #expect(try contents() == foreign + lookalike + "\n")
    }

    @Test func aKeySshdAlreadyReadsElsewhereIsRefused() throws {
        try Data("\(Self.ed25519) hand-added\n".utf8).write(to: file)
        #expect(throws: RemoteKeys.Failure.keyAddedElsewhere) {
            try RemoteKeys(file: file).add(try SSHPublicKey.parse(Self.ed25519), name: "x", shim: Self.shim)
        }
    }

    @Test(arguments: [
        (ForcedShell.cmd, #"command="\"C:\a\agterm-sh.exe\"""#),
        (.powershell, #"command="& 'C:\a\agterm-sh.exe'""#),
        (.posix, #"command="'C:\a\agterm-sh.exe'""#),
    ])
    func theCommandIsWrittenForTheShellSshdRunsItWith(shell: ForcedShell, command: String) throws {
        let keys = RemoteKeys(file: file)
        _ = try keys.add(try SSHPublicKey.parse(Self.ed25519), name: "x", shim: #"C:\a\agterm-sh.exe"#, shell: shell)
        #expect(try contents().contains(",\(command) ssh-ed25519 "))
        #expect(try keys.list().map(\.shim) == [#"C:\a\agterm-sh.exe"#])
    }

    @Test func aTruncatedKeyIsRefused() {
        let typeOnly = Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8)).base64EncodedString()
        #expect(throws: RemoteKeys.Failure.malformed) { try SSHPublicKey.parse("ssh-ed25519 \(typeOnly)") }
    }

    @Test(arguments: [
        #"C:\Program Files\WindowsApps\agterm_0.48.1_x64\agterm-sh.exe"#,
        #"C:\agterm\agterm-sh.exe" & calc & ".exe"#,
        #"C:\%TEMP%\agterm-sh.exe"#,
        #"\\server\share\agterm-sh.exe"#,
        #"C:\agterm\cmd.exe"#,
    ])
    func aCommandPathSshdCouldMisreadIsRefused(shim: String) throws {
        #expect(throws: RemoteKeys.Failure.shim(shim)) {
            try RemoteKeys(file: file).add(try SSHPublicKey.parse(Self.ed25519), name: "x", shim: shim)
        }
    }
}
