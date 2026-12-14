import Foundation
import Testing
@testable import agtermCore

struct RemotesConfTests {
    private func argv(_ text: String, _ name: String) -> [String]? {
        let (conf, _) = RemotesConf.parse(text)
        return conf.record(named: name).flatMap { try? conf.argv($0).get() }
    }

    @Test(arguments: [
        ("wsl = 'Ubuntu'", ["wsl.exe", "-d", "Ubuntu", "-e"]),
        ("ssh = 'work'", ["ssh", "{tty}", "work", "{cmd}"]),
        ("putty = 'winbox'", ["plink", "-batch", "{tty}", "-load", "winbox", "{cmd}"]),
        ("docker = 'box'", ["docker", "exec", "-i", "{tty}", "box"]),
        ("cmd = 'C:\\tools\\my tool.exe connect {cmd}'", ["C:\\tools\\my", "tool.exe", "connect", "{cmd}"]),
        ("cmd = '\"C:\\tools\\my tool.exe\" connect {cmd}'", ["C:\\tools\\my tool.exe", "connect", "{cmd}"]),
    ])
    func eachTypeBuildsItsBuiltInCommand(record: String, expected: [String]) {
        #expect(argv("[remote.r]\n\(record)\n", "r") == expected)
    }

    @Test func recordPartsOverrideDefaultsWhichOverrideTheBuiltInOnes() {
        let text = """
        [defaults.docker]
        program = 'podman'
        args = '-u agterm'

        [defaults.putty]
        program = 'C:\\Program Files\\PuTTY\\plink.exe'

        [remote.agbox]
        docker = 'agbox'

        [remote.rootbox]
        docker = 'rootbox'
        args = ''

        [remote.deploy]
        ssh = 'me@work.lan'
        args = ['-p', '2222']
        args_after = 'sudo -iu deploy'

        [remote.winbox]
        putty = 'winbox'

        [remote.wslroot]
        wsl = 'Ubuntu'
        args = '-u root'
        """
        #expect(argv(text, "agbox") == ["podman", "exec", "-i", "{tty}", "-u", "agterm", "agbox"])
        #expect(argv(text, "rootbox") == ["podman", "exec", "-i", "{tty}", "rootbox"])
        #expect(argv(text, "deploy") == ["ssh", "{tty}", "-p", "2222", "me@work.lan", "sudo", "-iu", "deploy", "{cmd}"])
        #expect(argv(text, "winbox")?.first == "C:\\Program Files\\PuTTY\\plink.exe")
        #expect(argv(text, "wslroot") == ["wsl.exe", "-d", "-u", "root", "Ubuntu", "-e"])
    }

    @Test func aDockerRecordOnAnSshRecordRunsThroughItsTransportWithItsWordsQuoted() {
        let text = """
        [remote.work]
        ssh = 'work'
        args = '-J bastion'

        [remote.app]
        docker = 'app'
        on = 'work'
        args = ['-e', 'GREETING=hello world']
        """
        #expect(argv(text, "app") == ["ssh", "{tty}", "-J", "bastion", "work", "'docker'", "'exec'", "'-i'", "{tty}", "'-e'",
                                      "'GREETING=hello world'", "'app'", "{cmd}"])
    }

    @Test func createAddsTheExecUserWorkdirAndEnvironment() throws {
        let text = """
        [remote.agbox]
        docker = 'agbox'
        create.image = 'ghcr.io/me/devbox:latest'
        create.user = 'agterm'
        create.workdir = '/home/agterm'
        create.env = ['XDG_RUNTIME_DIR=/run/user/2000']
        create.mounts = ['C:\\src:/src']
        create.ports = ['8080:3000']
        """
        let (conf, diagnostics) = RemotesConf.parse(text)
        #expect(diagnostics.isEmpty)
        let record = try #require(conf.record(named: "agbox"))
        #expect(record.create?.mounts == ["C:\\src:/src"] && record.create?.ports == ["8080:3000"])
        #expect(try conf.argv(record).get() == ["docker", "exec", "-i", "{tty}", "-u", "agterm", "-w", "/home/agterm",
                                                "-e", "XDG_RUNTIME_DIR=/run/user/2000", "agbox"])
    }

    @Test func forwardHoldsTheTunnelsOnTheRecordsTransport() throws {
        let text = """
        [defaults.putty]
        program = 'C:\\PuTTY\\plink.exe'

        [remote.work]
        ssh = 'work'
        args = '-p 2222'
        forward = ['8080:3000', '5433:db:5432']

        [remote.app]
        docker = 'app'
        on = 'winbox'
        forward = ['18080:18080']

        [remote.winbox]
        putty = 'winbox'
        """
        let (conf, diagnostics) = RemotesConf.parse(text)
        #expect(diagnostics.isEmpty)
        let work = try #require(conf.record(named: "work")), app = try #require(conf.record(named: "app"))
        #expect(try conf.forwardArgv(work)?.get() == ["ssh", "-N", "-o", "ExitOnForwardFailure=yes", "-p", "2222",
                                                      "-L", "127.0.0.1:8080:localhost:3000", "-L", "127.0.0.1:5433:db:5432", "work"])
        #expect(try conf.forwardArgv(app)?.get() == ["C:\\PuTTY\\plink.exe", "-batch", "-N", "-L", "127.0.0.1:18080:localhost:18080",
                                                     "-load", "winbox"])
        #expect(conf.forwardArgv(try #require(conf.record(named: "winbox"))) == nil)
    }

    @Test(arguments: ["wsl = 'Ubuntu'", "docker = 'box'", "cmd = 'x {cmd}'"])
    func forwardWithoutAnSshOrPuttyTransportIsRefused(record: String) {
        let (conf, diagnostics) = RemotesConf.parse("[remote.r]\n\(record)\nforward = ['8080:3000']\n")
        #expect(conf.records.isEmpty && diagnostics.count == 1)
    }

    @Test func recordsKeepFileOrderAndABadRecordIsSkippedAlone() {
        let text = """
        [remote.zeta]
        wsl = 'Zeta'

        [remote."my box"]
        docker = 'box'

        [remote.two]
        wsl = 'a'
        ssh = 'b'

        [remote.none]
        args = '-x'

        [remote.typo]
        ssh = 'h'
        arg = '-x'

        [remote.alpha]
        ssh = 'alpha'

        [remote.lost]
        docker = 'x'
        on = 'nowhere'
        """
        let (conf, diagnostics) = RemotesConf.parse(text)
        let built = conf.commands()
        #expect(built.commands.names == ["zeta", "alpha"])
        #expect(built.commands.entries.map(\.line) == [1, 18])
        #expect(Set((diagnostics + built.diagnostics).map(\.line)) == [4, 7, 11, 14, 21])
    }

    @Test func textThatIsNotTomlDefinesNothing() {
        let (conf, diagnostics) = RemotesConf.parse("agbox Mac host\n")
        #expect(conf.records.isEmpty && diagnostics.count == 1)
    }

    @Test(arguments: ["8080:3000", "8080:db:5432"])
    func aForwardTakesPortsWithAnOptionalHost(pair: String) {
        #expect(RemotesConf.isForward(pair))
    }

    @Test(arguments: ["8080", "x:3000", "8080:70000", "8080::3000"])
    func aForwardRefusesAnythingElse(pair: String) {
        #expect(!RemotesConf.isForward(pair))
    }

    @Test func aWrittenRecordReadsBack() {
        let records = [
            RemotesConf.Record(name: "Ubuntu", kind: .wsl, target: "Ubuntu"),
            RemotesConf.Record(name: "plink", kind: .cmd, target: "\"C:\\Program Files\\PuTTY\\plink.exe\" -load \"my box\" {cmd}"),
            RemotesConf.Record(name: "it's", kind: .ssh, target: "me@host", parts: .init(args: ["-o", "Opt='x'"]), forward: ["8080:3000"]),
            RemotesConf.Record(name: "app", kind: .docker, target: "app", on: "it's",
                               create: .init(image: "img", user: "agterm", mounts: ["/srv:/srv"], ports: ["1:2"])),
        ]
        let parsed = RemotesConf.parse(RemotesConf.template(records))
        #expect(parsed.diagnostics.isEmpty)
        #expect(parsed.conf.records.map { var copy = $0; copy.line = 0; return copy } == records)
    }

    @Test func addAppendsAndRefusesADuplicateOrUnbuildableRecord() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try RemoteCommands.add(.init(name: "ubuntu", kind: .wsl, target: "Ubuntu"), configDirectory: directory)
        try RemoteCommands.add(.init(name: "box", kind: .docker, target: "box"), configDirectory: directory)
        #expect(throws: RemoteCommands.AddRefusal.self) {
            try RemoteCommands.add(.init(name: "box", kind: .docker, target: "other"), configDirectory: directory)
        }
        #expect(throws: RemoteCommands.AddRefusal.self) {
            try RemoteCommands.add(.init(name: "app", kind: .docker, target: "app", on: "nowhere"), configDirectory: directory)
        }
        let text = try String(contentsOf: directory.appendingPathComponent("remotes.conf"), encoding: .utf8)
        #expect(text.hasPrefix("#") && RemotesConf.parse(text).conf.records.map(\.name) == ["ubuntu", "box"])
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

    @Test func aMacFileBecomesSshRecordsAndKeepsItsOriginal() throws {
        let mac = "# hosts\ndevbox My dev box\nbuild buildbox\nme@far\n"
        let dir = try directory(["remotes.conf": mac])
        defer { try? FileManager.default.removeItem(at: dir) }
        let notes = RemotesMigration.run(configDirectory: dir)
        #expect(notes.count == 1 && read(dir, "remotes.conf.mac") == mac)
        let records = RemotesConf.parse(read(dir, "remotes.conf") ?? "").conf.records
        #expect(records.map(\.name) == ["devbox", "buildbox", "me@far"])
        #expect(records.map(\.target) == ["devbox", "build", "me@far"] && records.allSatisfy { $0.kind == .ssh })
        #expect(RemotesMigration.run(configDirectory: dir).isEmpty)
    }

    @Test func propertiesLinesBecomeCmdRecordsAfterTheExistingOnesAndTheFileIsRenamed() throws {
        let dir = try directory([
            "remotes.conf": "[remote.ubuntu]\nwsl = 'Ubuntu'\n",
            "remote.properties": "ubuntu = wsl.exe -d Other -e\nbox = docker exec -i {tty} -u agterm box\nplink = C:\\\\tools\\\\plink.exe -load s {cmd}\n",
        ])
        defer { try? FileManager.default.removeItem(at: dir) }
        let notes = RemotesMigration.run(configDirectory: dir)
        #expect(notes.count == 1 && notes[0].contains("2 remote(s)") && notes[0].contains("1 already there"))
        #expect(read(dir, "remote.properties") == nil && read(dir, "remote.properties.migrated") != nil)
        let conf = RemotesConf.parse(read(dir, "remotes.conf") ?? "").conf
        #expect(conf.records.map(\.name) == ["ubuntu", "box", "plink"])
        #expect(conf.commands().commands.command(for: "ubuntu") == ["wsl.exe", "-d", "Ubuntu", "-e"])
        #expect(conf.records.suffix(2).map(\.target) == ["docker exec -i {tty} -u agterm box", "C:\\tools\\plink.exe -load s {cmd}"])
    }

    @Test func propertiesWithoutARemotesFileStartOneWithTheHeader() throws {
        let dir = try directory(["remote.properties": "Ubuntu = wsl.exe -d Ubuntu -e\n"])
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = RemotesMigration.run(configDirectory: dir)
        let text = read(dir, "remotes.conf") ?? ""
        #expect(text.hasPrefix("# remotes.conf") && RemotesConf.parse(text).conf.records.map(\.name) == ["Ubuntu"])
    }

    @Test func windowsShellRecordsAreCommentedOutAndTheOldShimRenamedLeavingTheRestAsWritten() throws {
        let conf = """
        [remote.box]
        cmd = 'docker exec -i {tty} box'

        [remote.ps]
        cmd = 'C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe -NoProfile -Command {cmd}'

        [remote.server]
        cmd = '"C:\\Users\\me\\.local\\lib\\agterm-server\\agterm-ssh.exe" -c {cmd}'

        [remote.ubuntu]
        cmd = 'wsl.exe -d Ubuntu -e'

        """
        let dir = try directory(["remotes.conf": conf, "remote.properties": "local = cmd /d /c\n"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let notes = RemotesMigration.run(configDirectory: dir)
        #expect(notes.count == 2 && notes[1].contains("server now run agterm-sh.exe") && notes[1].contains("ps, local commented out"))
        let text = read(dir, "remotes.conf") ?? ""
        let records = RemotesConf.parse(text).conf.records
        #expect(records.map(\.name) == ["box", "server", "ubuntu"])
        #expect(records[1].target == #""C:\Users\me\.local\lib\agterm-server\agterm-sh.exe" -c {cmd}"#)
        #expect(text.contains("# cmd = 'cmd /d /c'") && read(dir, "remotes.conf.before-agterm-sh") != nil)
        #expect(RemotesMigration.run(configDirectory: dir).isEmpty)
    }

    @Test func aBrokenTomlFileIsNeitherConvertedNorAppendedTo() throws {
        let broken = "[remote.ubuntu]\nwsl = 'Ubuntu\n"
        let dir = try directory(["remotes.conf": broken, "remote.properties": "box = docker exec -i box\n"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let notes = RemotesMigration.run(configDirectory: dir)
        #expect(notes.count == 1 && read(dir, "remotes.conf") == broken && read(dir, "remote.properties") != nil)
    }
}
