import Foundation
import Testing
@testable import AgtermWinKit
import agtermCore

/// The tray icon's picture, tooltip and menu, as the #948 mock-ups have them.
struct ServerTrayTests {
    private let two = [ControlServerClient(address: "192.0.2.4", device: "iphone", catalogs: 1, sessions: 1, since: 0),
                       ControlServerClient(address: "192.0.2.5", device: nil, catalogs: 1, sessions: 0, since: 0)]

    @Test func runningWithAnUpdate() {
        let status = ServerTrayStatus(state: .running(sessions: 4, clients: two), version: "0.50.0", update: "0.50.1")

        #expect(ServerTray.icon(status) == .update)
        #expect(ServerTray.title(status) == "agterm-server 0.50.0")
        #expect(ServerTray.summary(status) == "Running · 4 sessions · 2 connected")
        #expect(ServerTray.tooltip(status) == "agterm-server: running · 0.50.1 available")
        #expect(ServerTray.menu(status, signIn: true, agtermInstalled: true)
            == [[.open, .pair, .update("0.50.1")], [.restart, .stop], [.signIn(true), .openAgterm, .openLog], [.quit(serverRuns: true)]])
        #expect(ServerTray.label(.quit(serverRuns: true)) == "&Quit the icon\tserver keeps running")
    }

    @Test func stopNamesWhoLosesTheConnectionAndKeepsTheSessions() {
        let status = ServerTrayStatus(state: .running(sessions: 4, clients: two), version: "0.50.0")

        #expect(ServerTray.stopQuestion(status) == """
            2 connected now lose the connection: iPhone (192.0.2.4) and a device (192.0.2.5).

            The 4 sessions keep running. When the server starts again it takes them back, and agterm on a Mac connects again by itself.

            Until then no phone or Mac reaches this PC's sessions. Signing out of Windows or restarting it still ends them.
            """)
    }

    @Test func theWindowSaysTheStateAndWhatHoldsItBack() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let started = Date(timeIntervalSince1970: 1_798_000_000) // 2026-12-23 04:26 UTC
        let running = ServerTrayStatus(state: .running(sessions: 4, clients: two), version: "0.50.0", since: started)

        #expect(ServerTray.window(running, now: started.addingTimeInterval(3600), timeZone: utc)
            == ServerTray.Window(heading: "Running", detail: "0.50.0 · since 04:26 · 4 sessions", note: nil))
        #expect(ServerTray.window(ServerTrayStatus(state: .failed(reason: "exited with code 1"), version: "0.50.0"))
            == ServerTray.Window(heading: "Failed to start", detail: "Version 0.50.0 · exited with code 1", note: nil))
        #expect(ServerTray.window(ServerTrayStatus(state: .agtermServes, version: "0.50.0")).note?.hasPrefix("agterm on this PC already serves") == true)
        #expect(ServerTray.clientLine(two[1], now: Date(timeIntervalSince1970: 0), timeZone: utc) == "Device · 192.0.2.5 · since 00:00")
    }

    // the notification's text has 255 characters at most and its title 63
    @Test func theIntroductionFitsTheNotificationAndSaysWhenTheServerIsStopped() {
        let running = ServerTray.introduction(ServerTrayStatus(state: .running(sessions: 1, clients: []), version: "0.50.0"))
        let stopped = ServerTray.introduction(ServerTrayStatus(state: .stopped, version: "0.50.0"))

        #expect(running.title.utf16.count <= 63 && stopped.text.utf16.count <= 255)
        #expect(!running.text.contains("stopped") && stopped.text.hasPrefix("The server is stopped"))
    }

    @Test func theWindowFollowsWindowsAppMode() {
        #expect(!ServerTray.chrome(light: true).isDark)
        #expect(ServerTray.chrome(light: false).isDark)
    }

    @Test func stopAsksNothingOfAnIdleServer() {
        #expect(ServerTray.stopQuestion(ServerTrayStatus(state: .running(sessions: 0, clients: []), version: "0.50.0")) == nil)
    }

    @Test func runningWithNobodyConnected() {
        let status = ServerTrayStatus(state: .running(sessions: 1, clients: []), version: "0.50.0")

        #expect(ServerTray.icon(status) == .running)
        #expect(ServerTray.tooltip(status) == "agterm-server: running · 1 session")
    }

    @Test func stoppedWithoutAgterm() {
        let status = ServerTrayStatus(state: .stopped, version: "0.50.0")

        #expect(ServerTray.icon(status) == .stopped)
        #expect(ServerTray.tooltip(status) == "agterm-server: stopped")
        #expect(ServerTray.menu(status, signIn: true, agtermInstalled: false)
            == [[.open, .start, .pair], [.signIn(true), .openLog], [.quit(serverRuns: false)]])
    }

    @Test func aFailedStartOffersAnotherAndPointsAtTheDetails() {
        let status = ServerTrayStatus(state: .failed(reason: "agterm-server exited with code 0x1"), version: "0.50.0")

        #expect(ServerTray.icon(status) == .failed)
        #expect(ServerTray.tooltip(status) == "agterm-server: failed to start · open for details")
        #expect(ServerTray.menu(status, signIn: false, agtermInstalled: false).first == [.open, .start, .pair])
    }

    // agterm holds the state, so a server started now would exit on the lock: the menu offers no start
    @Test func agtermServingOffersNoStart() {
        let status = ServerTrayStatus(state: .agtermServes, version: "0.50.0")

        #expect(ServerTray.summary(status) == "agterm on this PC serves the sessions")
        #expect(!ServerTray.menu(status, signIn: true, agtermInstalled: true).joined().contains(.start))
    }

    @Test func aStartOrStopUnderWayOffersNeither() {
        for state in [ServerTrayStatus.State.starting, .stopping] {
            let items = ServerTray.menu(ServerTrayStatus(state: state, version: "0.50.0"), signIn: true, agtermInstalled: false).joined()
            #expect(!items.contains(.start) && !items.contains(.stop) && !items.contains(.restart))
        }
    }
}

/// What the icon makes of the socket and the processes.
struct ServerTrayWindowLabelTests {
    // the window's skin draws its buttons' text as it is: an "&" would show on screen
    @Test func theWindowsLabelsCarryNoMnemonic() {
        for label in ServerTray.WindowLabel.allCases {
            #expect(!label.rawValue.contains("&"), "\(label)")
        }
    }
}

struct ServerTrayProbeTests {
    @Test func aServerThatAnswersIsRunningWithItsSessionsAndViewers() throws {
        let tree = try JSONDecoder().decode(ControlTree.self, from: Data(#"{"workspaces":[]}"#.utf8))
        var treeResult = ControlResult(tree: tree)
        treeResult.clients = nil
        var clients = ControlResult()
        clients.clients = [ControlServerClient(address: "192.0.2.4", device: nil, catalogs: 1, sessions: 0, since: 0)]
        let reading = ServerTrayProbe.read(socket: "s", serverRuns: true, agtermRuns: false, lastFailure: nil) { request in
            switch request.cmd {
            case .version: ControlResponse(ok: true, result: ControlResult(app: AppIdentity(version: "0.50.0")))
            case .tree: ControlResponse(ok: true, result: treeResult)
            case .serverClients: ControlResponse(ok: true, result: clients)
            default: nil
            }
        }

        #expect(reading.version == "0.50.0")
        #expect(reading.state == .running(sessions: 0, clients: clients.clients!))
    }

    @Test(arguments: [
        (true, false, String?.none, ServerTrayStatus.State.starting),
        (false, true, nil, .agtermServes),
        (false, false, "exited with code 0x1", .failed(reason: "exited with code 0x1")),
        (false, false, nil, .stopped),
    ])
    func aServerThatDoesNotAnswer(_ serverRuns: Bool, _ agtermRuns: Bool, _ failure: String?, _ state: ServerTrayStatus.State) {
        let reading = ServerTrayProbe.read(socket: "s", serverRuns: serverRuns, agtermRuns: agtermRuns, lastFailure: failure) { _ in nil }

        #expect(reading.state == state)
    }

    // a server stopped from outside the icon shows as stopped at the next look at its process, not after a poll
    @Test func aRunningServerWhoseProcessEndedIsStoppedAtOnce() {
        let running = ServerTrayStatus.State.running(sessions: 2, clients: [])

        #expect(ServerTrayProbe.gone(shown: running, serverRuns: false, agtermRuns: false, lastFailure: nil) == .stopped)
        #expect(ServerTrayProbe.gone(shown: .starting, serverRuns: false, agtermRuns: true, lastFailure: nil) == .agtermServes)
        #expect(ServerTrayProbe.gone(shown: running, serverRuns: true, agtermRuns: false, lastFailure: nil) == nil)
        #expect(ServerTrayProbe.gone(shown: .stopped, serverRuns: false, agtermRuns: false, lastFailure: nil) == nil)
    }
}
