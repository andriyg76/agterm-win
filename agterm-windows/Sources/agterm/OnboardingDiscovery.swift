import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// OnboardingDiscovery finds what the onboarding's places step lists, off the UI thread and within a time limit: WSL
/// distributions and which of them run, Docker's containers, and the hosts of the user's ssh config. It wakes no stopped
/// distribution and contacts no host.
enum OnboardingDiscovery {
    struct Found {
        var distributions: [String]
        var running: Set<String>
        var serverVersions: [String: String]
        var docker: OnboardingPlaces.Docker
        var sshHosts: [String]
    }

    static let dockerTimeout = 8.0

    /// find is everything but Docker's containers, which `docker()` finds within its own longer limit while the step shows.
    nonisolated static func find(conf: RemotesConf) -> Found {
        let running = runningDistributions()
        return Found(distributions: WSLRegistry.distributionNames(), running: running, serverVersions: serverVersions(running, conf: conf),
                     docker: hasDocker ? .looking : .absent, sshHosts: sshHosts())
    }

    nonisolated static var hasDocker: Bool { dockerPath != nil }

    nonisolated private static var dockerPath: String? {
        var buffer = [UInt16](repeating: 0, count: Int(MAX_PATH) * 2)
        guard SearchPathW(nil, Array("docker.exe".utf16) + [0], nil, DWORD(buffer.count), &buffer, nil) > 0 else { return nil }
        return String(decodingCString: buffer, as: UTF16.self)
    }

    /// serverVersions asks each running distribution with a remotes.conf record for its agterm-server's version, the way
    /// `server install` does; a stopped one is never asked, since asking would start it.
    nonisolated static func serverVersions(_ running: Set<String>, conf: RemotesConf) -> [String: String] {
        let records = running.compactMap { name in conf.records.first { $0.kind == .wsl && $0.target == name && $0.on == nil }.map { (name, $0.name) } }
        let found = Output()
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: records.count) { index in
            let (name, record) = records[index]
            guard let argv = try? RemoteSession.controlCommand(host: record, arguments: ["version"], remotes: .current),
                  let ran = bounded(argv.map(WindowsCommandLine.quoted).joined(separator: " "), timeout: 4), ran.code == 0,
                  let version = ServerInstall.installedVersion(versionReply: ran.output) else { return }
            lock.lock()
            found.versions[name] = version
            lock.unlock()
        }
        return found.versions
    }

    /// runningDistributions asks LxssManager, which starts nothing, for the distributions running now.
    nonisolated static func runningDistributions() -> Set<String> {
        guard let ran = bounded("wsl.exe --list --running --quiet", timeout: 5), ran.code == 0 else { return [] }
        // wsl.exe writes UTF-16LE
        let text = String(decoding: ran.output.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }, as: UTF16.self)
        return Set(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces.union(.controlCharacters)) }
            .filter { !$0.isEmpty })
    }

    nonisolated static func docker() -> OnboardingPlaces.Docker {
        guard let path = dockerPath else { return .absent }
        let docker = RemoteHost.commandLine([path])
        guard let version = bounded(docker + " version --format {{.Server.Os}}", timeout: dockerTimeout) else { return .timedOut }
        guard version.code == 0 else { return .notRunning }
        if String(decoding: version.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "windows" {
            return .windowsContainers
        }
        guard let listed = bounded(docker + " ps --format \"" + OnboardingPlaces.dockerFormat.replacingOccurrences(of: "\t", with: "\\t") + "\"",
                                   timeout: dockerTimeout) else { return .timedOut }
        guard listed.code == 0 else { return .notRunning }
        return .containers(OnboardingPlaces.containers(fromPS: String(decoding: listed.output, as: UTF8.self)))
    }

    /// sshHosts reads the user's ssh config, then the system's, as OpenSSH reads them.
    nonisolated static func sshHosts() -> [String] {
        let environment = ProcessInfo.processInfo.environment
        // a welcome case reads a fixture profile's config alone
        let fixture = TestHooks.enabled(.welcome) ? environment["AGTERM_WIN_TEST_SSH_HOME"] : nil
        let home = fixture ?? environment["USERPROFILE"] ?? NSHomeDirectory()
        let user = home + #"\.ssh"#
        let system = (environment["ProgramData"] ?? #"C:\ProgramData"#) + #"\ssh"#
        var hosts: [String] = []
        for (base, file) in [(user, user + #"\config"#)] + (fixture == nil ? [(system, system + #"\ssh_config"#)] : []) {
            guard let text = read(file) else { continue }
            for host in SshConfigHosts.hosts(text, base: base, read: read, expand: { expand($0, home: home) }) where !hosts.contains(host) {
                hosts.append(host)
            }
        }
        return hosts
    }

    nonisolated private static func read(_ path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// expand turns an `Include` path into its files: `~` is the profile folder, and `*` or `?` in the last part matches
    /// that folder's files, in name order.
    nonisolated private static func expand(_ path: String, home: String) -> [String] {
        var path = path.replacingOccurrences(of: "/", with: #"\"#)
        if path.hasPrefix("~") { path = home + path.dropFirst() }
        guard path.contains(where: { $0 == "*" || $0 == "?" }) else { return [path] }
        let folder = path.split(separator: #"\"#, omittingEmptySubsequences: false).dropLast().joined(separator: #"\"#)
        var found = WIN32_FIND_DATAW()
        let search = FindFirstFileW(Array(path.utf16) + [0], &found)
        guard search != INVALID_HANDLE_VALUE else { return [] }
        defer { FindClose(search) }
        var names: [String] = []
        repeat {
            guard found.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) == 0 else { continue }
            let name = withUnsafeBytes(of: found.cFileName) { String(decodingCString: $0.bindMemory(to: UInt16.self).baseAddress!, as: UTF16.self) }
            names.append(folder + #"\"# + name)
        } while FindNextFileW(search, &found)
        return names.sorted()
    }

    private final class Output: @unchecked Sendable {
        var data = Data()
        var versions: [String: String] = [:]
    }

    /// bounded runs `commandLine` hidden and returns its exit code and output, nil when it did not end within `timeout`
    /// seconds, which then ends it.
    nonisolated static func bounded(_ commandLine: String, timeout: Double) -> (code: Int32, output: Data)? {
        guard let process = try? HiddenProcess(commandLine: commandLine, captureErrors: false, endsWithApp: true) else {
            return (-1, Data())
        }
        process.closeInput()
        let output = Output(), done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            output.data = process.readToEnd()
            done.signal()
        }
        guard process.waitUntilExit(timeout: timeout) else {
            process.terminate()
            _ = done.wait(timeout: .now() + 1)
            return nil
        }
        _ = done.wait(timeout: .now() + 1)
        return (process.terminationStatus, output.data)
    }
}
