import Foundation

/// PairingAddress is what every pairing surface's address field takes: `host` or `host:port`, an IPv6 address with a
/// port as `[addr]:port`. A nil `port` is the one sshd reports.
public struct PairingAddress: Equatable, Sendable {
    public let host: String
    public let port: Int?

    public init(host: String, port: Int? = nil) {
        self.host = host
        self.port = port
    }

    /// parse reads a typed address; nil unless the host is one IP address or DNS name and any port is 1 to 65535.
    public static func parse(_ text: String) -> PairingAddress? {
        let typed = text.trimmingCharacters(in: .whitespaces)
        var host = Substring(typed), port: Substring?
        if typed.hasPrefix("[") {
            guard let close = typed.firstIndex(of: "]") else { return nil }
            host = typed[typed.index(after: typed.startIndex)..<close]
            let rest = typed[typed.index(after: close)...]
            guard host.contains(":") else { return nil }
            if !rest.isEmpty {
                guard rest.first == ":" else { return nil }
                port = rest.dropFirst()
            }
        } else if typed.filter({ $0 == ":" }).count == 1, let colon = typed.firstIndex(of: ":") {
            host = typed[..<colon]
            port = typed[typed.index(after: colon)...]
        }
        guard PairingCode.isDialable(String(host)) else { return nil }
        guard let port else { return PairingAddress(host: String(host)) }
        guard port.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(port), PairingSshd.ports.contains(number) else { return nil }
        return PairingAddress(host: String(host), port: number)
    }

    /// text is how a field shows `host` dialed at `port`: `host:port`, `[addr]:port` for IPv6.
    public static func text(host: String, port: Int) -> String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
}
