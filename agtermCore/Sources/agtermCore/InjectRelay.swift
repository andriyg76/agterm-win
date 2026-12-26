import Foundation

/// InjectRelay is the prototype of #871: a terminal no viewer can reach opens a connection to an agterm-server and
/// pushes the workspaces it shows to other hosts; the server lists them in its own catalog and passes viewers' attaches
/// back over that connection. The connection is any ordered two-way byte stream, a command's stdin and stdout, which
/// carries `InjectFrame`s as JSON lines.
public enum InjectRelay {
    /// directoryPrefix marks an injected pane's endpoint, whose executable is the server's agtermctl: its hidden
    /// `attach` passes a `ZMX_DIR` so marked to the server, which carries the attach to the pushing terminal.
    public static let directoryPrefix = "agterm-inject:"

    /// Target is what an injected pane's `ZMX_DIR` names: the pushing terminal and the socket of the server that
    /// lists it, which the attach line carries because a server need not serve its user's default socket.
    public struct Target: Equatable, Sendable {
        public let pusher: String
        public let socket: String?
    }

    /// directory is the `ZMX_DIR` an injected pane's endpoint carries: `agterm-inject:ID` or `agterm-inject:ID@SOCKET`.
    public static func directory(pusher: String, socket: String?) -> String {
        directoryPrefix + pusher + (socket.map { "@" + $0 } ?? "")
    }

    /// pusher is the target `directory` (a `ZMX_DIR` value) names, nil for any other value.
    public static func pusher(ofDirectory directory: String?) -> Target? {
        guard let directory, directory.hasPrefix(directoryPrefix) else { return nil }
        let body = directory.dropFirst(directoryPrefix.count)
        let id = String(body.prefix { $0 != "@" })
        let socket = body.count > id.count ? String(body.dropFirst(id.count + 1)) : nil
        guard isPusherID(id), socket.map({ !$0.isEmpty }) ?? true else { return nil }
        return Target(pusher: id, socket: socket)
    }

    /// isPusherID admits the ids a terminal names itself by: letters, digits, `-` and `_`, at most 64.
    public static func isPusherID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// injected is a pusher's workspaces as the server lists them: named after the pushing host, and every pane's
    /// endpoint the server's `agtermctl` marked with the pusher, so a viewer attaches through the server.
    public static func injected(_ workspaces: [CatalogWorkspace], pusher: String, host: String, offline: Bool,
                                agtermctl: String, socket: String? = nil) -> [CatalogWorkspace] {
        let endpoint = ControlZmxEndpoint(executable: agtermctl, socketDirectory: directory(pusher: pusher, socket: socket))
        return workspaces.map { workspace in
            var workspace = workspace
            workspace.name = "\(host) · \(workspace.name)" + (offline ? " (offline)" : "")
            workspace.root = nil
            for index in workspace.sessions.indices {
                var row = workspace.sessions[index]
                for pane in row.panes.indices { row.panes[pane].endpoint = endpoint }
                row.fields.scratch?.pane.endpoint = endpoint
                // a page row would be served from the pushing terminal, which the prototype does not carry
                row.fields.page = nil
                workspace.sessions[index] = row
            }
            return workspace
        }
    }

    /// pane is the pushed pane or scratch `name` names: its portable daemon name, or the one a Windows host's agterm-sh
    /// hashes that to.
    public static func daemon(named name: String, in workspaces: [CatalogWorkspace]) -> String? {
        let names = { (daemon: String) in daemon == name || ZmxSupport.hostDaemonName(daemon, opaque: true) == name }
        for row in workspaces.flatMap(\.sessions) {
            if let pane = row.panes.first(where: { names($0.daemon) }) { return pane.daemon }
            if let scratch = row.fields.scratch?.pane, names(scratch.daemon) { return scratch.daemon }
        }
        return nil
    }

    /// pane is the pushed pane whose portable daemon name is `daemon`, with the endpoint the terminal serves it from.
    public static func pane(_ daemon: String, in workspaces: [CatalogWorkspace]) -> CatalogPane? {
        for row in workspaces.flatMap(\.sessions) {
            if let pane = row.panes.first(where: { $0.daemon == daemon }) { return pane }
            if let scratch = row.fields.scratch?.pane, scratch.daemon == daemon { return scratch }
        }
        return nil
    }
}

/// InjectFrame is one line of an inject connection. `stream` numbers a pane attach the server opened; `data` is that
/// pane's bytes in base64 in either direction.
public enum InjectFrame: Equatable, Sendable {
    /// hello opens the connection from the terminal: who it is and what the server should call it.
    case hello(id: String, host: String, version: Int)
    /// welcome is the server's answer to `hello`; `refused` is sent instead when it takes no injection.
    case welcome(version: Int)
    /// catalog replaces every workspace the terminal pushes.
    case catalog([CatalogWorkspace])
    /// open asks the terminal to attach portable daemon `daemon` at the viewer's size. `lead` is the viewer's
    /// `ZMX_MANAGED*` assignments, which the terminal's zmx attach takes so it sends the viewer its role reports.
    case open(stream: Int, daemon: String, columns: Int, rows: Int, lead: [String]?)
    case data(stream: Int, bytes: Data)
    case resize(stream: Int, columns: Int, rows: Int)
    /// close ends a stream from either side; `reason` is said to the viewer.
    case close(stream: Int, reason: String?)
    /// lost ends a viewer's stream because its terminal went offline, which the pane comes back from: the attach
    /// exits as a dropped ssh link does (`lostStatus`), so the client attaches it again rather than ending it.
    case lost(stream: Int, reason: String)
    /// ack returns `bytes` of a stream's data that reached its viewer, the credit the terminal sends against.
    case ack(stream: Int, bytes: Int)
    case ping
    case pong
    case refused(reason: String)

    public static let version = 1
    /// window is how much of one stream's data may be on its way to the viewer unacknowledged: a pane whose viewer
    /// stops reading stops being read on the terminal, and every other stream keeps moving.
    public static let window = 256 * 1024
    /// pingInterval is how often each side pings; silenceLimit is how long either takes silence for a dead connection.
    public static let pingInterval: TimeInterval = 10
    public static let silenceLimit: TimeInterval = 30
    /// lostStatus is ssh's own failure status, the one a remote pane's client waits on and attaches again after.
    public static let lostStatus: Int32 = 255

    /// offlineRefusal is the attach refusal for a terminal that is offline but still listed.
    public static func offlineRefusal(host: String) -> String { "\(host) is offline; its panes come back when it reconnects" }

    public static func isOfflineRefusal(_ text: String) -> Bool { text.hasSuffix(" is offline; its panes come back when it reconnects") }
}

extension InjectFrame: Codable {
    private enum Keys: String, CodingKey {
        case kind, id, host, version, workspaces, stream, daemon, columns, rows, data, reason, bytes, lead
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        switch try container.decode(String.self, forKey: .kind) {
        case "hello":
            self = .hello(id: try container.decode(String.self, forKey: .id), host: try container.decode(String.self, forKey: .host),
                          version: try container.decode(Int.self, forKey: .version))
        case "welcome": self = .welcome(version: try container.decode(Int.self, forKey: .version))
        case "catalog": self = .catalog(try container.decode([CatalogWorkspace].self, forKey: .workspaces))
        case "open":
            self = .open(stream: try container.decode(Int.self, forKey: .stream), daemon: try container.decode(String.self, forKey: .daemon),
                         columns: try container.decode(Int.self, forKey: .columns), rows: try container.decode(Int.self, forKey: .rows),
                         lead: try container.decodeIfPresent([String].self, forKey: .lead))
        case "data":
            let text = try container.decode(String.self, forKey: .data)
            guard let bytes = Data(base64Encoded: text) else {
                throw DecodingError.dataCorruptedError(forKey: .data, in: container, debugDescription: "data is not base64")
            }
            self = .data(stream: try container.decode(Int.self, forKey: .stream), bytes: bytes)
        case "resize":
            self = .resize(stream: try container.decode(Int.self, forKey: .stream), columns: try container.decode(Int.self, forKey: .columns),
                           rows: try container.decode(Int.self, forKey: .rows))
        case "close":
            self = .close(stream: try container.decode(Int.self, forKey: .stream), reason: try container.decodeIfPresent(String.self, forKey: .reason))
        case "lost": self = .lost(stream: try container.decode(Int.self, forKey: .stream), reason: try container.decode(String.self, forKey: .reason))
        case "ack": self = .ack(stream: try container.decode(Int.self, forKey: .stream), bytes: try container.decode(Int.self, forKey: .bytes))
        case "ping": self = .ping
        case "pong": self = .pong
        case "refused": self = .refused(reason: try container.decode(String.self, forKey: .reason))
        case let kind:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "unknown inject frame \(kind)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        switch self {
        case .hello(let id, let host, let version):
            try container.encode("hello", forKey: .kind)
            try container.encode(id, forKey: .id)
            try container.encode(host, forKey: .host)
            try container.encode(version, forKey: .version)
        case .welcome(let version):
            try container.encode("welcome", forKey: .kind)
            try container.encode(version, forKey: .version)
        case .catalog(let workspaces):
            try container.encode("catalog", forKey: .kind)
            try container.encode(workspaces, forKey: .workspaces)
        case .open(let stream, let daemon, let columns, let rows, let lead):
            try container.encode("open", forKey: .kind)
            try container.encode(stream, forKey: .stream)
            try container.encode(daemon, forKey: .daemon)
            try container.encode(columns, forKey: .columns)
            try container.encode(rows, forKey: .rows)
            try container.encodeIfPresent(lead, forKey: .lead)
        case .data(let stream, let bytes):
            try container.encode("data", forKey: .kind)
            try container.encode(stream, forKey: .stream)
            try container.encode(bytes.base64EncodedString(), forKey: .data)
        case .resize(let stream, let columns, let rows):
            try container.encode("resize", forKey: .kind)
            try container.encode(stream, forKey: .stream)
            try container.encode(columns, forKey: .columns)
            try container.encode(rows, forKey: .rows)
        case .close(let stream, let reason):
            try container.encode("close", forKey: .kind)
            try container.encode(stream, forKey: .stream)
            try container.encodeIfPresent(reason, forKey: .reason)
        case .lost(let stream, let reason):
            try container.encode("lost", forKey: .kind)
            try container.encode(stream, forKey: .stream)
            try container.encode(reason, forKey: .reason)
        case .ack(let stream, let bytes):
            try container.encode("ack", forKey: .kind)
            try container.encode(stream, forKey: .stream)
            try container.encode(bytes, forKey: .bytes)
        case .ping: try container.encode("ping", forKey: .kind)
        case .pong: try container.encode("pong", forKey: .kind)
        case .refused(let reason):
            try container.encode("refused", forKey: .kind)
            try container.encode(reason, forKey: .reason)
        }
    }

    /// line is the frame as one JSON line, newline included.
    public var line: Data {
        var data = (try? JSONEncoder().encode(self)) ?? Data()
        data.append(UInt8(ascii: "\n"))
        return data
    }

    /// decode reads one line back; nil for a line that is no frame.
    public static func decode(_ line: Data) -> InjectFrame? { try? JSONDecoder().decode(InjectFrame.self, from: line) }
}

/// InjectLineReader splits a byte stream into lines, for the frames of an inject connection.
public struct InjectLineReader: Sendable {
    private var buffer = Data()
    /// limit bounds one line; a longer one ends the connection rather than grow without end.
    public static let limit = 16 * 1024 * 1024

    public init() {}

    /// append takes the next bytes and returns every line they complete; nil once a line passed `limit`.
    public mutating func append(_ bytes: Data) -> [Data]? {
        buffer.append(bytes)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            lines.append(Data(buffer[buffer.startIndex..<newline]))
            buffer = Data(buffer[buffer.index(after: newline)...])
        }
        return buffer.count > Self.limit ? nil : lines
    }
}
