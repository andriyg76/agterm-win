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
        public let fix: String
        public var text: String { summary + " In an administrator PowerShell run: " + fix }
    }

    /// problem judges sshd's two registry values; `agtermSh` is the agterm-sh.exe to name in the fix, when known.
    public static func problem(defaultShell: String?, commandOption: String?, agtermSh: String?) -> Problem? {
        let shell = defaultShell?.trimmingCharacters(in: .whitespaces) ?? ""
        let name = shell.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map { $0.lowercased() } ?? ""
        let option = commandOption?.trimmingCharacters(in: .whitespaces) ?? ""
        let shellRight = name == "agterm-sh.exe" || name == "agterm-sh"
        let optionRight = option.isEmpty || option == "-c"
        if shellRight && optionRight { return nil }
        var fixes: [String] = []
        if !shellRight {
            let path = agtermSh.map { "'\($0.replacingOccurrences(of: "'", with: "''"))'" } ?? "'<agterm folder>\\agterm-sh.exe'"
            fixes.append("New-ItemProperty HKLM:\\SOFTWARE\\OpenSSH -Name DefaultShell -Value \(path) -PropertyType String -Force")
        }
        if !optionRight {
            fixes.append("New-ItemProperty HKLM:\\SOFTWARE\\OpenSSH -Name DefaultShellCommandOption -Value '-c' -PropertyType String -Force")
        }
        let summary = shellRight
            ? "sshd's DefaultShellCommandOption here is \(option), not -c, so a phone or Mac connects but lists no sessions."
            : "sshd here runs commands with \(shell.isEmpty ? "cmd.exe" : shell), not agterm-sh.exe, so a phone or Mac connects but lists no sessions."
        return Problem(summary: summary, fix: fixes.joined(separator: "; "))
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
    /// The fix names `agtermSh`, by default the agterm-sh.exe beside this executable when there is one.
    public static func current(agtermSh named: String? = nil) -> Problem? {
        #if os(Windows)
        let beside = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
            .appendingPathComponent("agterm-sh.exe").path
        let agtermSh = named ?? beside.flatMap { FileManager.default.fileExists(atPath: $0) ? $0.replacingOccurrences(of: "/", with: "\\") : nil }
        return problem(defaultShell: registry("DefaultShell"), commandOption: registry("DefaultShellCommandOption"), agtermSh: agtermSh)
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
