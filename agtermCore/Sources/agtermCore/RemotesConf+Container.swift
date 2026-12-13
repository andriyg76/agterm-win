import Foundation

/// A docker record's `create`: the container is made from its image when missing and started when stopped, through
/// the record's own docker (on this PC, or on its `on` record's host).
extension RemotesConf {
    public enum ContainerOutcome: Equatable, Sendable {
        case ready, started, created, recreated
    }

    public struct ContainerFailure: Error, Equatable, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// containerNames are the docker records with `create`, which Recreate Container offers.
    public var containerNames: [String] { records.filter { $0.kind == .docker && $0.create != nil }.map(\.name) }

    /// Run is a command runner: its success and its combined output.
    public typealias Run = (_ argv: [String]) throws -> (succeeded: Bool, output: Data)

    /// dockerCommand is `words` run by `record`'s docker: locally, or through its `on` record's transport as one quoted line.
    public func dockerCommand(_ record: Record, _ words: [String]) -> [String]? {
        let program = record.parts.over(resolved(.docker)).program ?? "docker"
        guard let on = record.on else { return [program] + words }
        guard let host = self.record(named: on), case .success(let argv) = self.argv(host) else { return nil }
        return RemoteCommands(entries: [.init(name: host.name, argv: argv, line: 0)]).invocation(for: host.name, [program] + words)
    }

    /// runWords are `docker run`'s arguments for `record`'s container, named after its target; `-it` keeps an image whose own
    /// command is a shell running.
    public static func runWords(_ record: Record, _ create: Create) -> [String] {
        ["run", "-dit", "--name", record.target] + create.mounts.flatMap { ["-v", $0] } + create.ports.flatMap { ["-p", $0] }
            + create.env.flatMap { ["-e", $0] } + create.args + [create.image]
    }

    /// ensureContainer makes `record`'s container run: nothing when it runs, `docker start` when stopped, `docker run`
    /// when missing; `recreate` removes it first. nil for a record without `create`.
    public func ensureContainer(_ record: Record, recreate: Bool = false, run: Run) throws -> ContainerOutcome? {
        guard record.kind == .docker, let create = record.create else { return nil }
        func docker(_ words: [String]) throws -> (succeeded: Bool, output: String) {
            guard let argv = dockerCommand(record, words) else { throw ContainerFailure("remote '\(record.name)' names no usable on record") }
            let result = try run(argv)
            return (result.succeeded, RemoteCommands.outputText(result.output).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if recreate {
            _ = try docker(["rm", "-f", record.target])
        } else {
            let state = try docker(["inspect", "-f", "{{.State.Running}}", record.target])
            if state.succeeded, state.output == "true" { return .ready }
            if state.succeeded {
                let started = try docker(["start", record.target])
                guard started.succeeded else { throw ContainerFailure("docker start \(record.target) failed: \(started.output)") }
                return .started
            }
        }
        let made = try docker(Self.runWords(record, create))
        guard made.succeeded else { throw ContainerFailure("docker run for \(record.target) failed: \(made.output)") }
        return recreate ? .recreated : .created
    }
}
