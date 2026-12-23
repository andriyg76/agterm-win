import Foundation

/// PooledCommand is the wire of a pooled server shell (#895): which control commands a warm `/bin/sh -s` can run, the line
/// that runs one, and how its reply reads back.
public enum PooledCommand {
    /// split turns a control command's argv into the shell the pool keeps (`/bin/sh -s` under the same transport) and the
    /// line that shell runs; nil for any other shape.
    public static func split(_ argv: [String]) -> (shell: [String], line: String)? {
        guard argv.count > 3, argv[argv.count - 3] == "/bin/sh", argv[argv.count - 2] == "-c" else { return nil }
        let line = argv[argv.count - 1]
        guard !line.isEmpty, !line.contains(where: \.isNewline) else { return nil }
        return (Array(argv.dropLast(3)) + ["/bin/sh", "-s"], line)
    }

    /// request is the line a pooled shell runs for `line`: its stdout, a marker line with its exit status, its stderr (kept
    /// in the shell's file `$E`) line by line with a leading space each, and an end marker on a line of its own, also after
    /// stderr that did not end its last line.
    public static func request(_ line: String, token: String) -> String {
        "( \(line) ) </dev/null 2>\"$E\"; printf '\\n\(token) %d\\n' $?; sed 's/^/ /' \"$E\"; printf '\\n\(token).\\n'"
    }

    /// ping is a line only the shell itself answers (`echo` is its builtin): a shell taken from the pool answers it before
    /// a command goes to it.
    public static func ping(token: String) -> String { "echo \(token)" }

    /// parse reads one reply to `request`; nil when it is not one.
    public static func parse(_ reply: Data, token: String) -> (status: Int32, stdout: String, stderr: String)? {
        let text = String(decoding: reply, as: UTF8.self)
        guard let mark = text.range(of: "\n\(token) ", options: .backwards) else { return nil }
        let stdout = String(text[..<mark.lowerBound])
        let rest = text[mark.upperBound...]
        guard let lineEnd = rest.firstIndex(of: "\n"), let status = Int32(rest[..<lineEnd]) else { return nil }
        let lines = rest[rest.index(after: lineEnd)...].split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.contains(where: { $0 == "\(token)." }) else { return nil }
        // every stderr line has its leading space, so an empty line is the end marker's own separator
        let errors = lines.prefix { $0 != "\(token)." }.filter { !$0.isEmpty }.map { $0.hasPrefix(" ") ? String($0.dropFirst()) : String($0) }
        return (status, stdout, errors.joined(separator: "\n"))
    }
}
