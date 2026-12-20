import ArgumentParser
import agtermCore
import Foundation

/// `agtermctl remote key` issues keys whose forced command is agterm-sh on a Windows host (#753). Like `phone`, it edits
/// this user's own `~/.ssh/authorized_keys` through `RemoteKeys` and never opens the control socket.
extension Remote {
    struct Key: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Keys that reach this Windows host as an agterm remote without changing sshd's DefaultShell.",
            discussion: """
            A key added here runs agterm-sh.exe as its forced command, so a client using it gets agterm's POSIX shim while \
            every other key keeps the default shell. OpenSSH for Windows hands every session on one connection the first \
            session's command, so the key serves only clients that open a connection per command, such as agterm for \
            Windows. A phone or a Mac shares one connection and needs sshd's DefaultShell set to agterm-sh.exe.
            """,
            subcommands: [Add.self, List.self, Remove.self])

        struct Add: ParsableCommand {
            static let configuration = CommandConfiguration(
                abstract: "Add a public key whose forced command is this install's agterm-sh.exe, and print the line written.")
            @Option(help: "A label for the key. Default: the key's comment.") var name: String?
            @Option(help: "A file holding the public key line, such as id_ed25519.pub.") var publicKey: String?
            @Flag(help: "Read the public key line from stdin.") var stdin = false

            func validate() throws {
                guard (publicKey == nil) != !stdin else { throw ValidationError("give exactly one of --public-key and --stdin") }
            }

            func run() throws {
                #if os(Windows)
                guard let shim = SshdShell.installedAgtermSh() else {
                    throw SocketClientError("no agterm-sh.exe found beside agtermctl, in agterm-server's install or in agterm's")
                }
                let text: String
                if let publicKey {
                    guard let data = FileManager.default.contents(atPath: publicKey) else { throw SocketClientError("cannot read \(publicKey)") }
                    text = String(decoding: data, as: UTF8.self)
                } else {
                    text = String(decoding: FileHandle.standardInput.readData(ofLength: 16384), as: UTF8.self)
                }
                let identity = HostIdentity.current()
                try execute(keys: RemoteKeys(file: identity.defaultKeysFile), text: text, shim: shim,
                            refusal: { Self.refusal(identity, file: $0) }, output: { print($0) })
                #else
                throw SocketClientError("remote key add is for a Windows host: a macOS or Linux host runs a client's commands "
                    + "with its own shell, so any key reaches agterm there")
                #endif
            }

            /// refusal says why sshd would not run the key's command from `file`: another keys file, or a ForceCommand.
            static func refusal(_ identity: HostIdentity, file: URL) -> String? {
                let config = identity.config()
                if let force = config?.forceCommand { return "sshd runs ForceCommand \(force) for \(identity.user), which replaces a key's command" }
                return identity.keysFileRefusal(file, config: config)
            }

            func execute(keys: RemoteKeys, text: String, shim: String, refusal: (URL) -> String?, output: (String) -> Void) throws {
                if let refusal = refusal(keys.file) { throw SocketClientError(refusal) }
                do {
                    let key = try SSHPublicKey.parse(text)
                    switch try keys.add(key, name: name ?? key.comment, shim: shim) {
                    case .added(let entry):
                        output(RemoteKeys.line(entry, blob: key.blob))
                        output("added \(entry.name) to \(keys.file.path); it serves agterm for Windows clients, not a phone or a Mac")
                    case .alreadyAdded(let entry):
                        output("this key is already added as \(entry.name) (\(entry.id.uuidString.lowercased()))")
                    }
                } catch let failure as RemoteKeys.Failure {
                    throw SocketClientError(failure.message)
                } catch let failure as AuthorizedPhones.Failure {
                    throw SocketClientError(failure.message)
                }
            }
        }

        struct List: ParsableCommand {
            static let configuration = CommandConfiguration(abstract: "List the keys remote key add installed.")
            @Flag(help: "Print JSON.") var json = false

            func run() throws {
                try execute(keys: RemoteKeys(file: HostIdentity.current().defaultKeysFile), output: { print($0) })
            }

            func execute(keys: RemoteKeys, output: (String) -> Void) throws {
                let list: [RemoteKey]
                do {
                    list = try keys.list()
                } catch let failure as AuthorizedPhones.Failure {
                    throw SocketClientError(failure.message)
                }
                if json {
                    let objects = list.map { ["id": $0.id.uuidString.lowercased(), "name": $0.name, "added": $0.added, "type": $0.type,
                                              "command": $0.command, "shim": $0.shim] }
                    output(String(decoding: try JSONSerialization.data(withJSONObject: objects, options: [.sortedKeys]), as: UTF8.self))
                } else if list.isEmpty {
                    output("no remote keys")
                } else {
                    list.forEach { output("\($0.name)  added \($0.added)  \($0.type)  \($0.id.uuidString.lowercased())") }
                }
            }
        }

        struct Remove: ParsableCommand {
            static let configuration = CommandConfiguration(
                abstract: "Remove a key remote key add installed.",
                discussion: "New logins with that key stop; a connection already open goes on until the client closes it.")
            @Argument(help: "The key's id, or its name when no other key has it.") var key: String

            func run() throws {
                try execute(keys: RemoteKeys(file: HostIdentity.current().defaultKeysFile), output: { print($0) })
            }

            func execute(keys: RemoteKeys, output: (String) -> Void) throws {
                do {
                    let list = try keys.list()
                    let byID = Foundation.UUID(uuidString: key).flatMap { id in list.first { $0.id == id } }
                    let named = list.filter { $0.name == key }
                    if byID == nil, named.count > 1 {
                        throw SocketClientError("several keys are named \(key); remove one by id: "
                            + named.map { $0.id.uuidString.lowercased() }.joined(separator: ", "))
                    }
                    guard let target = byID ?? named.first, let removed = try keys.remove(target.id) else {
                        throw SocketClientError("no remote key \(key)")
                    }
                    output("removed \(removed.name)")
                } catch let failure as AuthorizedPhones.Failure {
                    throw SocketClientError(failure.message)
                }
            }
        }
    }
}
