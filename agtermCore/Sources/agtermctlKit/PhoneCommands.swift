import ArgumentParser
import agtermCore
import Foundation
import QRCodeGenerator

/// `agtermctl phone` pairs the phones allowed to reach this host over ssh and lists or removes them. It edits this
/// user's own `~/.ssh/authorized_keys` directly and never goes through the control socket.
struct Phone: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Phones allowed to reach this host over ssh.",
        subcommands: [Pair.self, Redeem.self, List.self, Remove.self, Log.self, Push.self, Upgrade.self]
    )

    struct Pair: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show a code the agterm iPhone app scans to pair, and confirm the phone that scans it.",
            discussion: """
            The code holds a throwaway login that sshd accepts for five minutes, only to ask for the phone's own key as \
            one restricted entry in ~/.ssh/authorized_keys; the first phone to do so uses it up. The phone is added only \
            once you confirm it here, after checking that the phone shows the same six digits; any other answer, no \
            answer within two minutes, or Ctrl-C declines it. Needs a terminal. Refused when sshd runs a ForceCommand for this user; a \
            ForceCommand matching only some client addresses cannot be seen here, so pair only through an sshd without one. \
            Only the sshd on the code's port is checked: any other sshd reading the same keys file must also honor the \
            code's command and refuse it tunnels. For an ssh server other than the system one, such as Homebrew's \
            OpenSSH, name it with --sshd and, when it runs with -f, its --sshd-config; pass --port when its port comes \
            from -p or a ListenAddress. Pairing checks the policy of the config named, so it must be the one the \
            listener runs, with no -o overriding it. With --json it needs no terminal: it prints one JSON event per \
            line and reads the answer, y or n, as a line on stdin; closing stdin cancels the code.
            """)
        @Option(help: "Address the phone dials, host or host:port ([IPv6]:port). Default: the Tailscale name, else this host's name.")
        var address: String?
        @Option(help: "ssh port the phone dials. Default: the port sshd reports, else 22.") var port: Int?
        @Option(help: "Absolute path of the sshd serving the code's port. Default: the system sshd.") var sshd: String?
        @Option(help: "Absolute path of the config that sshd runs with. Default: that sshd's own.") var sshdConfig: String?
        @Flag(help: "Also print the code as text, for a phone without a camera; it stays in the terminal's scrollback.")
        var showCode = false
        @Flag(help: "Print each step as a JSON line and read the answer on stdin, for a program pairing through ssh.")
        var json = false

        func validate() throws {
            if let port, !PairingSshd.ports.contains(port) { throw ValidationError("--port must be 1 to 65535") }
            if let address {
                guard let parsed = PairingAddress.parse(address) else {
                    throw ValidationError("--address must be one IP address or DNS name, with an optional :port")
                }
                if let port, let typed = parsed.port, typed != port { throw ValidationError("--port \(port) conflicts with port \(typed) in --address") }
            }
            if let sshd, let problem = PairingSshd.programProblem(sshd) { throw ValidationError("--sshd: \(problem)") }
            if let sshdConfig, let problem = PairingSshd.configProblem(sshdConfig) { throw ValidationError("--sshd-config: \(problem)") }
        }

        func run() throws {
            let identity = HostIdentity.current()
            let store = AuthorizedPhones(file: identity.defaultKeysFile)
            guard let redeemer = Bundle.main.executableURL?.resolvingSymlinksInPath().nativePath else {
                throw SocketClientError("cannot tell where agtermctl is installed")
            }
            var context = Context(identity: identity, store: store, redeemer: redeemer)
            let logs = PhonePairingLog.readers()
            context.outcome = { PhonePairingLog.last(for: $0, in: logs) }
            let output: (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
            guard json else { return try execute(context, output: output) }
            let input = PairInput.standardInput()
            context.wait = { try input.wait(seconds: 1) }
            context.answer = { input.line(until: $0) }
            do {
                try execute(context, output: output)
            } catch let error as SocketClientError {
                output(PhonePairEvent(.refused, reason: error.description).line)
                throw ExitCode.failure
            } catch is PairInput.Closed {
                throw ExitCode.failure
            }
        }

        /// Context is what a pairing touches, replaceable in tests: the host, its keys file, the redeem path and time.
        struct Context {
            let identity: HostIdentity
            let store: AuthorizedPhones
            let redeemer: String
            var now: () -> Date = Date.init
            /// wait pauses between reads of the invite's state; it throws to cancel the code.
            var wait: () throws -> Void = { Thread.sleep(forTimeInterval: 1) }
            var interrupted: (@escaping @Sendable () -> Void) -> Void = Pair.onInterrupt
            // the Windows CRT answers a nonzero flag, not 1
            var isTerminal: () -> Bool = { isatty(STDIN_FILENO) != 0 }
            /// answer reads one typed line, nil at end of input or once `deadline` passes.
            var answer: (_ deadline: Date) -> String? = { Pair.readAnswer(from: STDIN_FILENO, until: $0) }
            /// outcome is what `phone-pairing.log` says became of an invite's redeem, nil when it says nothing.
            var outcome: (Foundation.UUID) -> PhonePairingLog.Entry? = { _ in nil }
        }

        func execute(_ context: Context, output: (String) -> Void) throws {
            guard json || context.isTerminal() else {
                throw SocketClientError("phone pair asks you to confirm the phone, so it needs a terminal or --json")
            }
            var identity = context.identity
            if sshd != nil || sshdConfig != nil { identity = identity.serving(sshd: sshd ?? "sshd", config: sshdConfig) }
            let typed = address.flatMap(PairingAddress.parse)
            let dialed = typed?.host ?? identity.addresses().first ?? "localhost"
            let dialedPort = port ?? typed?.port ?? identity.config(address: dialed)?.ports.first ?? 22
            let invitation = identity.invite(address: dialed, port: dialedPort, store: context.store,
                                                     redeemer: context.redeemer, confirm: true, now: context.now())
            guard case let .issued(code, invite) = invitation else {
                if case .refused(let reason) = invitation { throw SocketClientError("no pairing code: \(reason)") }
                return
            }
            let store = context.store
            context.interrupted {
                do {
                    try store.removeInvite(invite.id)
                    try store.decline(invite.id)
                } catch {
                    FileHandle.standardError.write(Data((Self.stillValid(invite, error) + "\n").utf8))
                }
            }
            do {
                try show(code, invite, addresses: json ? identity.addresses() : [], output: output)
                try waitForPhone(invite, context, output: output)
            } catch {
                if context.now() < invite.expires {
                    do {
                        try store.removeInvite(invite.id)
                    } catch let removal {
                        FileHandle.standardError.write(Data((Self.stillValid(invite, removal) + "\n").utf8))
                    }
                }
                _ = try? store.decline(invite.id)
                if let failure = error as? AuthorizedPhones.Failure { throw SocketClientError(failure.message) }
                throw error
            }
        }

        static func stillValid(_ invite: PairingInvite, _ error: Error) -> String {
            let reason = (error as? AuthorizedPhones.Failure)?.message ?? error.localizedDescription
            return "could not remove the pairing code (\(reason)), so it stays valid until \(clock(invite.expires))"
        }

        private func show(_ code: PairingCode, _ invite: PairingInvite, addresses: [String], output: (String) -> Void) throws {
            if json {
                var event = PhonePairEvent(.code, expires: invite.expires)
                event.url = code.url
                event.addresses = addresses
                return output(event.line)
            }
            guard let qr = Self.terminalQR(code.url) else { throw SocketClientError("cannot draw the pairing code as a QR code") }
            output(qr.joined(separator: "\n"))
            if showCode { output(code.url) }
            output("""
            Scan this with the agterm app on your iPhone: tap Add a host.
            It connects to \(code.host) port \(code.port) as \(code.user).
            The first phone to scan it before \(Self.clock(invite.expires)) uses it up and waits for you to confirm it here. \
            Ctrl-C cancels it.
            """)
        }

        // an expired invite is removed, then read again: a phone that redeemed it just before the deadline still counts.
        // A code that ends with no phone takes its reason from the log, which the redeem writes just after the keys file
        private func waitForPhone(_ invite: PairingInvite, _ context: Context, output: (String) -> Void) throws {
            var unexplained = 0
            while true {
                let expired = context.now() >= invite.expires
                if expired { try context.store.removeInvite(invite.id) }
                let state = try context.store.inviteState(invite.id)
                if case .confirming(let pending) = state {
                    try confirm(pending, context, output: output)
                    return
                }
                if case .added(let phone) = state {
                    output(json ? PhonePairEvent(.added, name: phone.name).line : "added \(phone.name)")
                    return
                }
                let logged = expired || state == .gone ? context.outcome(invite.id) : nil
                if let logged, logged.outcome == .refused { return try refused(logged, output: output) }
                if expired {
                    guard json else { throw SocketClientError("the pairing code expired; run agtermctl phone pair again") }
                    return output(PhonePairEvent(.expired).line)
                }
                if state == .gone, logged != nil || unexplained >= Self.logWaits {
                    output(json ? PhonePairEvent(.closed).line : "the code ended without adding a phone")
                    return
                }
                if state == .gone { unexplained += 1 }
                try context.wait()
            }
        }

        static let logWaits = 2

        private func refused(_ entry: PhonePairingLog.Entry, output: (String) -> Void) throws {
            let reason = entry.reason ?? "the phone's request was refused"
            guard json else { throw SocketClientError("\(entry.name ?? "a phone") used the code and was refused: \(reason)") }
            output(PhonePairEvent(.refused, name: entry.name, reason: reason).line)
            throw ExitCode.failure
        }

        // the request stays inert until the answer: a decline, no answer and Ctrl-C all leave the phone out
        private func confirm(_ pending: PendingPhone, _ context: Context, output: (String) -> Void) throws {
            let digits = "\(pending.digits.prefix(3)) \(pending.digits.suffix(3))"
            if json {
                var event = PhonePairEvent(.confirm, name: pending.name, expires: pending.expires)
                event.digits = pending.digits
                output(event.line)
            } else {
                output("""
                \(pending.name) asks to pair. Check that the phone shows \(digits).
                Add it? Type y and Return to add it; any other answer declines (until \(Self.clock(pending.expires))):
                """)
            }
            let answer = context.answer(pending.expires)
            guard let answer, ["y", "yes"].contains(answer.trimmingCharacters(in: .whitespaces).lowercased()) else {
                try context.store.decline(pending.id)
                guard !json else { return output(PhonePairEvent(.declined, name: pending.name).line) }
                output(answer == nil ? "no answer: \(pending.name) was not added" : "declined: \(pending.name) was not added")
                return
            }
            switch try context.store.confirm(pending.id, now: context.now) {
            case .added(let phone): output(json ? PhonePairEvent(.added, name: phone.name).line : "added \(phone.name)")
            case .alreadyAdded(let phone): output(json ? PhonePairEvent(.added, name: phone.name).line : "\(phone.name) was already added")
            case .awaitingConfirmation: break
            }
        }

        /// readAnswer reads one line from `fd` without its newline: nil at end of input, past 64 bytes, or once
        /// `deadline` passes, so only a whole typed line can approve.
        static func readAnswer(from fd: Int32, until deadline: Date) -> String? {
            #if os(Windows)
            return windowsReadAnswer(from: fd, until: deadline)
            #else
            var line = Data()
            while true {
                let left = deadline.timeIntervalSinceNow
                guard left > 0 else { return nil }
                var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let count = poll(&ready, 1, Int32(min(left, 1) * 1000))
                if count < 0, errno != EINTR { return nil }
                guard count > 0 else { continue }
                var byte: UInt8 = 0
                let read = Foundation.read(fd, &byte, 1)
                if read < 0, errno == EINTR { continue }
                guard read == 1 else { return nil }
                if byte == 0x0A { return String(decoding: line, as: UTF8.self) }
                guard line.count < 64 else { return nil }
                line.append(byte)
            }
            #endif
        }

        /// terminalQR draws `text` as a QR code two modules per character, black on white whatever the terminal theme; nil
        /// when the text does not fit a QR code.
        static func terminalQR(_ text: String) -> [String]? {
            guard let qr = try? QRCode.encode(text: text, ecl: .medium) else { return nil }
            let quiet = 4
            let range = -quiet..<(qr.size + quiet)
            func dark(_ x: Int, _ y: Int) -> Bool { (0..<qr.size).contains(x) && (0..<qr.size).contains(y) && qr.getModule(x: x, y: y) }
            return stride(from: range.lowerBound, to: range.upperBound, by: 2).map { y in
                let row = range.map { x -> String in
                    switch (dark(x, y), dark(x, y + 1)) {
                    case (true, true): "█"
                    case (true, false): "▀"
                    case (false, true): "▄"
                    case (false, false): " "
                    }
                }
                return "\u{1B}[30;47m" + row.joined() + "\u{1B}[0m"
            }
        }

        static func clock(_ date: Date) -> String {
            date.formatted(Date.FormatStyle(date: .omitted, time: .shortened))
        }

        // ctrl-c and a hangup remove the invite before exiting, so a cancelled code stops working at once
        static func onInterrupt(_ cleanup: @escaping @Sendable () -> Void) {
            #if os(Windows)
            windowsOnInterrupt(cleanup)
            #else
            for number in [SIGINT, SIGTERM, SIGHUP] {
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler {
                    cleanup()
                    Foundation.exit(130)
                }
                source.resume()
                signalSources.append(source)
            }
            #endif
        }

        #if !os(Windows)
        nonisolated(unsafe) private static var signalSources: [DispatchSourceSignal] = []
        #endif
    }

    struct Redeem: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Install a pairing phone's key; run only by sshd as a pairing login's forced command.",
            shouldDisplay: false)
        @Argument(help: "The invite id.") var invite: String

        /// Request is what the phone sends on stdin: its public key line and its name.
        struct Request: Decodable {
            let key: String
            let name: String
        }

        static let inputLimit = 8192

        func run() throws {
            // a client that never finishes its request must not hold the invite's process open
            #if os(Windows)
            let input = try Self.windowsInput()
            #else
            alarm(15)
            let input = FileHandle.standardInput.readData(ofLength: Self.inputLimit + 1)
            // the write that follows is not interrupted: a signal between its temporary file and the rename leaves a copy
            alarm(0)
            #endif
            let store = AuthorizedPhones(file: HostIdentity.current().defaultKeysFile)
            try execute(store: store, input: input, log: .standard(), output: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) })
        }

        /// execute redeems with the request the phone sent and closed; `input` past `inputLimit` is refused unread. A
        /// request that needs the host's confirmation prints its digits first, then waits on this connection for the
        /// answer, checking every `pause`, and declines it itself once its deadline passes. How it ended goes to `log`,
        /// whose own failure changes nothing.
        func execute(store: AuthorizedPhones, input: Data, log: PhonePairingLog? = nil, now: @escaping () -> Date = Date.init,
                     pause: @escaping () -> Void = { Thread.sleep(forTimeInterval: 0.5) }, output: (String) -> Void) throws {
            var entry = PhonePairingLog.Entry(time: now(), invite: invite)
            do {
                entry.outcome = try redeem(store: store, input: input, entry: &entry, clock: (now, pause), output: output)
            } catch {
                entry.reason = String(describing: error)
                try? log?.append(entry)
                throw error
            }
            try? log?.append(entry)
            if entry.outcome == .declined { throw ExitCode(1) }
        }

        private func redeem(store: AuthorizedPhones, input: Data, entry: inout PhonePairingLog.Entry,
                            clock: (now: () -> Date, pause: () -> Void), output: (String) -> Void) throws -> PhonePairingLog.Outcome {
            guard let id = Foundation.UUID(uuidString: invite) else { throw SocketClientError("not an invite id: \(invite)") }
            guard input.count <= Self.inputLimit else { throw SocketClientError("the request is over \(Self.inputLimit) bytes") }
            guard let request = try? JSONDecoder().decode(Request.self, from: input) else {
                throw SocketClientError("expected {\"key\": ..., \"name\": ...} on stdin")
            }
            entry.name = AuthorizedPhones.cleanName(request.name)
            do {
                let key = try PhoneKey.parse(request.key)
                entry.key = PhonePairingLog.fingerprint(key)
                switch try store.redeem(id, key: key, name: request.name, now: clock.now) {
                case .added(let phone):
                    try output(json(["added": true, "phone": phoneObject(phone)]))
                    return .added
                case .alreadyAdded(let phone):
                    try output(json(["added": false, "phone": phoneObject(phone)]))
                    return .alreadyAdded
                case .awaitingConfirmation(let pending):
                    try output(json(["confirm": pending.digits, "expires": Int(pending.expires.timeIntervalSince1970)]))
                    return try waitForAnswer(pending, key: key, store: store, clock: clock, output: output)
                }
            } catch let refusal as PhoneKey.Refusal {
                throw SocketClientError(refusal.message)
            } catch let failure as AuthorizedPhones.Failure {
                throw SocketClientError(failure.message)
            }
        }

        // the request's own deadline plus a margin for the host's clock; a confirm that lands before the decline counts
        private func waitForAnswer(_ pending: PendingPhone, key: PhoneKey, store: AuthorizedPhones,
                                   clock: (now: () -> Date, pause: () -> Void), output: (String) -> Void) throws -> PhonePairingLog.Outcome {
            var declined = false
            while true {
                switch try store.confirmation(pending.id, key: key) {
                case .added(let phone):
                    try output(json(["added": true, "phone": phoneObject(phone)]))
                    return .added
                case .alreadyAdded(let phone):
                    try output(json(["added": false, "phone": phoneObject(phone)]))
                    return .alreadyAdded
                case .waiting where !declined:
                    if clock.now() >= pending.expires.addingTimeInterval(2) {
                        try store.decline(pending.id)
                        declined = true
                    } else {
                        clock.pause()
                    }
                case .waiting, .ended:
                    try output(json(["added": false, "confirmed": false]))
                    return .declined
                }
            }
        }

        private func json(_ object: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the phones whose keys agterm installed.")
        @Flag(help: "Print JSON.") var json = false

        func run() throws {
            try execute(phones: AuthorizedPhones(file: HostIdentity.current().defaultKeysFile), book: .standard(),
                        output: { print($0) })
        }

        func execute(phones: AuthorizedPhones, book: PhonePushBook, output: (String) -> Void) throws {
            let list: [AuthorizedPhone]
            do {
                list = try phones.list()
            } catch let failure as AuthorizedPhones.Failure {
                throw SocketClientError(failure.message)
            }
            if json {
                let pushed = try enrolled(phones: phones, book: book)
                let objects = list.map { phoneObject($0).merging(["push": pushed.contains($0.id)]) { $1 } }
                let data = try JSONSerialization.data(withJSONObject: objects, options: [.sortedKeys])
                output(String(decoding: data, as: UTF8.self))
            } else if list.isEmpty {
                output("no phones")
            } else {
                list.forEach { output("\($0.name)  paired \($0.paired)  \($0.id.uuidString.lowercased())") }
            }
        }

        private func enrolled(phones: AuthorizedPhones, book: PhonePushBook) throws -> Set<Foundation.UUID> {
            do {
                let entries = try book.entries()
                return Set(try phones.keys().filter { entries[$0.value.base64] != nil }.keys)
            } catch let failure as AuthorizedPhones.Failure {
                throw SocketClientError(failure.message)
            } catch let failure as PhonePushBook.Failure {
                throw SocketClientError(failure.message)
            }
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Remove a phone's key entry.",
            discussion: "New logins with that key stop; a connection already open ends when the phone closes it.")
        @Argument(help: "The phone's id, or its name when no other phone has it.") var phone: String

        func run() throws {
            try execute(phones: AuthorizedPhones(file: HostIdentity.current().defaultKeysFile), output: { print($0) })
        }

        func execute(phones: AuthorizedPhones, output: (String) -> Void) throws {
            do {
                let list = try phones.list()
                let byID = Foundation.UUID(uuidString: phone).flatMap { id in list.first { $0.id == id } }
                let named = list.filter { $0.name == phone }
                guard let target = byID ?? named.first else { throw SocketClientError("no phone \(phone)") }
                if byID == nil, named.count > 1 {
                    throw SocketClientError("several phones are named \(phone); remove one by id: "
                        + named.map { $0.id.uuidString.lowercased() }.joined(separator: ", "))
                }
                guard let removal = try phones.remove(target.id) else { throw SocketClientError("no phone \(phone)") }
                output("removed \(removal.phone.name)")
                if removal.keyRemainsElsewhere {
                    output("its key is still in \(phones.file.path) on a line agterm did not write, so it can still log in")
                }
            } catch let failure as AuthorizedPhones.Failure {
                throw SocketClientError(failure.message)
            }
        }
    }
}

extension Phone {
    struct Log: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show how the phones' pairing logins ended, refusals included.",
            discussion: """
            Each time a phone uses a pairing code, the host appends one line to phone-pairing.log in the agterm state \
            directory: the time (UTC), the code's invite id, the phone's name and key fingerprint, and whether it was \
            added, already added, declined or refused, with the reason. The file keeps the last 200 lines.
            """)
        @Flag(help: "Print JSON, one object per line.") var json = false
        @Option(help: "Show only the last N lines.") var lines: Int?

        func validate() throws {
            if let lines, lines < 1 { throw ValidationError("--lines must be at least 1") }
        }

        func run() throws {
            execute(log: .standard(), output: { print($0) })
        }

        func execute(log: PhonePairingLog, output: (String) -> Void) {
            let entries = log.entries().suffix(lines ?? Int.max)
            if json {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                return entries.forEach { output(String(decoding: (try? encoder.encode($0)) ?? Data(), as: UTF8.self)) }
            }
            guard !entries.isEmpty else { return output("no pairing logins in \(log.file.path)") }
            for entry in entries {
                let phone = [entry.name, entry.key].compactMap { $0 }.joined(separator: " ")
                output("\(entry.time)  \(entry.outcome.rawValue)  invite \(entry.invite)" + (phone.isEmpty ? "" : "  \(phone)")
                    + (entry.reason.map { ": \($0)" } ?? ""))
            }
        }
    }
}

extension Phone {
    struct Push: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "File or clear a paired phone's push registration; run by the agterm iPhone app.",
            discussion: """
            Reads the registration the push relay gave the phone from stdin and files it under the phone's key, so this \
            host can alert that phone when a session waits on you; filing is refused for a key that is not a paired \
            phone's. --clear drops the key's registration.
            """)
        @Option(help: "The phone's public key line.") var key: String
        @Flag(help: "Drop the phone's registration instead of filing one.") var clear = false

        static let inputLimit = 4096

        func run() throws {
            let input = clear ? Data() : FileHandle.standardInput.readData(ofLength: Self.inputLimit + 1)
            try execute(phones: AuthorizedPhones(file: HostIdentity.current().defaultKeysFile), book: .standard(), input: input,
                        output: { print($0) })
        }

        func execute(phones: AuthorizedPhones, book: PhonePushBook, input: Data, output: (String) -> Void) throws {
            guard input.count <= Self.inputLimit else { throw SocketClientError("the registration is over \(Self.inputLimit) bytes") }
            do {
                let phoneKey = try PhoneKey.parse(key)
                if clear {
                    try book.clear(phoneKey.base64)
                    return output("{\"push\":false}")
                }
                let registration = String(decoding: input, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                try book.set(registration, for: phoneKey, phones: phones)
                output("{\"push\":true}")
            } catch let refusal as PhoneKey.Refusal {
                throw SocketClientError(refusal.message)
            } catch let failure as PhonePushBook.Failure {
                throw SocketClientError(failure.message)
            }
        }
    }
}

extension Phone {
    struct Upgrade: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Give a paired phone's key line the current options; run by the agterm iPhone app.",
            discussion: "Prints changed or current. A key that is not a paired phone's is refused.",
            shouldDisplay: false)
        @Option(help: "The phone's public key line.") var key: String

        func run() throws {
            try execute(phones: AuthorizedPhones(file: HostIdentity.current().defaultKeysFile), output: { print($0) })
        }

        func execute(phones: AuthorizedPhones, output: (String) -> Void) throws {
            do {
                guard let upgrade = try phones.upgrade(try PhoneKey.parse(key)) else {
                    throw SocketClientError("this key is not a paired phone's")
                }
                output(upgrade.rawValue)
            } catch let refusal as PhoneKey.Refusal {
                throw SocketClientError(refusal.message)
            } catch let failure as AuthorizedPhones.Failure {
                throw SocketClientError(failure.message)
            }
        }
    }
}

private func phoneObject(_ phone: AuthorizedPhone) -> [String: Any] {
    ["id": phone.id.uuidString.lowercased(), "name": phone.name, "paired": phone.paired]
}
