import Foundation

/// agterm-win's additions to `AuthorizedPhones`.
extension AuthorizedPhones {
    /// redeemerWord quotes the agtermctl path for the invite's command: a POSIX path in single quotes, or a Windows
    /// drive path in escaped double quotes, which Win32-OpenSSH's cmd (or agterm-sh, passing it to cmd) reads; cmd
    /// expands `%` even inside quotes, so a path holding one is refused. Nil for a path neither form carries.
    static func redeemerWord(_ redeemer: String) -> String? {
        if redeemer.hasPrefix("/"), !redeemer.contains(where: { "'\"\\\n".contains($0) }) { return "'\(redeemer)'" }
        if redeemer.wholeMatch(of: /[A-Za-z]:\\[^'"%\n]+/) != nil { return "\\\"\(redeemer)\\\"" }
        return nil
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
