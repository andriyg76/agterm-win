#if os(macOS)
import ArgumentParser
import CryptoKit
import Foundation
import agtermCore

// MARK: - server

/// Server groups the agterm-server commands. Local-only, like `terminfo`: it runs ssh and a download on this Mac and never opens the control socket.
/// macOS only, since it installs the release this app shipped with.
struct Server: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "agterm-server on Linux hosts.",
        subcommands: [Install.self, Probe.self, Start.self]
    )

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Install or upgrade agterm-server on a Linux or Windows host over ssh.",
            discussion: """
            Installs the agterm-server release matching this app's version: asks the host which shell, system and \
            architecture it has (Linux on aarch64 or x86_64 gets a release), downloads that release tarball from GitHub, checks it against the sha256 the app \
            was built with, unpacks it into ~/.local/lib/agterm-server and runs its installer, which sets up the \
            systemd user service, enables linger and installs the agent hooks. Running it again upgrades in place. \
            A Windows host answering in cmd or PowerShell on AMD64 or ARM64 gets the Windows zip, unpacked by its tar.exe \
            into %USERPROFILE%\\.local\\lib\\agterm-server and started by a scheduled task at logon. \
            --from FILE uses a tarball already on this Mac instead of downloading one; it must match the same \
            sha256 for the host's architecture.

            The connection is interactive, as with terminfo install: a password or host-key prompt is answered on \
            this terminal, and other settings belong in ~/.ssh/config. Exits 0 when installed, 3 when installed but \
            the agent hooks are incomplete, 4 when installed but left to start with the next start of the host's user manager, \
            and 1 on installation failure, with the reason on stderr. A development build \
            has no release to install; scripts/install-server.sh installs from a source tree.
            """)
        @Argument(help: "The host, as ssh would take it: host, user@host, or an alias from ~/.ssh/config; or a \(RemoteCommands.fileName) name.")
        var destination: String
        @Option(name: .short, help: ArgumentHelp("Port to connect to on the remote host.", valueName: "port"))
        var port: Int?
        @Option(name: .short, help: ArgumentHelp("Identity file for public key authentication. Repeat to offer several.",
                                                 valueName: "file"))
        var identity: [String] = []
        @Option(name: .customShort("J"), help: ArgumentHelp("Jump host, as ssh -J takes it.", valueName: "host"))
        var jump: String?
        @Option(name: .customShort("F"), help: ArgumentHelp("Per-user ssh configuration file.", valueName: "file"))
        var config: String?
        @Option(name: .customLong("from"),
                help: ArgumentHelp("Use a tarball already on this Mac instead of downloading one; it must still match this app's sha256.",
                                   valueName: "file"))
        var source: String?

        var connection: TerminfoInstall.Connection {
            TerminfoInstall.Connection(destination: destination, port: port, identities: identity, jump: jump,
                                       config: config)
        }

        // a bad destination is a refusal with exit 1 like every other, so it is checked in run, not validate
        func run() throws {
            RemoteCommands.useConfigured()
            let code = try ServerInstaller(effects: .live).install(connection, source: source)
            if code != 0 { throw ExitCode(code) }
        }
    }
}

extension Server {
    struct Probe: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Ask a host which shell, system and architecture it has, and whether agterm-server is released for it.",
            discussion: """
            Runs `server install`'s first step and changes nothing on the host: prints the shell family it runs commands \
            in (posix, cmd or powershell), its system and architecture, and the agterm-server release it takes, or why \
            there is none. For a host that takes a release it adds what runs and is installed there and `setup`: each setup step's \
            state and the one action to take next. Exits 0 when the host answered, whether or not a release exists, and 1 when it could not be \
            asked or its answer did not parse.
            """)
        @Argument(help: "The host, as ssh would take it: host, user@host, or an alias from ~/.ssh/config; or a \(RemoteCommands.fileName) name.")
        var destination: String
        @Option(name: .short, help: ArgumentHelp("Port to connect to on the remote host.", valueName: "port"))
        var port: Int?
        @Option(name: .short, help: ArgumentHelp("Identity file for public key authentication. Repeat to offer several.",
                                                 valueName: "file"))
        var identity: [String] = []
        @Option(name: .customShort("J"), help: ArgumentHelp("Jump host, as ssh -J takes it.", valueName: "host"))
        var jump: String?
        @Option(name: .customShort("F"), help: ArgumentHelp("Per-user ssh configuration file.", valueName: "file"))
        var config: String?
        @Flag(name: .long, help: "Print the result as JSON.")
        var json = false

        func run() throws {
            RemoteCommands.useConfigured()
            let connection = TerminfoInstall.Connection(destination: destination, port: port, identities: identity, jump: jump,
                                                        config: config)
            let platform = try ServerProbe.platform(connection, capture: Server.capture)
            var state: (facts: RemoteHostState.Facts, action: RemoteHostState.Action)?
            if let target = RemoteHostProbe.server(for: platform, host: destination).target {
                let facts = try ServerProbe.facts(connection, target: target, shell: platform.shell, capture: Server.capture)
                let shipped = try? ServerInstaller(effects: .live).releaseInfo().version
                state = (facts, RemoteHostState.action(facts, host: destination, target: target, shipped: shipped, policy: .ask))
            }
            let setup = ServerProbe.setup(connection, platform: platform, state: state, capture: Server.capture)
            print(ServerProbe.report(host: destination, platform: platform, state: state, setup: setup, json: json))
        }
    }

    static func capture(_ argv: [String]) throws -> (succeeded: Bool, output: Data) {
        let answer: (outcome: ForegroundSpawn.Outcome, output: Data)
        do {
            answer = try ForegroundSpawn.capture(argv, environment: ProcessInfo.processInfo.environment)
        } catch let failure as ForegroundSpawn.Failure {
            throw SocketClientError("could not start \(argv[0]): \(failure.operation) failed with \(String(cString: strerror(failure.errno)))")
        }
        return (answer.outcome == .exited(0), answer.output)
    }
}

extension Server {
    struct Start: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Start what serves a host's sessions: its installed agterm-server, or its own terminal.",
            discussion: """
            Runs `server probe`'s steps, then the one an attach would take: nothing when the host's terminal or agterm-server \
            already answers, otherwise starts the installed agterm-server (its systemd user service, or a detached process \
            where systemd is not pid 1; on Windows its logon task, else a detached process). Where agterm-linux is installed \
            but not running, --start-server starts agterm-server and --wait-terminal SECONDS waits for agterm-linux instead. \
            Where agterm-win is installed on a Windows host but not running, --start starts it in the logged-on user's session. \
            Asks nothing: a step that needs one of these flags, or an installed server of another version, exits 5 naming \
            it. Exits 0 when the host serves, and 1 on failure or when nothing is installed (`server install` installs).
            """)
        @Argument(help: "The host, as ssh would take it: host, user@host, or an alias from ~/.ssh/config; or a \(RemoteCommands.fileName) name.")
        var destination: String
        @Option(name: .short, help: ArgumentHelp("Port to connect to on the remote host.", valueName: "port"))
        var port: Int?
        @Option(name: .short, help: ArgumentHelp("Identity file for public key authentication. Repeat to offer several.",
                                                 valueName: "file"))
        var identity: [String] = []
        @Option(name: .customShort("J"), help: ArgumentHelp("Jump host, as ssh -J takes it.", valueName: "host"))
        var jump: String?
        @Option(name: .customShort("F"), help: ArgumentHelp("Per-user ssh configuration file.", valueName: "file"))
        var config: String?
        @Flag(name: .customLong("start-server"), help: "Start the installed agterm-server where agterm-linux is installed but not running.")
        var startServer = false
        @Option(name: .customLong("wait-terminal"),
                help: ArgumentHelp("Wait up to SECONDS for agterm-linux to answer instead of starting agterm-server.", valueName: "seconds"))
        var waitTerminal: Int?
        @Flag(name: .customLong("start"), help: "Start agterm-win where it is installed on a Windows host but not running.")
        var startTerminal = false

        func validate() throws {
            if let waitTerminal, waitTerminal < 1 { throw ValidationError("--wait-terminal takes a positive number of seconds") }
            if startServer, waitTerminal != nil { throw ValidationError("--start-server and --wait-terminal exclude each other") }
        }

        func run() throws {
            RemoteCommands.useConfigured()
            let connection = TerminfoInstall.Connection(destination: destination, port: port, identities: identity, jump: jump,
                                                        config: config)
            let starter = ServerStarter(
                capture: Server.capture,
                run: { argv in
                    switch try ForegroundSpawn.run(argv, input: .nothing, environment: ProcessInfo.processInfo.environment) {
                    case .exited(let code): code
                    case .signaled: 1
                    }
                },
                say: { print($0) },
                refuse: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) })
            let code = try starter.start(connection, shipped: try? ServerInstaller(effects: .live).releaseInfo().version,
                                         options: .init(startServer: startServer, waitTerminal: waitTerminal, startTerminal: startTerminal))
            if code != 0 { throw ExitCode(code) }
        }
    }
}

/// ServerInstaller runs `server install`'s steps over injectable effects, so tests drive every refusal and the
/// order of the ssh phases without ssh or the network. Refusals throw `SocketClientError`, which exits 1.
struct ServerInstaller {
    struct Effects {
        /// bundle is the app bundle holding this CLI, nil when it is not inside one.
        var bundle: () -> URL?
        /// capture runs ssh with stdin from /dev/null and returns its stdout.
        var capture: (_ argv: [String]) throws -> (outcome: ForegroundSpawn.Outcome, output: Data)
        /// run runs ssh with the given stdin and the terminal's stdout.
        var run: (_ argv: [String], _ input: ForegroundSpawn.Input) throws -> ForegroundSpawn.Outcome
        /// download fetches `url` into `file`, refusing more than `limit` bytes.
        var download: (_ url: URL, _ file: URL, _ limit: Int) throws -> Void
        var print: (String) -> Void

        static var live: Effects { Effects(
            bundle: {
                guard let client = Version.clientPath() else { return nil }
                let contents = URL(fileURLWithPath: client).deletingLastPathComponent().deletingLastPathComponent()
                return contents.lastPathComponent == "Contents" ? contents.deletingLastPathComponent() : nil
            },
            capture: { try ForegroundSpawn.capture($0, environment: ProcessInfo.processInfo.environment) },
            run: { try ForegroundSpawn.run($0, input: $1, environment: ProcessInfo.processInfo.environment) },
            download: { try ReleaseDownload.fetch($0, to: $1, limit: $2) },
            print: { Swift.print($0) }) }
    }

    let effects: Effects

    /// install returns 0 or 3 once the host's installer ran, and throws for every refusal and failure. A `source`
    /// tarball on this Mac replaces the download and must match the same checksum line.
    func install(_ connection: TerminfoInstall.Connection, source: String? = nil) throws -> Int32 {
        do {
            _ = try RemoteHostProbe.shellCommands(connection)
        } catch ServerInstall.Failure.sshOptionsForDefinedRemote(let name) {
            throw SocketClientError("'\(name)' is defined in \(RemoteCommands.fileName), which takes no ssh options")
        } catch {
            throw SocketClientError("destination must be a host, user@host or an ssh alias, not '\(connection.destination)'")
        }
        let release = try releaseInfo()

        let (target, shell) = try ServerProbe.target(connection) { argv in
            let answer = try spawn { try effects.capture(argv) }
            return (answer.outcome == .exited(0), answer.output)
        }
        let asset = ServerInstall.assetName(version: release.version, target: target)
        let expected: String
        do {
            expected = try ServerInstall.checksum(for: asset, in: release.checksums)
        } catch {
            throw SocketClientError("this app's \(ServerInstall.checksumFile) has no usable entry for \(asset): \(error)")
        }

        let directory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                    appropriateFor: FileManager.default.temporaryDirectory, create: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(asset)
        if let source {
            try snapshot(source, to: file)
        } else {
            let url = ServerInstall.downloadURL(version: release.version, target: target)
            do {
                try effects.download(url, file, ServerInstall.downloadLimit)
            } catch {
                throw SocketClientError("could not download \(url.absoluteString): \(error)")
            }
        }
        let actual = try sha256(of: file)
        guard actual == expected else {
            throw SocketClientError("\(asset) does not match the sha256 this app was built with; nothing was installed")
        }

        let unpack = try ServerInstall.unpackCommand(connection, target: target, shell: shell)
        let unpacked = try spawn { try effects.run(unpack, .file(file.path)) }
        guard unpacked == .exited(0) else { throw SocketClientError("unpacking on \(connection.destination) failed: \(unpacked)") }
        let installer = try ServerInstall.installerCommand(connection, target: target, shell: shell)
        let installed = try spawn { try effects.run(installer, .nothing) }
        let code = ServerInstall.exitCode(installed)
        switch code {
        case 0: effects.print("installed agterm-server \(release.version) on \(connection.destination)")
        case 3: effects.print("installed agterm-server \(release.version) on \(connection.destination); the agent hooks are incomplete")
        case 4: effects.print("installed agterm-server \(release.version) on \(connection.destination); it starts with the next start of the user manager")
        default: throw SocketClientError("the installer on \(connection.destination) failed: \(installed)")
        }
        return code
    }

    // the bytes are read through one checked descriptor and written to a private file, which alone is hashed and
    // streamed: a copy of the path would follow a symlink whose target can change between the hash and the unpack
    private func snapshot(_ source: String, to file: URL) throws {
        let data: Data
        switch BoundedFile.read(path: source, maxBytes: ServerInstall.downloadLimit) {
        case .success(let bytes): data = bytes
        case .failure(.tooLarge): throw SocketClientError("\(source) is larger than \(ServerInstall.downloadLimit) bytes")
        case .failure: throw SocketClientError("could not read \(source) as a regular file")
        }
        guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw SocketClientError("could not write \(file.path)")
        }
    }

    func releaseInfo() throws -> (version: String, checksums: String) {
        let refusal = "this agtermctl is not inside a release agterm.app; scripts/install-server.sh installs from a source tree"
        guard let bundle = effects.bundle(), let identity = AppIdentity.installed(bundleURL: bundle) else {
            throw SocketClientError(refusal)
        }
        let file = bundle.appendingPathComponent("Contents/Resources/\(ServerInstall.checksumFile)")
        guard let checksums = try? String(contentsOf: file, encoding: .utf8) else { throw SocketClientError(refusal) }
        return (identity.version, checksums)
    }

    private func spawn<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let failure as ForegroundSpawn.Failure {
            throw SocketClientError("could not start ssh: \(failure.operation) failed with \(String(cString: strerror(failure.errno)))")
        }
    }

    private func sha256(of file: URL) throws -> String {
        let data = try Data(contentsOf: file, options: .alwaysMapped)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// ReleaseDownload fetches one release asset into a private file, stopping at the size limit while it writes
/// and refusing a non-2xx answer or a redirect off HTTPS.
final class ReleaseDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Refused: Error, CustomStringConvertible {
        let description: String
    }

    private let handle: FileHandle
    private let limit: Int
    private let done = DispatchSemaphore(value: 0)
    // written on the session's delegate queue, read after `done` is signaled
    private var written = 0
    private(set) var failure: Error?

    init(handle: FileHandle, limit: Int) {
        self.handle = handle
        self.limit = limit
    }

    static func fetch(_ url: URL, to file: URL, limit: Int) throws {
        guard url.scheme == "https" else { throw Refused(description: "not an https URL") }
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Refused(description: "could not create \(file.path)")
        }
        let download = ReleaseDownload(handle: try FileHandle(forWritingTo: file), limit: limit)
        defer { try? download.handle.close() }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: .ephemeral, delegate: download, delegateQueue: queue)
        session.dataTask(with: url).resume()
        download.done.wait()
        session.finishTasksAndInvalidate()
        if let failure = download.failure { throw failure }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard request.url?.scheme == "https" else {
            failure = Refused(description: "redirected off https to \(request.url?.absoluteString ?? "nothing")")
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            failure = Refused(description: "the server answered \((response as? HTTPURLResponse)?.statusCode ?? 0)")
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        written += data.count
        guard written <= limit else {
            failure = Refused(description: "larger than \(limit) bytes")
            dataTask.cancel()
            return
        }
        do {
            try handle.write(contentsOf: data)
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if failure == nil, let error { failure = error }
        done.signal()
    }
}
#endif
