import Foundation

/// PairingSshd on Windows (#625, umputun/agterm#1204): the program and config are Windows paths, absolute when they
/// start at a drive (`C:\`) or a share (`\\host\share`), and the program is an `.exe`, which is what makes a file
/// runnable there; Win32-OpenSSH's `sshd.exe` is the usual one, on another port or with its own config.
extension PairingSshd {
    /// windowsAbsolute says whether `path` names a file from a drive's root or a share, never relative to the current
    /// directory or the current drive (`\x`, `C:x`).
    public static func windowsAbsolute(_ path: String) -> Bool {
        let characters = Array(path)
        if characters.count >= 3, characters[0].isASCII, characters[0].isLetter, characters[1] == ":" {
            return characters[2] == "\\" || characters[2] == "/"
        }
        return path.count > 2 && path.hasPrefix("\\\\")
    }

    /// windowsProgramProblem is `programProblem` for a Windows path: absolute, an `.exe`, and present.
    static func windowsProgramProblem(_ path: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String? {
        guard !path.isEmpty else { return "choose the sshd program" }
        guard windowsAbsolute(path) else { return "the sshd must be an absolute path" }
        guard path.lowercased().hasSuffix(".exe") else { return "\(path) is not an .exe" }
        return exists(path) ? nil : "\(path) is not an executable file"
    }

    /// windowsConfigProblem is `configProblem` for a Windows path: absolute and readable.
    static func windowsConfigProblem(_ path: String, readable: (String) -> Bool = { FileManager.default.isReadableFile(atPath: $0) }) -> String? {
        guard windowsAbsolute(path) else { return "the sshd config must be an absolute path" }
        return readable(path) ? nil : "\(path) cannot be read"
    }
}
