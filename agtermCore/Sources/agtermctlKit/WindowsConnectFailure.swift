/// WindowsConnectFailure words a failed connect on Windows, where the code is a WSA error, not an errno.
/// Not an `errno` for `SocketClientError.connectErrno`: `events` retries only Darwin's refusal.
enum WindowsConnectFailure {
    static let accessDenied: Int32 = 10013
    static let refused: Int32 = 10061

    static func describe(code: Int32?, socketExists: Bool) -> String {
        guard let code else { return "agterm may be stopped or unable to accept connections" }
        if code == accessDenied {
            return "access denied (WSAEACCES 10013) — this process may not open agterm's socket; "
                + "a sandbox's restricted token refuses it, so run the command outside the sandbox"
        }
        let name = code == refused ? "connection refused (WSAECONNREFUSED 10061)" : "WSA error \(code)"
        guard socketExists else { return "\(name) — no socket at this path: agterm may be stopped" }
        return "\(name) — the socket is there but nothing accepts on it: agterm may be stopped or busy"
    }
}
