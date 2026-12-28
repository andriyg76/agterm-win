#if os(Windows)
import ArgumentParser
import Foundation
import WinSDK
import agtermCore

/// Server is `server install` on agterm-win, where a host is a `remote.properties` remote, such as a WSL distribution.
struct Server: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "agterm-server on remote.properties remotes.", subcommands: [Install.self, Probe.self, Start.self, Recreate.self, ServerUpdates.self, ServerClients.self, ServerStop.self])

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Install or upgrade agterm-server on a remote.properties remote.",
            discussion: """
            Installs the agterm-server release this agterm-win is locked to on a remote that remote.properties names, \
            as agterm-win does when one needs it: asks the remote which system and architecture it has, downloads that Linux release \
            tarball from GitHub, checks it against the sha256 agterm-win was built with, unpacks it into ~/.local/lib/agterm-server and \
            runs its installer, each through the remote's command. --from FILE uses an asset already on this PC instead. When the remote's \
            agterm-server answers with another version, --if-different says what to do: replace it, keep it, or replace only an older \
            one with the same suffix (older); without it nothing is installed. Exits 0 when installed or kept, 3 when installed but the \
            agent hooks are incomplete, 4 when installed but left to start with the next start of the remote's user manager, 5 when a \
            server of another version needs --if-different, and 1 on failure, with the reason on stderr.
            """)
        @Argument(help: "The remote's name in remote.properties.") var destination: String
        @Option(name: .customLong("from"),
                help: ArgumentHelp("Use an asset already on this PC instead of downloading one; it must still match the sha256.",
                                   valueName: "file"))
        var source: String?
        @Option(name: .customLong("if-different"),
                help: ArgumentHelp("What to do with an installed agterm-server of another version: replace, keep or older.",
                                   valueName: "mode"))
        var ifDifferent: String?

        func validate() throws {
            guard let ifDifferent, ServerInstall.IfDifferent(rawValue: ifDifferent) == nil else { return }
            throw ValidationError("--if-different must be replace, keep or older")
        }

        func run() throws {
            RemoteCommands.useConfigured()
            _ = try RemoteCommands.current.ensureContainer(destination, run: RemoteServerInstaller.docker)
            let code = try RemoteServerInstaller.install(destination: destination, source: source,
                                                         ifDifferent: ifDifferent.flatMap(ServerInstall.IfDifferent.init(rawValue:)))
            if code != 0 { throw ExitCode(code) }
        }
    }
}

extension Server {
    struct Recreate: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Remove a docker remote's container and create it again from its create settings.",
            discussion: """
            Runs `docker rm -f` and then `docker run` with the record's create.image, mounts, ports, env and args, through \
            the record's docker (on this PC, or on its `on` record's host). Whatever the container held outside its mounts \
            is lost. Exits 0 once the new container runs, and 1 when the record has no create table or docker failed.
            """)
        @Argument(help: "The docker record's name in remotes.conf.") var destination: String

        func run() throws {
            RemoteCommands.useConfigured()
            guard RemoteCommands.current.command(for: destination) != nil else {
                throw SocketClientError("\(destination) is not defined in \(RemoteCommands.fileName)")
            }
            guard try RemoteCommands.current.ensureContainer(destination, recreate: true, run: RemoteServerInstaller.docker) != nil else {
                throw SocketClientError("\(destination) is not a docker record with a create table")
            }
            print("\(destination): container recreated")
        }
    }
}

extension Server {
    struct Probe: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Ask a remote.properties remote which system and architecture it has, and whether agterm-server is released for it.",
            discussion: """
            Runs `server install`'s first step through the remote's command and changes nothing there: prints the system and \
            architecture, and the agterm-server release it takes, or why there is none. For a host that takes a release it adds what runs and is installed there and `setup`: each setup step's \
            state and the one action to take next. Exits 0 when the remote answered, whether or not a release exists, and 1 when it could not be asked.
            """)
        @Argument(help: "The remote's name in remote.properties.") var destination: String
        @Flag(name: .long, help: "Print the result as JSON.") var json = false

        func run() throws {
            RemoteCommands.useConfigured()
            guard RemoteCommands.current.command(for: destination) != nil else {
                throw SocketClientError("'\(destination)' is not defined in \(RemoteCommands.fileName)")
            }
            let connection = TerminfoInstall.Connection(destination: destination)
            let platform = try ServerProbe.platform(connection, capture: RemoteServerInstaller.capture)
            var state: (facts: RemoteHostState.Facts, action: RemoteHostState.Action)?
            if RemoteHostProbe.server(for: platform, host: destination).architecture != nil {
                let facts = try ServerProbe.facts(connection, capture: RemoteServerInstaller.capture)
                state = (facts, RemoteHostState.action(facts, host: destination, shipped: try? RemoteServerInstaller.release().version,
                                                       policy: .ask))
            }
            let setup = ServerProbe.setup(connection, platform: platform, state: state, capture: RemoteServerInstaller.capture)
            print(ServerProbe.report(host: destination, platform: platform, state: state, setup: setup, json: json))
        }
    }

    struct Start: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Start what serves a remote.properties remote's sessions: its installed agterm-server, or its own terminal.",
            discussion: """
            Runs `server probe`'s steps through the remote's command, then the one an attach would take: nothing when its \
            terminal or agterm-server already answers, otherwise starts the installed agterm-server. Where agterm-linux is \
            installed but not running, --start-server starts agterm-server and --wait-terminal SECONDS waits for agterm-linux. \
            Asks nothing: a step that needs one of these flags, or an installed server of another version, exits 5 naming it. \
            Exits 0 when the remote serves, and 1 on failure or when nothing is installed (`server install` installs).
            """)
        @Argument(help: "The remote's name in remote.properties.") var destination: String
        @Flag(name: .customLong("start-server"), help: "Start the installed agterm-server where agterm-linux is installed but not running.")
        var startServer = false
        @Option(name: .customLong("wait-terminal"),
                help: ArgumentHelp("Wait up to SECONDS for agterm-linux to answer instead of starting agterm-server.", valueName: "seconds"))
        var waitTerminal: Int?

        func validate() throws {
            if let waitTerminal, waitTerminal < 1 { throw ValidationError("--wait-terminal takes a positive number of seconds") }
            if startServer, waitTerminal != nil { throw ValidationError("--start-server and --wait-terminal exclude each other") }
        }

        func run() throws {
            RemoteCommands.useConfigured()
            guard RemoteCommands.current.command(for: destination) != nil else {
                throw SocketClientError("'\(destination)' is not defined in \(RemoteCommands.fileName)")
            }
            let starter = ServerStarter(
                capture: RemoteServerInstaller.capture,
                run: { try RemoteServerInstaller.run($0, passthrough: true).status },
                say: { print($0); fflush(stdout) },
                refuse: { StandardError.write($0 + "\n") })
            let code = try starter.start(TerminfoInstall.Connection(destination: destination),
                                         shipped: try? RemoteServerInstaller.release().version,
                                         options: .init(startServer: startServer, waitTerminal: waitTerminal))
            if code != 0 { throw ExitCode(code) }
        }
    }
}

/// RemoteServerInstaller runs the steps `ServerInstaller` runs over ssh on a Mac through a remote's own command.
/// agterm-win's own install runs this command, so it is the one implementation.
enum RemoteServerInstaller {
    private static let system32 = (ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#) + #"\System32\"#

    static func install(destination: String, source: String?, ifDifferent: ServerInstall.IfDifferent?) throws -> Int32 {
        guard RemoteCommands.current.command(for: destination) != nil else {
            throw SocketClientError("'\(destination)' is not defined in \(RemoteCommands.fileName); agtermctl on Windows "
                + "installs agterm-server only on a remote defined there")
        }
        let connection = TerminfoInstall.Connection(destination: destination)
        let release = try self.release()

        let architecture = try ServerProbe.architecture(connection, capture: capture)
        let current = installedVersion(connection)
        switch ServerInstall.decision(installed: current, shipped: release.version, destination: destination, ifDifferent: ifDifferent) {
        case .install: break
        case .keep(let version):
            say("kept agterm-server \(version) on \(destination)")
            return 0
        case .refuse(let reason):
            StandardError.write(reason + "\n")
            return ServerInstall.refusedExitCode
        }

        let asset = ServerInstall.assetName(version: release.version, architecture: architecture)
        let expected: String
        do {
            expected = try ServerInstall.checksum(for: asset, in: release.checksums)
        } catch {
            // a development build carries only the servers it was staged with (stage.ps1 -ServerAssets for the Linux ones)
            if ServerInstall.isDevelopment(version: release.version) {
                throw SocketClientError("this development build of agterm-win carries no \(asset); stage it with that server "
                    + "(scripts\\stage.ps1 -ServerAssets) to install it on this host")
            }
            throw SocketClientError("this agterm-win's \(ServerInstall.checksumFile) has no usable entry for \(asset): \(error)")
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(asset)
        let bundled = URL(fileURLWithPath: Bundle.main.executablePath ?? "").deletingLastPathComponent()
            .appendingPathComponent("server-assets").appendingPathComponent(asset)
        if let source {
            try snapshot(source, to: file)
        } else if FileManager.default.fileExists(atPath: bundled.path) {
            // a CI build's own agterm-server: no release carries it, so the package does (stage.ps1)
            say("using \(asset) from this agterm-win")
            try snapshot(bundled.path, to: file)
        } else if ServerInstall.isDevelopment(version: release.version) {
            // no release carries a development build's server, so there is nothing to download
            throw SocketClientError("this development build of agterm-win has \(asset)'s sha256 but not the file; stage it again")
        } else {
            let url = ServerInstall.downloadURL(version: release.version, architecture: architecture, repository: release.repository)
            say("downloading \(url.absoluteString)")
            let curl = try run([system32 + "curl.exe", "--fail", "--silent", "--show-error", "--location", "--proto", "=https",
                                "--proto-redir", "=https", "--max-filesize", String(ServerInstall.downloadLimit), "--output",
                                file.path, url.absoluteString])
            guard curl.status == 0 else { throw SocketClientError("could not download \(url.absoluteString): \(curl.errors)") }
        }
        guard try sha256(of: file) == expected else {
            throw SocketClientError("\(asset) does not match the sha256 this agterm-win was built with; nothing was installed")
        }

        say("unpacking \(asset) on \(destination)")
        let unpacked = try run(ServerInstall.unpackCommand(connection), input: file)
        guard unpacked.status == 0 else { throw SocketClientError("unpacking on \(destination) failed: exit \(unpacked.status): \(unpacked.errors)") }
        let installed = try run(ServerInstall.installerCommand(connection), passthrough: true)
        switch installed.status {
        case 0: say("installed agterm-server \(release.version) on \(destination)")
        case 3: say("installed agterm-server \(release.version) on \(destination); the agent hooks are incomplete")
        case 4: say("installed agterm-server \(release.version) on \(destination); it starts with the next start of the user manager")
        default:
            let output = RemoteCommands.outputText(installed.output)
            throw SocketClientError(ServerInstall.installerFailure(destination: destination, status: installed.status, output: output))
        }
        return installed.status
    }

    /// release is the server release and checksums agterm-win was built with: stage.ps1 puts both beside agtermctl.exe,
    /// and a build run from the source tree reads agterm-windows' own.
    static func capture(_ argv: [String]) throws -> (succeeded: Bool, output: Data) {
        let answer = try run(argv)
        // a failure keeps stderr only where cmd.exe or PowerShell says it cannot run the POSIX line (`SshdShell.remoteShell`):
        // any other stderr, such as wsl.exe's UTF-16, would change the reason every caller words from the output
        let refusal = answer.status != 0 && SshdShell.remoteShell(refusing: answer.errors) != nil
        return (answer.status == 0, refusal ? answer.output + Data(answer.errors.utf8) : answer.output)
    }

    /// docker runs a container step, keeping docker's stderr for the failure message.
    static func docker(_ argv: [String]) throws -> (succeeded: Bool, output: Data) {
        let answer = try run(argv)
        return (answer.status == 0, answer.output + Data(answer.errors.utf8))
    }

    static func release() throws -> (repository: String, version: String, checksums: String) {
        let beside = URL(fileURLWithPath: Bundle.main.executablePath ?? "").deletingLastPathComponent()
        let tree = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("agterm-windows")
        func file(_ name: String, source: String) -> URL {
            let packaged = beside.appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: packaged.path) ? packaged : tree.appendingPathComponent(source)
        }
        let line: String
        let checksums: String
        do {
            line = try String(contentsOf: file("SERVER_RELEASE", source: "SERVER_RELEASE"), encoding: .utf8)
            checksums = try String(contentsOf: file(ServerInstall.checksumFile, source: "vendor/server/\(ServerInstall.checksumFile)"),
                                   encoding: .utf8)
        } catch {
            throw SocketClientError("no SERVER_RELEASE and \(ServerInstall.checksumFile) beside agtermctl: \(error)")
        }
        guard let release = ServerInstall.Release(line) else {
            throw SocketClientError("SERVER_RELEASE is not `<owner>/<repo> <version>`: \(line.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return (release.repository, release.version, checksums)
    }

    /// installedVersion asks the remote's own agtermctl for its server's version, nil when none answers.
    private static func installedVersion(_ connection: TerminfoInstall.Connection) -> String? {
        guard let argv = try? ServerInstall.versionCommand(connection),
              let reply = try? run(argv), reply.status == 0 else { return nil }
        return ServerInstall.installedVersion(versionReply: reply.output)
    }

    // agterm-win reads these lines from a pipe as they come
    private static func say(_ line: String) {
        print(line)
        fflush(stdout)
    }

    private static func snapshot(_ source: String, to file: URL) throws {
        let size = (try? FileManager.default.attributesOfItem(atPath: source)[.size] as? Int) ?? nil
        guard let size else { throw SocketClientError("could not read \(source) as a regular file") }
        guard size <= ServerInstall.downloadLimit else { throw SocketClientError("\(source) is larger than \(ServerInstall.downloadLimit) bytes") }
        try Data(contentsOf: URL(fileURLWithPath: source)).write(to: file)
    }

    /// sha256 asks certutil, which every Windows has, for the file's digest: the one line of 64 hex digits it prints.
    private static func sha256(of file: URL) throws -> String {
        let hashed = try run([system32 + "certutil.exe", "-hashfile", file.path, "SHA256"])
        let digest = String(decoding: hashed.output, as: UTF8.self).split(whereSeparator: \.isNewline)
            .map { $0.filter { !$0.isWhitespace }.lowercased() }
            .first { $0.count == 64 && $0.allSatisfy(\.isHexDigit) }
        guard hashed.status == 0, let digest else { throw SocketClientError("certutil could not hash \(file.path): \(hashed.errors)") }
        return digest
    }

    /// executable is `name` as Process needs it: a path as given, else the first PATH directory holding it, `.exe` added
    /// when the name has no extension.
    private static func executable(_ name: String) -> URL {
        guard !name.contains("\\"), !name.contains("/") else { return URL(fileURLWithPath: name) }
        let file = name.contains(".") ? name : name + ".exe"
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ProcessInfo.processInfo.environment["Path"] ?? ""
        for directory in path.split(separator: ";") where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent(file)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return URL(fileURLWithPath: system32 + file)
    }

    /// run starts `argv`, with `input` on its stdin, and returns what it printed; `passthrough` also copies its output to
    /// this command's stdout as it comes, stderr included, so a reader of one pipe sees every line in order.
    static func run(_ argv: [String], input: URL? = nil, passthrough: Bool = false) throws
        -> (status: Int32, output: Data, errors: String) {
        let process = Process()
        process.executableURL = executable(argv[0])
        process.arguments = Array(argv.dropFirst())
        process.standardInput = try input.map { try FileHandle(forReadingFrom: $0) } ?? FileHandle.nullDevice
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = passthrough ? output : errors
        do {
            try process.run()
        } catch {
            throw SocketClientError("could not start \(argv[0]): \(error)")
        }
        guard !passthrough else {
            let console = GetFileType(GetStdHandle(STD_OUTPUT_HANDLE)) == DWORD(FILE_TYPE_CHAR)
            var data = Data()
            var previous: UInt8?
            while case let chunk = output.fileHandleForReading.availableData, !chunk.isEmpty {
                FileHandle.standardOutput.write(console ? ServerInstall.consoleText(chunk, previous: &previous) : chunk)
                data += chunk
            }
            process.waitUntilExit()
            return (process.terminationStatus, data, "")
        }
        // both pipes drain at once, so a chatty child cannot block on the one not being read
        nonisolated(unsafe) var errorData = Data()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            errorData = errors.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        process.waitUntilExit()
        let text = RemoteCommands.outputText(errorData).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, data, text.isEmpty ? "exit \(process.terminationStatus)" : text)
    }
}
#endif
