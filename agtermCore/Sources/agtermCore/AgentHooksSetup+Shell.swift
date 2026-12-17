import Foundation

/// The shell integration a Mac's installer sources from `~/.bashrc`: upstream's `shell/integration.sh` for Git Bash, and
/// its PowerShell twin for the Windows PowerShell and PowerShell 7 profiles, each in a block between upstream's markers.
extension AgentHooksSetup {
    public static let shellIntegrationScript = "agterm-shell-integration.ps1"
    public static let bashShimScript = "agterm-agent-status.sh"

    /// Shells says which startup files `install` may change. `documents` is the Documents known folder, which OneDrive can
    /// redirect, so the caller resolves it; nil leaves the PowerShell profiles alone.
    public struct Shells: Equatable, Sendable {
        public var documents: URL?
        public var gitBash: Bool
        public var powerShell7: Bool
        /// Windows PowerShell's execution policy runs a local unsigned profile, so `install` may create one
        public var windowsPowerShellRunsProfiles: Bool

        public init(documents: URL?, gitBash: Bool, powerShell7: Bool, windowsPowerShellRunsProfiles: Bool = false) {
            self.documents = documents
            self.gitBash = gitBash
            self.powerShell7 = powerShell7
            self.windowsPowerShellRunsProfiles = windowsPowerShellRunsProfiles
        }

        public static let none = Shells(documents: nil, gitBash: false, powerShell7: false)
    }

    /// runsProfiles says whether `Get-ExecutionPolicy`'s answer runs an unsigned local profile: Restricted, a client's
    /// default, and AllSigned would print an error at every start instead.
    public static func runsProfiles(executionPolicy: String?) -> Bool {
        ["remotesigned", "unrestricted", "bypass"].contains(executionPolicy?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "")
    }

    /// windowsPowerShellPolicy is Windows PowerShell's effective `Get-ExecutionPolicy`, nil when it fails or takes over
    /// `seconds`. The probe runs without the Process scope agterm was started with, so it reads the policy a
    /// PowerShell window opened later runs its profile under.
    public static func windowsPowerShellPolicy(seconds: Double = 10) -> String? {
        let environment = ProcessInfo.processInfo.environment
        let root = environment["SystemRoot"] ?? #"C:\Windows"#
        return output(of: root + #"\System32\WindowsPowerShell\v1.0\powershell.exe"#, arguments: ["-NoLogo", "-NoProfile", "-NonInteractive", "-Command", "Get-ExecutionPolicy"],
                      seconds: seconds, environment: policyProbeEnvironment(environment))
    }

    /// policyProbeEnvironment is `environment` without `PSExecutionPolicyPreference`, the Process scope a parent started
    /// with `-ExecutionPolicy` hands to its children: inherited, it made a Restricted machine read as Bypass, and a
    /// profile was written that every later Windows PowerShell window refused with an error.
    static func policyProbeEnvironment(_ environment: [String: String]) -> [String: String] {
        environment.filter { $0.key.caseInsensitiveCompare("PSExecutionPolicyPreference") != .orderedSame }
    }

    /// bashShim stands in for upstream's `agterm-agent-status.sh`, which integration.sh runs from the folder above it.
    public static func bashShim(folder: String) -> String {
        "#!/bin/sh\nexec " + command(folder: folder, script: "agterm-agent-status.ps1", arguments: "\"$@\"") + "\n"
    }

    public enum ProfileEdit: Equatable, Sendable {
        case append(Data)
        case present
        /// a signed profile stops running once changed
        case signed
        case unreadable
    }

    static let powerShellSource = #""$env:USERPROFILE\.config\agterm\agent-status\agterm-shell-integration.ps1""#

    /// powerShellProfile adds the block that dot-sources the integration unless its begin marker is there. The block is
    /// ASCII, so it joins UTF-8 with or without a BOM and an ANSI profile as bytes; only UTF-16LE, what Windows
    /// PowerShell's `>` writes, is re-encoded.
    public static func powerShellProfile(existing: Data) -> ProfileEdit {
        let bom: [UInt8] = [0xFF, 0xFE]
        let utf16 = existing.starts(with: bom)
        let text: String
        if utf16 {
            guard let decoded = String(data: existing.dropFirst(2), encoding: .utf16LittleEndian) else { return .unreadable }
            text = decoded
        } else {
            text = String(String.UnicodeScalarView(existing.map { Unicode.Scalar($0) }))
        }
        if text.contains(AgentHooksInstall.rcMarkerBegin) { return .present }
        if text.contains("# SIG # Begin signature block") { return .signed }
        let newline = text.isEmpty || text.contains("\r\n") ? "\r\n" : "\n"
        let block = [AgentHooksInstall.rcMarkerBegin, "if (Test-Path \(powerShellSource)) { . \(powerShellSource) }",
                     AgentHooksInstall.rcMarkerEnd].joined(separator: newline) + newline
        // one blank line before the block, as appendShellRC leaves
        var prefix = text
        if !prefix.isEmpty {
            if prefix.unicodeScalars.last != "\n" { prefix += newline }
            prefix += newline
        }
        let result = prefix + block
        if utf16 { return .append(Data(bom + result.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })) }
        return .append(Data(result.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }))
    }

    /// shellIntegration copies integration.sh from `shellSource` with the shim it runs, then adds the integration to
    /// `~/.bashrc` where it exists or Git Bash is installed, to Windows PowerShell's profile where it has one or its
    /// execution policy runs one, and to PowerShell 7's where it has one or PowerShell 7 is installed.
    static func shellIntegration(home: URL, target: URL, shellSource: URL, shells: Shells, complete: inout Bool) -> [String] {
        var lines: [String] = []
        let fileManager = FileManager.default
        let folder = target.path.replacingOccurrences(of: "\\", with: "/")
        let bashrc = home.appendingPathComponent(".bashrc")
        do {
            let script = try String(contentsOf: shellSource.appendingPathComponent("integration.sh"), encoding: .utf8)
            let shell = target.appendingPathComponent("shell")
            try fileManager.createDirectory(at: shell, withIntermediateDirectories: true)
            // a CRLF checkout's carriage returns would reach bash as part of each command
            try script.replacingOccurrences(of: "\r\n", with: "\n")
                .writeAtomically(to: shell.appendingPathComponent("integration.sh"))
            try bashShim(folder: folder).writeAtomically(to: target.appendingPathComponent(bashShimScript))
            if !shells.gitBash, !fileManager.fileExists(atPath: bashrc.path) {
                lines.append("Git Bash: not installed (no \(bashrc.path)).")
            } else if let existing = fileManager.fileExists(atPath: bashrc.path) ? (try? String(contentsOf: bashrc, encoding: .utf8)) : "" {
                let merged = AgentHooksInstall.appendShellRC(existing: existing, scriptDir: folder)
                lines.append(writeShellFile(merged.changed ? Data(merged.contents.utf8) : nil, to: bashrc, name: "Git Bash", complete: &complete))
            } else {
                complete = false
                lines.append("Git Bash: \(bashrc.path) is unreadable, left alone.")
            }
        } catch {
            complete = false
            lines.append("Git Bash: could not install shell/integration.sh from \(shellSource.path): \(error.localizedDescription)")
        }
        guard let documents = shells.documents else {
            lines.append("PowerShell: the Documents folder is unknown, profiles left alone.")
            return lines
        }
        for (name, subfolder) in [("Windows PowerShell", "WindowsPowerShell"), ("PowerShell 7", "PowerShell")] {
            let profileFolder = documents.appendingPathComponent(subfolder)
            let profile = profileFolder.appendingPathComponent("Microsoft.PowerShell_profile.ps1")
            let hasProfile = fileManager.fileExists(atPath: profile.path)
            let runsProfiles = hasProfile || fileManager.fileExists(atPath: profileFolder.appendingPathComponent("profile.ps1").path)
            let creates = subfolder == "PowerShell" ? shells.powerShell7 || fileManager.fileExists(atPath: profileFolder.path)
                : shells.windowsPowerShellRunsProfiles
            guard runsProfiles || creates else {
                lines.append("\(name): no profile (\(profile.path)), left alone.")
                continue
            }
            guard let existing = hasProfile ? (try? Data(contentsOf: profile)) : Data() else {
                complete = false
                lines.append("\(name): \(profile.path) is unreadable, left alone.")
                continue
            }
            switch powerShellProfile(existing: existing) {
            case .append(let contents):
                lines.append(writeShellFile(contents, to: profile, name: name, complete: &complete))
            case .present:
                lines.append(writeShellFile(nil, to: profile, name: name, complete: &complete))
            case .signed:
                lines.append("\(name): \(profile.path) is signed, left alone.")
            case .unreadable:
                complete = false
                lines.append("\(name): \(profile.path) is unreadable, left alone.")
            }
        }
        return lines
    }

    // nil contents: the block is already there
    private static func writeShellFile(_ contents: Data?, to url: URL, name: String, complete: inout Bool) -> String {
        guard let contents else { return "\(name): shell integration already in \(url.path)." }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.writeAtomically(to: url)
            return "\(name): shell integration added to \(url.path)."
        } catch {
            complete = false
            return "\(name): could not write \(url.path): \(error.localizedDescription)"
        }
    }
}
