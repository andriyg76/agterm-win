import Foundation
import Observation

/// PhonePairEvent is one line `agtermctl phone pair --json` prints: the code, the phone asking to be confirmed, and
/// how the code ended. `expires` is in Unix seconds.
public struct PhonePairEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case code, confirm, added, declined, expired, closed, refused
    }

    public var event: Kind
    public var url: String?
    public var addresses: [String]?
    public var name: String?
    public var digits: String?
    public var expires: Int?
    public var reason: String?

    public init(_ event: Kind, name: String? = nil, expires: Date? = nil, reason: String? = nil) {
        self.event = event
        self.name = name
        self.expires = expires.map { Int($0.timeIntervalSince1970.rounded(.down)) }
        self.reason = reason
    }

    public var line: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? encoder.encode(self)) ?? Data(), as: UTF8.self)
    }
}

/// PhonePairingStep is what an Add Phone dialog shows, whether this host issues the code or a remote host does.
public enum PhonePairingStep: Equatable, Sendable {
    case preparing
    case issued(PairingCode, expires: Date)
    /// confirming is a phone that used the code and waits for this side to compare its digits; remote hosts only.
    case confirming(name: String, digits: String, expires: Date)
    case refused(String)
    case expired
    /// closed is a code that ended without adding a phone: used by a phone already added, or removed elsewhere.
    case closed
    case declined(String)
    case added(String)

    /// isLive is a code still on screen or a phone waiting on an answer.
    public var isLive: Bool {
        switch self {
        case .preparing, .issued, .confirming: true
        default: false
        }
    }
}

/// PhonePairingFlow is what the Add Phone dialog drives: the code for the address picked, the addresses the phone
/// could dial, the answer to a phone asking to be added, and closing.
@MainActor
public protocol PhonePairingFlow: AnyObject {
    var step: PhonePairingStep { get }
    var addresses: [String] { get }
    /// address is the one the code on screen dials, empty before the first code.
    var address: String { get }
    var port: Int { get }
    var user: String { get }
    /// changed runs after every change, for a dialog that does not observe.
    var changed: () -> Void { get set }
    /// prepare reads the address choices; a flow whose host reports them with the code returns at once.
    func prepare() async
    /// show replaces the code on screen with a new one for `address`; empty takes the host's default.
    func show(address: String) async
    func answer(add: Bool)
    /// close withdraws a live code.
    func close() async
}

/// RemotePhonePairing pairs a phone with a remote window's host: it runs the host's `agtermctl phone pair --json` over
/// the window's ssh and follows its events. The host confirms every phone, so a used code asks here before it adds.
/// Ending the command, by a new code, closing or a lost connection, ends the code on the host.
@MainActor @Observable
public final class RemotePhonePairing: PhonePairingFlow {
    public private(set) var step = PhonePairingStep.preparing { didSet { changed() } }
    public private(set) var addresses: [String] = []
    public private(set) var address = ""
    public private(set) var port = 22
    public private(set) var user = ""
    @ObservationIgnored public var changed: () -> Void = {}
    public let host: String

    @ObservationIgnored private let transport: any RemotePresentationTransport
    @ObservationIgnored private let command: (String?) throws -> [String]
    @ObservationIgnored private var link: (any RemotePresentationLink)?
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var heard = false

    /// `command` builds the invocation for an address, nil taking the host's default.
    public init(host: String, transport: any RemotePresentationTransport, command: @escaping (String?) throws -> [String]) {
        self.host = host
        self.transport = transport
        self.command = command
    }

    public func prepare() async {}

    public func show(address: String) async {
        end()
        let mine = attempt
        heard = false
        // refused here: the host's agtermctl would reject it before any event, which reads as an agterm too old to pair
        guard address.isEmpty || PairingAddress.parse(address) != nil else {
            step = .refused(PairingAddress.refusal(address))
            return
        }
        step = .preparing
        let argv: [String]
        do {
            argv = try command(address.isEmpty ? nil : address)
        } catch {
            step = .refused("\(host) cannot be reached by ssh from here")
            return
        }
        link = transport.open(argv, onLine: { [weak self] line in
            guard let self, mine == attempt else { return }
            receive(line)
        }, onClose: { [weak self] reason in
            guard let self, mine == attempt else { return }
            ended(reason)
        })
    }

    public func answer(add: Bool) {
        guard case .confirming = step else { return }
        link?.send(Data((add ? "y\n" : "n\n").utf8))
    }

    public func close() async { end() }

    private func end() {
        attempt += 1
        link?.stop()
        link = nil
    }

    func receive(_ line: Data) {
        guard let event = try? JSONDecoder().decode(PhonePairEvent.self, from: line) else { return }
        heard = true
        let expires = Date(timeIntervalSince1970: TimeInterval(event.expires ?? 0))
        switch event.event {
        case .code:
            guard let url = event.url, let code = PairingCode(url: url) else {
                return finish(.refused("\(host) sent a pairing code this agterm cannot read"))
            }
            addresses = (event.addresses ?? []).contains(code.host) ? event.addresses ?? [] : [code.host] + (event.addresses ?? [])
            address = code.host
            port = code.port
            user = code.user
            step = .issued(code, expires: expires)
        case .confirm:
            step = .confirming(name: event.name ?? "A phone", digits: event.digits ?? "", expires: expires)
        case .added: finish(.added(event.name ?? "The phone"))
        case .declined: finish(.declined(event.name ?? "The phone"))
        case .expired: finish(.expired)
        case .closed: finish(.closed)
        case .refused: finish(.refused(event.reason ?? "\(host) refused"))
        }
    }

    private func ended(_ reason: String) {
        link = nil
        guard step.isLive else { return }
        step = heard ? .refused("the connection to \(host) ended (\(reason)), which withdrew the code")
            : .refused("\(host) gave no code (\(reason)); an agterm there older than this one cannot pair from here")
    }

    private func finish(_ step: PhonePairingStep) {
        end()
        self.step = step
    }
}

extension PairingAddress {
    /// refusal is what a pairing surface shows for text `parse` rejects.
    public static func refusal(_ text: String) -> String { "\(text) is not a host or host:port" }
}

/// PairingAddressDraft is the Add Phone address field: what it shows, what was last asked for, and which request the
/// code on screen answers, so the code is shown only while the field still reads the address it was made for.
public struct PairingAddressDraft: Equatable, Sendable {
    public private(set) var text = ""
    /// requested is the address the newest request asks for, empty for the flow's default.
    public private(set) var requested = ""
    /// request counts submissions; a new value starts a new code.
    public private(set) var request = 0
    private var edited = false
    private var running: Asked?
    private var codeFor: Asked?

    private struct Asked: Equatable, Sendable {
        let request: Int
        let address: String
    }

    public init() {}

    /// type is the user's own edit, which an arriving code never replaces.
    public mutating func type(_ new: String) {
        text = new
        edited = true
    }

    /// seed puts the first detected address in a field nobody has filled yet.
    public mutating func seed(_ address: String) {
        if text.isEmpty, !edited { text = address }
    }

    /// submit asks for a new code for `address`, hiding the code on screen until its answer arrives.
    public mutating func submit(_ address: String) {
        text = address
        requested = address
        edited = false
        codeFor = nil
        request += 1
    }

    /// started is called as the flow begins the newest request, and returns the address to pass it.
    public mutating func started() -> String {
        running = Asked(request: request, address: requested)
        return requested
    }

    /// arrived takes the code for the request the flow is running; `host` is the flow's address for a default request.
    public mutating func arrived(host: String) {
        let answered = running ?? Asked(request: request, address: requested)
        let asked = answered.address.isEmpty ? host : answered.address
        if !edited, answered.request == request { text = asked }
        codeFor = Asked(request: answered.request, address: asked)
    }

    /// stale is whether a code on screen answers an older request or other text than the field holds.
    public func stale(showingCode: Bool) -> Bool {
        showingCode && (codeFor?.request != request || codeFor?.address != text)
    }
}
