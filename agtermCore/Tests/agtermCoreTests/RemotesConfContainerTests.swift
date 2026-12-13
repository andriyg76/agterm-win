import Foundation
import Testing
@testable import agtermCore

struct RemotesConfContainerTests {
    private static let text = """
    [remote.box]
    docker = 'box'
    create.image = 'ubuntu:24.04'
    create.mounts = ['C:\\src:/src']
    create.ports = ['8080:3000']
    create.env = ['TZ=UTC']
    create.args = '--init'

    [remote.app]
    docker = 'app'
    on = 'work'
    create.image = 'node:22'

    [remote.work]
    ssh = 'work'

    [remote.plain]
    docker = 'plain'
    """

    private final class Docker {
        var state: String?
        var failRun = false
        var calls: [[String]] = []

        func run(_ argv: [String]) -> (succeeded: Bool, output: Data) {
            calls.append(argv)
            let words = argv.last.map { $0.contains(" ") ? $0.split(separator: " ").map(String.init) : argv } ?? argv
            switch words.dropFirst().first {
            case "inspect": return (state != nil, Data((state ?? "Error: No such object").utf8))
            case "run": return (!failRun, Data((failRun ? "pull access denied" : "abc123").utf8))
            default: return (true, Data())
            }
        }
    }

    private func conf() throws -> RemotesConf {
        let (conf, diagnostics) = RemotesConf.parse(Self.text)
        #expect(diagnostics.isEmpty)
        return conf
    }

    @Test func runWordsCreateTheContainerFromTheRecord() throws {
        let box = try #require(try conf().record(named: "box"))
        #expect(RemotesConf.runWords(box, try #require(box.create)) == [
            "run", "-dit", "--name", "box", "-v", "C:\\src:/src", "-p", "8080:3000", "-e", "TZ=UTC", "--init", "ubuntu:24.04",
        ])
    }

    @Test func aContainerOnAnSshHostIsManagedThroughThatHost() throws {
        let conf = try conf()
        let app = try #require(conf.record(named: "app"))
        #expect(conf.dockerCommand(app, ["start", "app"]) == ["ssh", "work", "'docker' 'start' 'app'"])
    }

    @Test(arguments: [("true" as String?, RemotesConf.ContainerOutcome.ready, 1), ("false", .started, 2), (nil, .created, 2)])
    func ensureStartsOrCreatesOnlyWhatIsNeeded(state: String?, outcome: RemotesConf.ContainerOutcome, calls: Int) throws {
        let conf = try conf(), docker = Docker()
        docker.state = state
        #expect(try conf.ensureContainer(try #require(conf.record(named: "box")), run: docker.run) == outcome)
        #expect(docker.calls.count == calls)
    }

    @Test func recreateRemovesTheContainerFirst() throws {
        let conf = try conf(), docker = Docker()
        docker.state = "true"
        #expect(try conf.ensureContainer(try #require(conf.record(named: "box")), recreate: true, run: docker.run) == .recreated)
        #expect(docker.calls.first == ["docker", "rm", "-f", "box"] && docker.calls.last?[1] == "run")
    }

    @Test func aFailedRunReportsDockersMessage() throws {
        let conf = try conf(), docker = Docker()
        docker.failRun = true
        #expect(throws: RemotesConf.ContainerFailure("docker run for box failed: pull access denied")) {
            try conf.ensureContainer(try #require(conf.record(named: "box")), run: docker.run)
        }
    }

    @Test func aRecordWithoutCreateIsLeftAlone() throws {
        let conf = try conf(), docker = Docker()
        #expect(try conf.ensureContainer(try #require(conf.record(named: "plain")), run: docker.run) == nil)
        #expect(docker.calls.isEmpty)
    }
}
