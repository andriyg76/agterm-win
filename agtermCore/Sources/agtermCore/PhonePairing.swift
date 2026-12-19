import Foundation
import Observation

/// PhonePairEvent is one line `agtermctl phone pair --json` prints: the code, the phone asking to be confirmed, and
/// how the code ended. `expires` is in Unix seconds.
public struct PhonePairEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case code, confirm, added, declined, expired, closed, refused
        /// attempt is a phone the host refused while the code stays valid; an agterm before it skips the line.
        case attempt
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
    /// refusedAttempt is why the host refused the last phone that used the live code, which stays valid.
    var refusedAttempt: String? { get }
    /// hostProblem is why a phone paired with the host would list no sessions there (`SshdShell`), nil when none.
    var hostProblem: SshdShell.Problem? { get }
}

public extension PhonePairingFlow {
    var refusedAttempt: String? { nil }
    var hostProblem: SshdShell.Problem? { nil }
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
    public private(set) var refusedAttempt: String? { didSet { changed() } }
    public private(set) var hostProblem: SshdShell.Problem? { didSet { changed() } }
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
            refusedAttempt = nil
            // a code event's reason is the host's SshdShell problem, summary and fix on separate lines; older hosts send none
            hostProblem = event.reason.flatMap {
                let parts = $0.split(separator: "\n", maxSplits: 1).map(String.init)
                return parts.first.map { SshdShell.Problem(summary: $0, fix: parts.count > 1 ? parts[1] : "") }
            }
            step = .issued(code, expires: expires)
        case .attempt:
            refusedAttempt = "\(event.name ?? "A phone") was refused: \(event.reason ?? "\(host) refused")"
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
