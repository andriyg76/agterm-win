/// agterm-win's additions to `RemoteSession`.
extension RemoteSession {
    /// phonePairCommand runs the far side's `agtermctl phone pair --json` for a remote window's Add Phone, at `address`
    /// (`PairingAddress`: host or host:port) or the host's default; its stdin carries the answer and its end withdraws the
    /// code. The port goes as `--port`, which every agtermctl that pairs from here takes.
    public static func phonePairCommand(host: String, address: String?, connectTimeout: Int = 5, controlPath: String? = nil,
                                        remotes: RemoteCommands = .current) throws -> [String] {
        try validate(host: host)
        let typed = address.flatMap(PairingAddress.parse)
        let chain = cliPathPrefix + " && exec agtermctl " + CommandRestore.shellQuotedLine(["phone", "pair", "--json"]
            + optionArgument("--address", typed?.host ?? address) + optionArgument("--port", typed?.port.map(String.init)))
        return invocation(host: host, command: ["/bin/sh", "-c", chain], connectTimeout: connectTimeout, interactive: false,
                          controlPath: controlPath, remotes: remotes, quote: CommandRestore.accountShellQuoted)
    }
}
