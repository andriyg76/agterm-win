import AgtermWinKit
import Foundation
import WinSDK

/// SavedEnvironment follows the user's and the machine's environment variables as Windows saves them (EnvironmentRefresh).
@MainActor
enum SavedEnvironment {
    private static var last: [String: String]?

    /// begin notes the variables agterm starts with.
    static func begin() { last = read() }

    /// changed runs on Windows' notice that the variables changed, which every window gets, and brings this process up to
    /// them, so whatever it starts from now on has them.
    static func changed() {
        guard let before = last, let now = read(), now != before else { return }
        last = now
        for (name, value) in EnvironmentRefresh.changes(process: ProcessInfo.processInfo.environment, before: before, now: now) {
            name.withCString(encodedAs: UTF16.self) { name in
                if let value { value.withCString(encodedAs: UTF16.self) { _ = SetEnvironmentVariableW(name, $0) } } else {
                    SetEnvironmentVariableW(name, nil)
                }
            }
            log("environment: \(name) follows the saved variables")
        }
    }

    /// read is the environment Windows would give a program started from the desktop now; nil when it does not answer.
    private static func read() -> [String: String]? {
        var token: HANDLE?, block: LPVOID?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY | TOKEN_DUPLICATE), &token) else { return nil }
        defer { CloseHandle(token) }
        guard CreateEnvironmentBlock(&block, token, false), let block else { return nil }
        defer { DestroyEnvironmentBlock(block) }
        var variables: [String: String] = [:]
        var at = UnsafePointer(block.assumingMemoryBound(to: WCHAR.self))
        while at.pointee != 0 {
            let line = String(decodingCString: at, as: UTF16.self)
            at += line.utf16.count + 1
            // a name may start with "=", as cmd's per-drive folders do
            guard let split = line.dropFirst().firstIndex(of: "=") else { continue }
            variables[String(line[..<split])] = String(line[line.index(after: split)...])
        }
        return variables
    }
}
