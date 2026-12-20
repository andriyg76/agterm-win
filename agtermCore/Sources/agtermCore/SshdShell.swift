import Foundation
#if os(Windows)
import WinSDK
#endif

/// SshdShell is what Win32-OpenSSH runs a client's commands with. A phone or a Mac runs `/bin/sh -c …` and `zmx attach`
/// on every channel, which only agterm-sh turns into Windows commands, so with any other `DefaultShell` they connect and
/// list no sessions (#758). `DefaultShellCommandOption` must stay `-c`: more words make every channel an empty cmd.
public enum SshdShell {
    public struct Problem: Equatable, Sendable {
        /// summary fits a dialog's caption.
        public let summary: String
        /// fix is the PowerShell that sets it right, to run as an administrator; nothing else, so it can be pasted.
        /// Empty when no agterm-sh.exe was found to name: a guessed path would stop every ssh login to the PC.
        public let fix: String
        public var text: String {
            summary + (fix.isEmpty ? " An administrator must set sshd's DefaultShell to agterm-sh.exe from agterm's folder."
                : " In an administrator PowerShell run: " + fix)
        }
    }

    /// problem judges sshd's two registry values; `agtermSh` is the agterm-sh.exe to name in the fix, when known, and
    /// `exists` says whether the configured shell is on disk: sshd refuses every login when it is not.
    public static func problem(defaultShell: String?, commandOption: String?, agtermSh: String?,
                               exists: (String) -> Bool = { _ in true }) -> Problem? {
        let shell = defaultShell?.trimmingCharacters(in: .whitespaces) ?? ""
        let name = shell.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map { $0.lowercased() } ?? ""
        let option = commandOption?.trimmingCharacters(in: .whitespaces) ?? ""
        let missing = shell.contains(where: { $0 == "\\" || $0 == "/" }) && !exists(shell)
        let shellRight = (name == "agterm-sh.exe" || name == "agterm-sh") && !missing
        let optionRight = option.isEmpty || option == "-c"
        if shellRight && optionRight { return nil }
        var fixes: [String] = []
        if !shellRight {
            guard let agtermSh else { return Problem(summary: summary(shellRight: false, shell: shell, option: option, missing: missing), fix: "") }
            let path = "'\(agtermSh.replacingOccurrences(of: "'", with: "''"))'"
            fixes.append("New-ItemProperty HKLM:\\SOFTWARE\\OpenSSH -Name DefaultShell -Value \(path) -PropertyType String -Force")
        }
        if !optionRight {
            fixes.append("New-ItemProperty HKLM:\\SOFTWARE\\OpenSSH -Name DefaultShellCommandOption -Value '-c' -PropertyType String -Force")
        }
        return Problem(summary: summary(shellRight: shellRight, shell: shell, option: option, missing: missing),
                       fix: fixes.joined(separator: "; "))
    }

    private static func summary(shellRight: Bool, shell: String, option: String, missing: Bool) -> String {
        if missing { return "sshd's DefaultShell here is \(shell), which does not exist, so every ssh login to this PC fails." }
        return shellRight
            ? "sshd's DefaultShellCommandOption here is \(option), not -c, so a phone or Mac connects but lists no sessions."
            : "sshd here runs commands with \(shell.isEmpty ? "cmd.exe" : shell), not agterm-sh.exe, so a phone or Mac connects but lists no sessions."
    }

    /// remoteShell names the Windows shell that printed `output` refusing a POSIX command line, nil for anything else:
    /// what `server probe` meets on a Windows host whose sshd does not run agterm-sh.
    public static func remoteShell(refusing output: String) -> String? {
        if output.contains("is not recognized as an internal or external command") { return "cmd.exe" }
        if output.contains("is not recognized as the name of a cmdlet") || output.contains("is not recognized as a name of a cmdlet") {
            return "PowerShell"
        }
        return nil
    }

    /// current is this host's problem: nil off Windows, and on Windows nil while sshd is set up for phones and Macs.
    /// The fix names `agtermSh`, by default the first agterm-sh.exe found: beside this executable (agterm-win), then
    /// agterm-server's install, whose `.local\bin` holds agtermctl but not the shim, then agterm-win's default install.
    public static func current(agtermSh named: String? = nil) -> Problem? {
        #if os(Windows)
        let agtermSh = named ?? installedAgtermSh()
        return problem(defaultShell: registry("DefaultShell"), commandOption: registry("DefaultShellCommandOption"), agtermSh: agtermSh,
                       exists: { FileManager.default.fileExists(atPath: $0) })
        #else
        return nil
        #endif
    }

    /// installedAgtermSh is the first agterm-sh.exe found in that order, skipping a versioned WindowsApps folder: a path
    /// sshd keeps must outlive the next update.
    public static func installedAgtermSh() -> String? {
        #if os(Windows)
        let environment = ProcessInfo.processInfo.environment
        return [Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().path,
                environment["USERPROFILE"].map { $0 + #"\.local\lib\agterm-server"# },
                environment["LOCALAPPDATA"].map { $0 + #"\Programs\agterm"# }]
            .compactMap { $0.map { $0.replacingOccurrences(of: "/", with: "\\") + #"\agterm-sh.exe"# } }
            .first { !$0.lowercased().contains(#"\windowsapps\"#) && FileManager.default.fileExists(atPath: $0) }
        #else
        return nil
        #endif
    }

    #if os(Windows)
    static func registry(_ value: String) -> String? {
        var units = [UInt16](repeating: 0, count: 1024)
        var size = DWORD(units.count * 2)
        let machine = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0002)))  // HKEY_LOCAL_MACHINE
        let read = RegGetValueW(machine, Array(#"SOFTWARE\OpenSSH"#.utf16) + [0], Array(value.utf16) + [0],
                                DWORD(RRF_RT_REG_SZ), nil, &units, &size) == 0
        return read ? String(decoding: units.prefix { $0 != 0 }, as: UTF16.self) : nil
    }
    #endif
}
