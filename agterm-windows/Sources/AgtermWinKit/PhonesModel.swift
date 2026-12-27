import Foundation
import QRCodeGenerator
import agtermCore

/// PhonesModel is Settings ▸ Phones' state, as macOS agterm's `PhonesSettings` has it: the phones in `authorized_keys`,
/// whether an ssh server answers here, pairing codes and removal. File edits and ssh probes run off the main actor;
/// `changed` runs on it after each update.
@MainActor
public final class PhonesModel {
    public private(set) var phones: [AuthorizedPhone] = []
    /// unansweredPort is sshd's port when no ssh server answered on it at 127.0.0.1, nil when one did.
    public private(set) var unansweredPort: Int?
    /// note is the last failure or warning the tab shows, nil when there is none.
    public var note: String? { didSet { changed() } }
    public var changed: () -> Void = {}

    public let store: AuthorizedPhones
    /// system is this PC's own sshd, the one OpenSSH Server runs.
    public let system: HostIdentity
    /// pairing is the sshd Add Phone pairs through: the system one, or the Non-standard ssh server choice (#625).
    public private(set) var pairing: Pairing
    public var identity: HostIdentity { pairing.identity }
    /// redeemer is the agtermctl a pairing login runs; nil when agterm-win cannot find one.
    public let redeemer: String?
    public let invites: LiveInvites

    public init(store: AuthorizedPhones, identity: HostIdentity, redeemer: String?, invites: LiveInvites = .shared) {
        self.store = store
        system = identity
        pairing = Pairing(identity: identity, port: nil)
        self.redeemer = redeemer
        self.invites = invites
    }

    /// Pairing is an sshd to pair through and the port a phone dials, nil for the one that sshd's config reports.
    public struct Pairing: Sendable {
        public let identity: HostIdentity
        public let port: Int?
    }

    /// use makes `choice` the sshd pairing goes through, as macOS agterm resolves Settings ▸ Phones' Non-standard ssh
    /// server once when Add Phone opens (umputun/agterm#1204); nil or a disabled choice is the system sshd. It answers why
    /// an invalid choice cannot be used, leaving the pairing as it was.
    @discardableResult
    public func use(_ choice: PairingSshd?) -> String? {
        switch (choice ?? PairingSshd()).resolved {
        case .system: pairing = Pairing(identity: system, port: nil)
        case .custom(let selection):
            pairing = Pairing(identity: system.serving(sshd: selection.program, config: selection.config), port: selection.port)
        case .invalid(let problem): return problem
        }
        return nil
    }

    public static func live(redeemer: String?) -> PhonesModel {
        let identity = HostIdentity.current()
        return PhonesModel(store: AuthorizedPhones(file: identity.defaultKeysFile), identity: identity, redeemer: redeemer)
    }

    /// refresh lists the phones, then asks whether an ssh server answers: the list shows at once, not after a probe that
    /// may wait out a connect timeout.
    public func refresh() async {
        let (store, identity, chosen) = (store, identity, pairing.port)
        let listed = await Self.offMain { Result { try store.list() } }
        switch listed {
        case .success(let list):
            phones = list
            changed()
        case .failure(let error): note = Self.message(error)
        }
        let unanswered = await Self.offMain {
            let port = chosen ?? identity.config()?.ports.first ?? 22
            return identity.answers(address: "127.0.0.1", port: port) ? nil : Optional(port)
        }
        if unanswered != unansweredPort {
            unansweredPort = unanswered
            changed()
        }
    }

    public func remove(_ phone: AuthorizedPhone) async {
        let store = store
        let result = await Self.offMain { Result { try store.remove(phone.id) } }
        await refresh()
        switch result {
        case .success(let removal?) where removal.keyRemainsElsewhere:
            note = "\(phone.name)'s key is still in \(store.file.path) on a line agterm did not write, so it can still log in."
        case .success: note = nil
        case .failure(let error): note = Self.message(error)
        }
    }

    /// endpointChoices are the addresses a phone could dial and sshd's own port, which the code view starts from.
    public func endpointChoices() async -> (addresses: [String], port: Int) {
        let (identity, chosen) = (identity, pairing.port)
        return await Self.offMain { (identity.addresses(), chosen ?? identity.config()?.ports.first ?? 22) }
    }

    public func invite(address: String, port: Int) async -> HostIdentity.Invitation {
        guard let redeemer else { return .refused("agtermctl.exe was not found beside agterm-win") }
        let (store, identity) = (store, identity)
        let invitation = await Self.offMain { identity.invite(address: address, port: port, store: store, redeemer: redeemer) }
        if case .issued(_, let invite) = invitation { invites.hold(invite.id, in: store) }
        return invitation
    }

    /// cancelInvite removes `invite`'s login. When that fails it returns why and how long the code stays valid, and
    /// leaves the same as the tab's note, which outlives the dialog.
    public func cancelInvite(_ invite: PairingInvite) async -> String? {
        let store = store
        let result = await Self.offMain { Result { try store.removeInvite(invite.id) } }
        guard case .failure(let error) = result else {
            invites.release(invite.id)
            return nil
        }
        let until = invite.expires.formatted(date: .omitted, time: .shortened)
        let failure = "a pairing code could not be removed (\(Self.message(error))), so it stays valid until \(until)"
        note = "A" + failure.dropFirst() + "."
        return failure
    }

    /// dropInvite removes an expired invite's line; sshd and redeem already refuse it, so a failure leaves only a dead line.
    public func dropInvite(_ id: UUID) async {
        let store = store
        await Self.offMain { _ = try? store.removeInvite(id) }
        invites.release(id)
    }

    /// inviteState is what became of invite `id`; nil when the keys file cannot be read.
    public func inviteState(_ id: UUID) async -> AuthorizedPhones.InviteState? {
        let store = store
        return await Self.offMain { try? store.inviteState(id) }
    }

    /// refusal is the latest refused redeem of invite `id`, nil when none was recorded or the keys file cannot be read.
    public func refusal(_ id: UUID) async -> AuthorizedPhones.InviteRefusal? {
        let store = store
        return await Self.offMain { try? store.refusal(id) }
    }

    // a probe holds its thread for seconds, too long for the shared pool
    private nonisolated static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let worker: @Sendable () -> Void = { continuation.resume(returning: work()) }
            Thread.detachNewThread(worker)
        }
    }

    private static func message(_ error: any Error) -> String {
        switch error {
        case let failure as AuthorizedPhones.Failure: failure.message
        default: error.localizedDescription
        }
    }

    /// pairedText shows an entry's `yyyy-mm-dd` as a date without moving it across a time zone.
    public nonisolated static func pairedText(_ day: String) -> String {
        let utc = TimeZone(identifier: "UTC") ?? .current
        let parse = Date.ISO8601FormatStyle(timeZone: utc).year().month().day()
        guard let date = try? parse.parse(day) else { return day }
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = utc
        return date.formatted(style)
    }
}

/// LiveInvites holds the pairing invites agterm-win issued until it sees them used, ended or removed, so quitting can
/// revoke a code still on screen or one whose removal is still running or failed.
@MainActor
public final class LiveInvites {
    public static let shared = LiveInvites()

    private var held: [UUID: AuthorizedPhones] = [:]

    public init() {}

    public var ids: Set<UUID> { Set(held.keys) }

    public func hold(_ id: UUID, in store: AuthorizedPhones) { held[id] = store }

    public func release(_ id: UUID) { held[id] = nil }

    /// revokeAll removes every held invite's line before it returns; one that cannot be removed stays held.
    public func revokeAll() {
        for (id, store) in held where (try? store.removeInvite(id)) != nil {
            held[id] = nil
        }
    }
}

/// AddPhoneModel runs the Add Phone dialog's code, as macOS agterm's does: one live invite at a time, replaced when the
/// address changes and removed when the dialog closes. Each show or close starts a new attempt; a result an older
/// attempt receives is dropped, and an invite it was issued is removed.
@MainActor
public final class AddPhoneModel: PhonePairingFlow {
    public typealias Step = PhonePairingStep

    public private(set) var step = Step.preparing { didSet { changed() } }
    public private(set) var addresses: [String] = []
    public private(set) var address = ""
    public private(set) var port = 22
    public var changed: () -> Void = {}
    public private(set) var refusedAttempt: String? { didSet { changed() } }
    /// hostProblem is read once per dialog: changing sshd's registry needs an administrator, not this dialog.
    public let hostProblem = SshdShell.current()
    /// sshdPort is the port sshd reports, which an address typed without one dials.
    private var sshdPort = 22
    private var live: PairingInvite?
    private var attempt = 0
    private let settings: PhonesModel
    private let now: () -> Date
    private let poll: Duration

    public init(settings: PhonesModel, now: @escaping () -> Date = Date.init, poll: Duration = .seconds(1)) {
        self.settings = settings
        self.now = now
        self.poll = poll
    }

    public var user: String { settings.identity.user }

    public func prepare() async {
        let choices = await settings.endpointChoices()
        addresses = choices.addresses.isEmpty ? ["localhost"] : choices.addresses
        port = choices.port
        sshdPort = choices.port
    }

    /// show takes `address` as `PairingAddress` reads it, host or host:port; empty is the first address found.
    public func show(address: String) async {
        guard !address.isEmpty else { return await show(address: addresses.first ?? "localhost", port: sshdPort) }
        if let typed = PairingAddress.parse(address) { return await show(address: typed.host, port: typed.port ?? sshdPort) }
        // the code on screen dials another address, so it goes too
        self.address = address
        attempt += 1
        let mine = attempt
        step = .preparing
        if let previous = live, await settings.cancelInvite(previous) == nil, live?.id == previous.id { live = nil }
        if mine == attempt { step = .refused("\(address) is not one IP address or DNS name, with an optional :port") }
    }

    /// This PC adds a phone that uses its code without asking, so there is nothing to answer.
    public func answer(add: Bool) {}

    /// show replaces the code on screen with a new one for `address` and follows it until a phone uses it or it expires.
    /// A previous code that cannot be removed stops it, since two codes would then be valid.
    public func show(address: String, port: Int) async {
        self.address = address
        self.port = port
        attempt += 1
        let mine = attempt
        step = .preparing
        if let previous = live {
            if let failure = await settings.cancelInvite(previous) {
                if mine == attempt { step = .refused(failure) }
                return
            }
            if live?.id == previous.id { live = nil }
        }
        guard mine == attempt else { return }
        switch await settings.invite(address: address, port: port) {
        case let .issued(code, invite):
            guard mine == attempt else {
                _ = await settings.cancelInvite(invite)
                return
            }
            live = invite
            refusedAttempt = nil
            step = .issued(code, expires: invite.expires)
            await watch(invite, mine)
        case .refused(let reason):
            if mine == attempt { step = .refused(reason) }
        }
    }

    /// close voids every attempt in flight and removes the live invite.
    public func close() async {
        attempt += 1
        guard let invite = live else { return }
        live = nil
        _ = await settings.cancelInvite(invite)
    }

    // past the deadline the invite is removed under the file lock before its state is read, so a redeem that committed
    // first shows as added and none lands after
    private func watch(_ invite: PairingInvite, _ mine: Int) async {
        var unexplained = 0
        var reported: Date?
        while mine == attempt, !Task.isCancelled {
            let expired = now() >= invite.expires
            if expired { await settings.dropInvite(invite.id) }
            let state = await settings.inviteState(invite.id)
            guard mine == attempt else { return }
            if case .added(let phone)? = state {
                settings.invites.release(invite.id)
                finish(.added(phone.name))
                await settings.refresh()
                return
            }
            let refusal = await settings.refusal(invite.id)
            guard mine == attempt else { return }
            if let refusal, refusal.ended {
                settings.invites.release(invite.id)
                finish(.refused(refusal.reason))
                return
            }
            if let refusal, refusal.at != reported {
                reported = refusal.at
                refusedAttempt = "\(refusal.name ?? "A phone") was refused: \(refusal.reason)"
            }
            if expired {
                finish(.expired)
                return
            }
            // a redeem records its refusal just after it removes the invite, so a code gone with none waits a poll for it
            if state == .gone, unexplained >= 2 {
                settings.invites.release(invite.id)
                finish(.closed)
                return
            }
            if state == .gone { unexplained += 1 }
            try? await Task.sleep(for: poll)
        }
    }

    private func finish(_ step: Step) {
        live = nil
        self.step = step
    }

    /// remaining is the time left until `deadline` as `m:ss`.
    public nonisolated static func remaining(until deadline: Date, now: Date) -> String {
        let seconds = max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// PairingQR is a pairing code's QR modules, dark as true, with the four-module quiet zone; nil when the text does
/// not fit a QR code.
public enum PairingQR {
    public static func modules(_ text: String) -> [[Bool]]? {
        guard let qr = try? QRCode.encode(text: text, ecl: .medium) else { return nil }
        let range = -4..<(qr.size + 4)
        return range.map { y in range.map { x in (0..<qr.size).contains(x) && (0..<qr.size).contains(y) && qr.getModule(x: x, y: y) } }
    }
}
