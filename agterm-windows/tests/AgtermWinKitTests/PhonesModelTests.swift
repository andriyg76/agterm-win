import AgtermWinKit
import Foundation
import Testing
import agtermCore

// Settings ▸ Phones' Non-standard ssh server (#625, umputun/agterm#1204): Add Phone pairs through the chosen sshd.exe,
// its config and port, and an invalid choice is refused, leaving the pairing as it was
@MainActor
struct PhonesModelTests {
    private final class Calls: @unchecked Sendable {
        var argv: [[String]] = []
    }

    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("phones-\(UUID().uuidString)")

    private func native(_ url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
    }

    private func model(_ calls: Calls) -> PhonesModel {
        // sshd -G reports port 22 for every query, so a chosen port is what overrides it
        let identity = HostIdentity(user: "me", home: native(directory), keyDirectory: native(directory)) { argv in
            calls.argv.append(argv)
            return HostIdentity.Output(status: 0, stdout: Data("port 22\n".utf8), stderr: Data())
        }
        return PhonesModel(store: AuthorizedPhones(file: directory.appendingPathComponent("authorized_keys")), identity: identity,
                           redeemer: nil)
    }

    @Test func aChosenSshdAnswersEveryQueryAndItsPortIsDialed() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let program = native(directory.appendingPathComponent("sshd.exe"))
        let config = native(directory.appendingPathComponent("sshd_config"))
        FileManager.default.createFile(atPath: program, contents: Data())
        FileManager.default.createFile(atPath: config, contents: Data("port 2222\n".utf8))
        let calls = Calls()
        let phones = model(calls)

        // no port: the chosen sshd, with its config, reports the one a phone dials
        #expect(phones.use(PairingSshd(enabled: true, program: program, config: config, port: "")) == nil)
        #expect(await phones.endpointChoices().port == 22)
        #expect(calls.argv.contains { $0.first == program && $0.dropFirst().starts(with: ["-f", config]) })

        // a chosen port is dialed as it is, without asking sshd
        #expect(phones.use(PairingSshd(enabled: true, program: program, config: config, port: "2222")) == nil)
        #expect(await phones.endpointChoices().port == 2222)

        // off again: the system sshd and the port it reports
        calls.argv = []
        #expect(phones.use(nil) == nil)
        #expect(await phones.endpointChoices().port == 22)
        #expect(calls.argv.allSatisfy { $0.first != program })
    }

    @Test func anInvalidChoiceSaysWhyAndKeepsThePairing() async {
        let calls = Calls()
        let phones = model(calls)
        #expect(phones.use(PairingSshd(enabled: true, program: "", port: "2222")) == "choose the sshd program")
        #expect(phones.use(PairingSshd(enabled: true, program: "C:\\nowhere\\sshd.exe", port: "70000"))
                == "C:\\nowhere\\sshd.exe is not an executable file")
        #expect(await phones.endpointChoices().port == 22)
    }
}
