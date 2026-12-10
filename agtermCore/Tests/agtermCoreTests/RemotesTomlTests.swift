import Foundation
import Testing
@testable import agtermCore

struct RemotesTomlTests {
    @Test(arguments: [
        ("wsl.exe -d Ubuntu -e", ["wsl.exe", "-d", "Ubuntu", "-e"]),
        ("wsl:Ubuntu", ["wsl.exe", "-d", "Ubuntu", "-e"]),
        ("docker:box", ["docker", "exec", "-i", "{tty}", "box"]),
        ("plink:work", ["plink", "-batch", "{tty}", "-load", "work", "{cmd}"]),
        ("ssh:me@host", ["ssh", "{tty}", "me@host", "{cmd}"]),
        ("me@host", ["ssh", "{tty}", "me@host", "{cmd}"]),
        ("me@host:2222", ["ssh", "{tty}", "-p", "2222", "me@host", "{cmd}"]),
        ("ssh:host:22", ["ssh", "{tty}", "-p", "22", "host", "{cmd}"]),
        ("docker-ssh:me@host/box", ["ssh", "{tty}", "me@host", "docker", "exec", "-i", "{tty}", "box", "{cmd}"]),
    ])
    func aValueStandsForItsCommand(value: String, argv: [String]) throws {
        #expect(try RemoteCommands.argv(forValue: value).get() == argv)
    }

    @Test(arguments: [
        ("", RemoteCommands.ValueRefusal.empty),
        ("telnet:host", .unknownKind("telnet")),
        ("wsl:", .noTarget("wsl")),
        ("docker-ssh:host", .noTarget("docker-ssh")),
        ("docker exec -i 'box", .unclosedQuote),
    ])
    func anUnusableValueSaysWhy(value: String, refusal: RemoteCommands.ValueRefusal) {
        #expect(throws: refusal) { try RemoteCommands.argv(forValue: value).get() }
    }

    @Test func pairsKeepFileOrderAndABadPairIsSkippedAlone() {
        let text = "# remotes\nzeta = 'wsl:Zeta'\n\"alpha\" = \"docker:a\"\nbad = 'telnet:x'\nmid = 'C:\\tools\\plink.exe -load mid'\n"
        let (commands, diagnostics) = RemoteCommands.parseToml(text)
        #expect(commands.names == ["zeta", "alpha", "mid"])
        #expect(commands.entries.map(\.line) == [2, 3, 5])
        #expect(commands.command(for: "mid") == ["C:\\tools\\plink.exe", "-load", "mid"])
        #expect(diagnostics.map(\.line) == [4] && diagnostics[0].message.contains("telnet"))
    }

    @Test func aFileThatIsNotStringPairsDefinesNothing() {
        let (tables, tableDiagnostics) = RemoteCommands.parseToml("[box]\nvalue = 'wsl:x'\n")
        #expect(tables.entries.isEmpty && tableDiagnostics.count == 1)
        #expect(RemoteCommands.parseToml("box wsl:x\n").commands.entries.isEmpty)
    }

    @Test func anEntryWrittenByTheWriterReadsBack() {
        let values = ["wsl:Ubuntu", "C:\\Program Files\\PuTTY\\plink.exe -load \"my box\"", "sh -c 'echo \"hi\"'"]
        let text = RemoteCommands.tomlTemplate(values.enumerated().map { (name: "r\($0.offset)", value: $0.element) })
        #expect(RemoteCommands.parseToml(text).commands.entries.map(\.value) == values)
    }

    @Test func addAppendsAndRefusesADuplicateOrUnusableValue() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try RemoteCommands.add(name: "ubuntu", value: "wsl:Ubuntu", configDirectory: directory)
        try RemoteCommands.add(name: "box", value: "docker:box", configDirectory: directory)
        #expect(throws: RemoteCommands.AddRefusal.self) { try RemoteCommands.add(name: "box", value: "docker:other", configDirectory: directory) }
        #expect(throws: RemoteCommands.AddRefusal.self) { try RemoteCommands.add(name: "x", value: "telnet:x", configDirectory: directory) }
        let text = try String(contentsOf: directory.appendingPathComponent("remotes.conf"), encoding: .utf8)
        #expect(text.hasPrefix("#") && RemoteCommands.parseToml(text).commands.names == ["ubuntu", "box"])
    }
}

struct RemotesMigrationTests {
    private func directory(_ files: [String: String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: url.appendingPathComponent(name)) }
        return url
    }

    private func read(_ directory: URL, _ name: String) -> String? {
        try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }

    @Test func aMacFileBecomesTomlAndKeepsItsOriginal() throws {
        let mac = "# hosts\ndevbox My dev box\nbuild buildbox\nme@far\n"
        let dir = try directory(["remotes.conf": mac])
        defer { try? FileManager.default.removeItem(at: dir) }
        let notes = RemotesMigration.run(configDirectory: dir)
        #expect(notes.count == 1 && read(dir, "remotes.conf.mac") == mac)
        let commands = RemoteCommands.parseToml(read(dir, "remotes.conf") ?? "").commands
        #expect(commands.names == ["devbox", "buildbox", "me@far"])
        #expect(commands.entries.map(\.value) == ["devbox", "build", "me@far"])
        #expect(RemotesMigration.run(configDirectory: dir).isEmpty)
    }

    @Test func propertiesLinesMoveVerbatimAfterTheExistingRemotesAndTheFileIsRenamed() throws {
        let dir = try directory([
            "remotes.conf": "ubuntu = 'wsl:Ubuntu'\n",
            "remote.properties": "ubuntu = wsl.exe -d Other -e\nbox = docker exec -i {tty} -u agterm box\nplink = C:\\\\tools\\\\plink.exe -load s {cmd}\n",
        ])
        defer { try? FileManager.default.removeItem(at: dir) }
        let notes = RemotesMigration.run(configDirectory: dir)
        #expect(notes.count == 1 && notes[0].contains("2 remote(s)") && notes[0].contains("1 already there"))
        #expect(read(dir, "remote.properties") == nil && read(dir, "remote.properties.migrated") != nil)
        let commands = RemoteCommands.parseToml(read(dir, "remotes.conf") ?? "").commands
        #expect(commands.names == ["ubuntu", "box", "plink"])
        #expect(commands.command(for: "ubuntu") == ["wsl.exe", "-d", "Ubuntu", "-e"])
        #expect(commands.entries.map(\.value).suffix(2) == ["docker exec -i {tty} -u agterm box", "C:\\tools\\plink.exe -load s {cmd}"])
    }

    @Test func propertiesWithoutARemotesFileStartOneWithTheHeader() throws {
        let dir = try directory(["remote.properties": "Ubuntu = wsl.exe -d Ubuntu -e\n"])
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = RemotesMigration.run(configDirectory: dir)
        let text = read(dir, "remotes.conf") ?? ""
        #expect(text.hasPrefix("# remotes.conf") && RemoteCommands.parseToml(text).commands.names == ["Ubuntu"])
    }

    @Test func aBrokenTomlFileIsNeitherConvertedNorAppendedTo() throws {
        let broken = "ubuntu = 'wsl:Ubuntu\n"
        let dir = try directory(["remotes.conf": broken, "remote.properties": "box = docker exec -i box\n"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let notes = RemotesMigration.run(configDirectory: dir)
        #expect(notes.count == 1 && read(dir, "remotes.conf") == broken && read(dir, "remote.properties") != nil)
    }
}
