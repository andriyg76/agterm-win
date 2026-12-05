import AgtermWinKit
import Foundation
import agtermCore

/// Work a local session hands to the Mac leading its pane, as agterm-linux b1445afb's
/// `ControlServer.openRemoteOverlay` does. The launch context carries the whole Windows command line a local overlay
/// would start (cmd.exe or wsl.exe), since the Mac's helper runs it here through `agtermctl session overlay run-job`.
extension NativeShell {
    func openRemoteOverlay(_ id: Foundation.UUID, _ open: NativeOverlay.Open) -> ControlResponse? {
        guard let session = locals.first(where: { $0.id == id }) else { return nil }
        let launch = NativeOverlay.launch(open.command, sessionCommandLine: session.commandLine, cwd: open.cwd,
                                          directory: session.directory)
        // the surface's own variables only: the helper starts from the ssh session's environment, and the frame is capped
        var environment = SurfaceEnvironment.session(sessionID: id, windowID: windowID, workspaceID: localStore.workspace(forSession: id)?.id,
                                                     socketPath: socketPath, programVersion: version, pane: nil, paneToken: nil)
        if let folder = Bundle.main.executableURL?.deletingLastPathComponent().path {
            environment["Path"] = folder + ";" + (ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "PATH" }?.value ?? "")
        }
        let context = OverlayLaunchContext(command: launch.commandLine,
                                           cwd: launch.directory ?? ProcessInfo.processInfo.environment["USERPROFILE"] ?? "C:\\",
                                           sessionEnvironment: environment)
        let options = ControlSessionOverlayOpenOptions(command: open.command, cwd: open.cwd, wait: open.wait, sizePercent: open.sizePercent,
                                                       backgroundColor: open.color, follow: open.follow)
        switch localStore.openRemoteOverlay(id, options: options, context: context) {
        case .notPresented: return nil
        case .slotTaken: return ControlResponse(ok: false, error: "overlay already open")
        case .paneMissing: return ControlResponse(ok: false, error: PaneOverlayError.paneNotVisible)
        case .pointsUnsupported: return ControlResponse(ok: false, error: OverlayPointError.remote)
        case .tooLarge: return ControlResponse(ok: false, error: OverlayResultError.tooLarge)
        case .opened:
            log("native shell: overlay over \(session.name) [\(id)] handed to the Mac leading it: \(launch.commandLine)")
            NativeOrigin.shared.scheduleOverlayJobExpiry(after: OverlayJobs.launchWindow)
            setNeedsRebuild()
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }
}

extension NativeShell {
    /// takeBackRemoteAsk shows here an ask the Mac it was handed to refused, as agterm-linux's `takeBackRemoteAsk`:
    /// in the window modal slot when its session is in view, else it ends.
    func takeBackRemoteAsk(forSession id: Foundation.UUID, owner: Int) {
        guard let ask = localStore.takeBackRemoteAsk(forSession: id, owner: owner) else { return }
        guard let session = localStore.session(withID: id), guiTargetShown(id), !pickController.modalPending,
              session.askPaneIdentity == nil || session.askTargetPane.map(session.rendersPane) == true,
              pickController.openAsk(ask.anchored(at: AskAnchor(sessionID: id, pane: session.askTargetPane,
                                                                paneIdentity: session.askPaneIdentity))) else {
            localStore.failHandback(forSession: id)
            return
        }
        session.releaseAsk()
        AskRegistry.shared.reassign(id: ask.id, to: .window(windowID))
        syncInteractions()
    }

    /// openWorkLocal is this window's place for work coming home from a Mac, for `AppStore.reconcileOpenWork`.
    var openWorkLocal: OpenWorkLocal {
        OpenWorkLocal(modal: { [weak self] _ in self.map { ($0.pickController, $0.windowID) } }, showsGuiAsk: { [weak self] session in
            guard let self else { return false }
            return guiTargetShown(session.id) && (session.askPaneIdentity == nil || session.askTargetPane.map(session.rendersPane) == true)
        })
    }
}
