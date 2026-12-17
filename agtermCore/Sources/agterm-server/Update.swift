import AgtermServerKit
import ArgumentParser
import Foundation
import agtermCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

struct Update: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Update this agterm-server to agterm-win's latest release.",
        discussion: """
        Reads agterm-win's latest release on GitHub, downloads this host's archive with curl (wget on a Linux host without \
        curl), checks it against the release's agterm-server.sha256 and installs it as `agtermctl server install` does; \
        live sessions keep running. On Windows the install runs in the background and logs to the state directory. \
        Exits 0 when updated, started updating or already up to date, 3 when installed but the agent hooks are \
        incomplete, 4 when installed but not started, 1 on failure.
        """)

    @Flag(name: .long, help: "Report the installed and the latest version and change nothing.")
    var check = false
}

/// SelfUpdater runs `Update`; ServerSelfUpdate decides, this downloads and installs.
enum SelfUpdater {
    #if os(Windows)
    private static let platform = ServerSelfUpdate.Platform.windows
    private static let system32 = (ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#) + #"\System32\"#
    #else
    private static let platform = ServerSelfUpdate.Platform.linux
    #endif
    #if arch(arm64)
    private static let architecture = "aarch64"
    #else
    private static let architecture = "x86_64"
    #endif

    static func run(check: Bool, executableDirectory: String) -> Int32 {
        let installed = ServerVersion.current
        let channel = try? String(contentsOfFile: (executableDirectory as NSString).appendingPathComponent("channel"), encoding: .utf8)
        if let refusal = ServerSelfUpdate.refusal(installed: installed, channel: channel) { return fail(refusal) }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-server-update-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        } catch {
            return fail("could not create \(work.path): \(error)")
        }
        defer { try? FileManager.default.removeItem(at: work) }

        let feed = work.appendingPathComponent("release.json")
        if let error = download(ReleaseFeed.agtermWin, to: feed.path, json: true) { return fail(error) }
        guard let data = try? Data(contentsOf: feed), let release = ReleaseFeed.Release.parse(data) else {
            return fail("\(ReleaseFeed.agtermWin.absoluteString) did not answer with a release")
        }
        switch ServerSelfUpdate.plan(installed: installed, release: release, platform: platform, architecture: architecture) {
        case .refuse(let reason):
            return fail(reason)
        case .upToDate(let installed, let latest):
            say("agterm-server \(installed) is up to date; the latest release ships \(latest)")
            return 0
        case .update(let installed, let latest, let asset, let archiveURL, let checksumsURL):
            if check {
                say("agterm-server \(latest) is available; this is \(installed). Run `agterm-server update` to install it")
                return 0
            }
            if let misplaced = misplaced(executableDirectory) { return fail(misplaced) }
            let checksums = work.appendingPathComponent(ServerInstall.checksumFile)
            let archive = work.appendingPathComponent(asset)
            say("downloading \(archiveURL.absoluteString)")
            if let error = download(checksumsURL, to: checksums.path, json: false) ?? download(archiveURL, to: archive.path, json: false) {
                return fail(error)
            }
            do {
                let expected = try ServerInstall.checksum(for: asset, in: String(contentsOf: checksums, encoding: .utf8))
                guard try ReleaseFeed.sha256(Data(contentsOf: archive, options: .alwaysMapped)) == expected else {
                    return fail("\(asset) does not match the release's \(ServerInstall.checksumFile); nothing was installed")
                }
            } catch {
                return fail("could not check \(asset): \(error)")
            }
            return install(archive: archive.path, version: latest)
        }
    }

    // MARK: platform steps

    #if os(Windows)
    private static func layout() -> ServerWindowsInstall.Layout? {
        ServerWindowsInstall.home(ProcessInfo.processInfo.environment).map(ServerWindowsInstall.Layout.init(profile:))
    }

    private static func misplaced(_ directory: String) -> String? {
        guard let layout = layout() else { return "USERPROFILE is not set" }
        guard ServerWindowsInstall.windowsPath(directory).lowercased() != layout.lib.lowercased() else { return nil }
        return "update replaces the install in \(layout.lib); this agterm-server runs from \(ServerWindowsInstall.windowsPath(directory))"
    }

    /// install unpacks beside the live directory and leaves the rest to the new executable's `install`, started detached:
    /// it stops every process of the installed image, this one included.
    private static func install(archive: String, version: String) -> Int32 {
        guard let layout = layout() else { return fail("USERPROFILE is not set") }
        let unpack = layout.lib + ".new"
        try? FileManager.default.removeItem(atPath: unpack)
        do {
            try FileManager.default.createDirectory(atPath: unpack, withIntermediateDirectories: true)
        } catch {
            return fail("could not create \(unpack): \(error)")
        }
        let unpacked = run(system32 + "tar.exe", ["-xf", archive, "-C", unpack])
        guard unpacked.status == 0 else { return fail("unpacking \(archive) failed: \(unpacked.errors)") }
        let log = layout.state + #"\agterm-server-update.log"#
        guard WindowsInstaller.spawnDetached([unpack + #"\agterm-server.exe"#, "install"], log: log) != nil else {
            return fail("could not start the install from \(unpack)")
        }
        say("installing agterm-server \(version) in the background: it stops this server and starts the new one; "
            + "live sessions keep running. Its log is \(log)")
        return 0
    }
    #else
    private static func misplaced(_ directory: String) -> String? {
        // $HOME, as the unpack and install.sh read it; Foundation's home comes from the user database
        let home = ProcessInfo.processInfo.environment["HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        let lib = (home as NSString).appendingPathComponent(".local/lib/agterm-server")
        guard (lib as NSString).resolvingSymlinksInPath != (directory as NSString).resolvingSymlinksInPath else { return nil }
        return "update replaces the install in \(lib); this agterm-server runs from \(directory)"
    }

    /// install swaps the archive in as `agtermctl server install` does, then becomes its install.sh, which restarts the
    /// server and exits as `server install` does: without systemd it stops every process of the installed image, and this
    /// one would be among them.
    private static func install(archive: String, version: String) -> Int32 {
        let unpacked = spawn(["/bin/sh", "-c", ServerInstall.unpackScript], input: archive)
        guard unpacked == 0 else { return fail("unpacking \(archive) failed with exit \(unpacked)") }
        // the exec skips run's cleanup of the download directory
        try? FileManager.default.removeItem(atPath: (archive as NSString).deletingLastPathComponent)
        say("installing agterm-server \(version)")
        let words = ["/bin/sh", "-c", ServerInstall.installerCommand]
        let arguments = words.map { strdup($0) } + [nil]
        execv("/bin/sh", arguments)
        return fail("could not run install.sh: \(String(cString: strerror(errno)))")
    }
    #endif

    // MARK: helpers

    /// download fetches `url` over HTTPS only, returning why it failed.
    private static func download(_ url: URL, to file: String, json: Bool) -> String? {
        let limit = String(ServerInstall.downloadLimit)
        let accept = "Accept: application/vnd.github+json"
        #if os(Windows)
        let attempt = run(system32 + "curl.exe", ["--fail", "--silent", "--show-error", "--location", "--proto", "=https", "--proto-redir",
                                             "=https", "--max-filesize", limit, "--output", file] + (json ? ["--header", accept] : [])
                      + [url.absoluteString])
        guard attempt.status != 0 else { return nil }
        let reason = attempt.errors.isEmpty ? "exit \(attempt.status)" : attempt.errors
        return "could not download \(url.absoluteString): \(reason)"
        #else
        let status: Int32
        if let curl = executable("curl") {
            status = spawn([curl, "--fail", "--silent", "--show-error", "--location", "--proto", "=https", "--proto-redir", "=https",
                            "--max-filesize", limit, "--output", file] + (json ? ["--header", accept] : []) + [url.absoluteString])
        } else if let wget = executable("wget") {
            status = spawn([wget, "--quiet", "--https-only", "--output-document", file] + (json ? ["--header", accept] : [])
                           + [url.absoluteString])
        } else {
            return "neither curl nor wget is installed to download \(url.absoluteString) with"
        }
        return status == 0 ? nil : "could not download \(url.absoluteString) (exit \(status))"
        #endif
    }

    #if os(Windows)
    /// run waits for `path` and returns its stderr.
    private static func run(_ path: String, _ arguments: [String]) -> (status: Int32, errors: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        do { try process.run() } catch { return (-1, "\(error)") }
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    #else
    private static func executable(_ name: String) -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/local/bin:/usr/bin:/bin"
        return path.split(separator: ":").map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// spawn runs `argv` on this process's stdout and stderr, stdin from `input` or /dev/null, and returns its exit
    /// status (128 + the signal that ended it, -1 when it did not start). Foundation's Process on Linux missed a child's
    /// exit and waited forever.
    private static func spawn(_ argv: [String], input: String? = nil) -> Int32 {
        var actions = posix_spawn_file_actions_t()
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, input ?? "/dev/null", O_RDONLY, 0)
        let arguments = argv.map { strdup($0) } + [nil]
        // the musl SDK's `environ` is not concurrency-safe, so the environment is copied from ProcessInfo
        let environment = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (arguments + environment).forEach { free($0) } }
        var pid = pid_t()
        guard posix_spawn(&pid, argv[0], &actions, nil, arguments, environment) == 0 else { return -1 }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 {
            guard errno == EINTR else { return -1 }
        }
        return status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
    }
    #endif

    private static func say(_ line: String) {
        // unbuffered, so it lands before install.sh's own output on the same stream
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    private static func fail(_ reason: String) -> Int32 {
        FileHandle.standardError.write(Data("agterm-server update: \(reason)\n".utf8))
        return 1
    }
}
