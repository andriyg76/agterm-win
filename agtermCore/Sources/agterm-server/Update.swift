#if os(Windows) || os(Linux)
import AgtermServerKit
import ArgumentParser
import Foundation
import agtermCore

struct Update: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Update this agterm-server to the latest agterm-win release (#609).",
        discussion: """
        Reads the latest release, downloads this host's archive and agterm-server.sha256 with curl (wget on a Linux host \
        without curl; both honor HTTPS_PROXY), refuses a digest mismatch, and installs it as `agtermctl server install` does. \
        Live sessions keep running. On Windows the install runs detached and logs to agterm-server-update.log in the \
        state directory. Exits 0 when up to date or updated, 1 on failure or refusal.
        """)

    @Flag(name: .long, help: "Report the installed and the latest version and change nothing.")
    var check = false
}

/// ServerUpdater runs `Update`: the decision is `ServerUpdate`'s, this is the download and the hand-off to the installer.
enum ServerUpdater {
    static func run(_ command: Update, executableDirectory directory: String) -> Int32 {
        let environment = ProcessInfo.processInfo.environment
        guard let installed = installedLocation(environment) else { return fail("HOME or USERPROFILE is not set") }
        let channel = try? String(contentsOfFile: (directory as NSString).appendingPathComponent("channel"), encoding: .utf8)
        let work: URL
        do {
            work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                               appropriateFor: FileManager.default.temporaryDirectory, create: true)
        } catch {
            return fail("no temporary folder: \(error)")
        }
        defer { try? FileManager.default.removeItem(at: work) }
        let feed = work.appendingPathComponent("release.json")
        guard download(ReleaseFeed.feed, to: feed), let data = FileManager.default.contents(atPath: feed.path),
              let release = ReleaseFeed.Release.parse(data) else {
            return fail("could not read \(ReleaseFeed.feed.absoluteString)")
        }
        switch ServerUpdate.decide(installed: ServerVersion.current, release: release.version, channel: channel) {
        case .refused(let reason):
            return fail(reason)
        case .upToDate(let have, let latest):
            say("agterm-server \(have) is up to date (latest \(latest))")
            return 0
        case .update(let have, let latest) where command.check:
            say("agterm-server \(have) is installed; \(latest) is available. Run `agterm-server update` to install it.")
            return 0
        case .update(let have, let latest):
            guard samePath(directory, installed) else {
                return fail("this agterm-server runs from \(directory), not \(installed); update the installed copy")
            }
            say("updating agterm-server \(have) to \(latest)")
            return install(release: release, version: latest, work: work, environment: environment)
        }
    }

    private static func install(release: ReleaseFeed.Release, version: String, work: URL, environment: [String: String]) -> Int32 {
        let asset = ServerUpdate.assetName(serverVersion: version, platform: platform, architecture: architecture)
        guard let assetURL = release.assets[asset], let sumsURL = release.assets[ServerInstall.checksumFile] else {
            return fail("release \(release.version) has no \(asset) or \(ServerInstall.checksumFile)")
        }
        let archive = work.appendingPathComponent(asset), sums = work.appendingPathComponent(ServerInstall.checksumFile)
        guard download(assetURL, to: archive), download(sumsURL, to: sums) else { return fail("could not download \(asset)") }
        let expected: String
        do {
            expected = try ServerInstall.checksum(for: asset, in: (try? String(contentsOf: sums, encoding: .utf8)) ?? "")
        } catch {
            return fail("\(ServerInstall.checksumFile) has no usable entry for \(asset): \(error)")
        }
        guard let actual = digest(archive), ReleaseFeed.checksumMatches(expected, digest: actual) else {
            return fail("\(asset) does not match \(ServerInstall.checksumFile); nothing was installed")
        }
        return handOff(archive, environment: environment)
    }

    #if os(Windows)
    private static let platform = ServerUpdate.Platform.windows

    private static func installedLocation(_ environment: [String: String]) -> String? {
        ServerWindowsInstall.home(environment).map { ServerWindowsInstall.Layout(profile: $0).lib }
    }

    private static func download(_ url: URL, to file: URL) -> Bool {
        execute(system32 + "curl.exe", ["-fsSL", "--retry", "2", "-o", file.path, url.absoluteString]).status == 0
    }

    private static func digest(_ file: URL) -> String? {
        let result = execute(system32 + "certutil.exe", ["-hashfile", file.path, "SHA256"])
        guard result.status == 0 else { return nil }
        // the digest is the line of hex between certutil's header and its footer
        return result.output.split(whereSeparator: \.isNewline).map { $0.replacingOccurrences(of: " ", with: "") }
            .first { $0.count == 64 && $0.allSatisfy(\.isHexDigit) }
    }

    /// handOff unpacks where `install` expects and runs it detached: it stops this server, whose pane may be running us.
    private static func handOff(_ archive: URL, environment: [String: String]) -> Int32 {
        guard let home = ServerWindowsInstall.home(environment) else { return fail("USERPROFILE is not set") }
        let layout = ServerWindowsInstall.Layout(profile: home)
        let unpacked = layout.lib + ".new"
        try? FileManager.default.removeItem(atPath: unpacked)
        do { try FileManager.default.createDirectory(atPath: unpacked, withIntermediateDirectories: true) } catch {
            return fail("could not create \(unpacked): \(error)")
        }
        let tar = execute(system32 + "tar.exe", ["-xf", archive.path, "-C", unpacked])
        guard tar.status == 0 else { return fail("could not unpack \(archive.lastPathComponent): \(tar.output)") }
        try? FileManager.default.createDirectory(atPath: layout.state, withIntermediateDirectories: true)
        let log = layout.state + #"\agterm-server-update.log"#
        guard WindowsInstaller.spawnDetached(line: "\"\(unpacked)\\agterm-server.exe\" install", log: log) != nil else {
            return fail("could not start the installer in \(unpacked)")
        }
        say("installing in the background; its output goes to \(log). Check with `agterm-server --version` in a minute.")
        return 0
    }

    private static let system32 = (ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#) + #"\System32\"#
    #else
    private static let platform = ServerUpdate.Platform.linux

    private static func installedLocation(_ environment: [String: String]) -> String? {
        environment["HOME"].flatMap { $0.isEmpty ? nil : $0 + "/.local/lib/agterm-server" }
    }

    private static func download(_ url: URL, to file: URL) -> Bool {
        if execute("/usr/bin/env", ["curl", "-fsSL", "--retry", "2", "-o", file.path, url.absoluteString]).status == 0 { return true }
        return execute("/usr/bin/env", ["wget", "-q", "-O", file.path, url.absoluteString]).status == 0
    }

    private static func digest(_ file: URL) -> String? {
        let result = execute("/usr/bin/env", ["sha256sum", file.path])
        return result.status == 0 ? result.output.split(whereSeparator: \.isWhitespace).first.map(String.init) : nil
    }

    /// handOff swaps the archive in as `agtermctl server install` does over ssh and becomes its install.sh, which restarts
    /// the server (zmx daemons, and with them the sessions, outlive it). Without systemd install.sh stops every process running
    /// a binary of the old install, which this one still is until the exec; its exit status is install.sh's.
    private static func handOff(_ archive: URL, environment: [String: String]) -> Int32 {
        let unpack = execute("/bin/sh", ["-c", "{ " + ServerInstall.unpackScript + "; } < \"$1\"", "sh", archive.path])
        guard unpack.status == 0 else { return fail("could not unpack \(archive.lastPathComponent): \(unpack.output)") }
        // the exec skips run's cleanup
        try? FileManager.default.removeItem(at: archive.deletingLastPathComponent())
        stopDetachedServer(lib: (environment["HOME"] ?? "") + "/.local/lib/agterm-server")
        let script = (environment["HOME"] ?? "") + "/.local/lib/agterm-server/install.sh"
        let argv = ["/usr/bin/env", "bash", script]
        var pointers = argv.map { strdup($0) } + [nil]
        execv(argv[0], &pointers)
        return fail("could not run \(script): \(String(cString: strerror(errno)))")
    }

    /// stopDetachedServer stops a server started without systemd and waits until it is gone: a release's install.sh starts
    /// the new one as soon as the old stops answering, and one still exiting holds the state folder, so the new one exits.
    /// Under systemd install.sh restarts the unit itself.
    private static func stopDetachedServer(lib: String) {
        guard (try? String(contentsOfFile: "/proc/1/comm", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) != "systemd",
              let entries = try? FileManager.default.contentsOfDirectory(atPath: "/proc") else { return }
        let me = getpid()
        let servers = entries.compactMap(Int32.init).filter { pid in
            guard pid != me, let exe = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe") else { return false }
            return exe.hasPrefix(lib) && (exe as NSString).lastPathComponent.hasPrefix("agterm-server")
        }
        servers.forEach { kill($0, SIGTERM) }
        // a zombie has closed its files, so it no longer holds the folder
        func running(_ pid: Int32) -> Bool {
            guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
                  let close = stat.lastIndex(of: ")") else { return false }
            return !stat[stat.index(after: close)...].hasPrefix(" Z")
        }
        for _ in 0..<50 where servers.contains(where: running) { usleep(200_000) }
    }
    #endif

    #if arch(arm64)
    private static let architecture = "aarch64"
    #else
    private static let architecture = "x86_64"
    #endif

    private static func samePath(_ left: String, _ right: String) -> Bool {
        func normal(_ path: String) -> String {
            var text = path.replacingOccurrences(of: "\\", with: "/")
            while text.hasSuffix("/") { text.removeLast() }
            #if os(Windows)
            return text.lowercased()
            #else
            // the running binary's folder comes through realpath, so a symlink in HOME must resolve on both sides
            return URL(fileURLWithPath: text).resolvingSymlinksInPath().path
            #endif
        }
        return normal(left) == normal(right)
    }

    private static func execute(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private static func say(_ line: String) {
        print(line)
        fflush(nil)
    }

    private static func fail(_ reason: String) -> Int32 {
        say("agterm-server update: \(reason)")
        return 1
    }
}
#endif
