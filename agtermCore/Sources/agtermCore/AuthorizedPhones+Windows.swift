import Foundation
#if os(Windows)
import WinSDK
#endif

/// ForcedShell is the shell sshd runs a key's forced command with, as `SHELL -c COMMAND`: sh on macOS and Linux, and on
/// Windows the OpenSSH `DefaultShell` registry value, cmd when it is unset. Each parses the invite's command its own way:
/// PowerShell reads a quoted path followed by arguments as a parse error, so the redeem never ran (#752).
public enum ForcedShell: Equatable, Sendable {
    case posix
    /// cmd also stands for agterm-sh, which hands a command it does not recognize to cmd.
    case cmd
    case powershell
    case unsupported(String)

    /// kind classifies a `DefaultShell` value by its program name.
    static func kind(defaultShell: String?) -> ForcedShell {
        guard let path = defaultShell?.trimmingCharacters(in: .whitespaces), !path.isEmpty else { return .cmd }
        let name = (path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? path).lowercased()
        switch name.hasSuffix(".exe") ? String(name.dropLast(4)) : name {
        case "cmd", "agterm-sh": return .cmd
        case "powershell", "pwsh": return .powershell
        case "sh", "bash", "dash", "zsh": return .posix
        default: return .unsupported(path)
        }
    }

    /// configured is the shell sshd on this host runs forced commands with.
    static var configured: ForcedShell {
        #if os(Windows)
        var units = [UInt16](repeating: 0, count: 1024)
        var size = DWORD(units.count * 2)
        let machine = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0002)))  // HKEY_LOCAL_MACHINE
        let read = RegGetValueW(machine, Array(#"SOFTWARE\OpenSSH"#.utf16) + [0], Array("DefaultShell".utf16) + [0],
                                DWORD(RRF_RT_REG_SZ), nil, &units, &size) == 0
        return kind(defaultShell: read ? String(decoding: units.prefix { $0 != 0 }, as: UTF16.self) : nil)
        #else
        return .posix
        #endif
    }
}

/// agterm-win's additions to `AuthorizedPhones`.
extension AuthorizedPhones {
    /// redeemCommand is the invite's forced command, `redeemer phone redeem ID`, written for `shell` and escaped for the
    /// options' double quotes. cmd expands `%` even inside quotes and PowerShell's single quotes double a quote, so a
    /// path one form cannot carry is nil.
    static func redeemCommand(_ redeemer: String, id: Foundation.UUID, shell: ForcedShell) -> String? {
        let arguments = " phone redeem \(id.uuidString.lowercased())"
        let windows = redeemer.wholeMatch(of: /[A-Za-z]:\\[^"\n]+/) != nil
        switch shell {
        case .posix:
            guard redeemer.hasPrefix("/") || windows, !redeemer.contains(where: { "'\"\n".contains($0) }) else { return nil }
            guard windows || !redeemer.contains("\\") else { return nil }
            return "'\(redeemer)'" + arguments
        case .cmd:
            guard windows, !redeemer.contains(where: { "'%".contains($0) }) else { return nil }
            return "\\\"\(redeemer)\\\"" + arguments
        case .powershell:
            guard windows else { return nil }
            return "& '\(redeemer.replacingOccurrences(of: "'", with: "''"))'" + arguments
        case .unsupported:
            return nil
        }
    }

    /// redeemRefusal says why no invite command can be written for `redeemer` under `shell`.
    static func redeemRefusal(_ redeemer: String, shell: ForcedShell) -> String {
        if case .unsupported(let program) = shell {
            return "sshd runs a key's command with \(program) (OpenSSH DefaultShell), which agterm cannot write the pairing "
                + "command for; set DefaultShell to agterm-sh.exe, cmd.exe or PowerShell"
        }
        return "cannot use \(redeemer) in the pairing login's command"
    }
}

#if os(Windows)
extension AuthorizedPhones {
    // ACLs, not an owner and a mode, decide who may read the file here: the edit keeps the path it was given
    func resolve(creating: Bool) throws -> URL? {
        if FileManager.default.fileExists(atPath: file.path) { return file }
        guard creating else { return nil }
        let parent = file.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        } catch {
            throw Failure.io("cannot create \(parent.path): \(error.localizedDescription)")
        }
        return file
    }

    func locked<T>(_ target: URL, _ body: () throws -> T) throws -> T {
        do {
            return try WindowsFileReplace.exclusive(target.path + ".agterm-lock", body)
        } catch let failure as WindowsFileReplace.Failure {
            throw Failure.io(failure.message)
        }
    }

    func read(_ target: URL) throws -> (bytes: Data, mode: mode_t)? {
        guard FileManager.default.fileExists(atPath: target.path) else { return nil }
        do {
            return (try Data(contentsOf: target), 0o600)
        } catch {
            throw Failure.io("cannot read \(target.path): \(error.localizedDescription)")
        }
    }

    func write(_ bytes: Data, to target: URL, mode: mode_t) throws {
        do {
            try WindowsFileReplace.replace(target, with: bytes)
        } catch let failure as WindowsFileReplace.Failure {
            throw Failure.io(failure.message)
        }
    }
}
#endif
