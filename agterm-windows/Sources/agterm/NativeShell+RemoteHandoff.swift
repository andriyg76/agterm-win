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
                                           cwd: WirePath.toWire(launch.directory ?? ProcessInfo.processInfo.environment["USERPROFILE"] ?? "C:\\"),
                                           sessionEnvironment: environment)
        let options = ControlSessionOverlayOpenOptions(command: open.command, cwd: open.cwd.map(WirePath.toWire), wait: open.wait, sizePercent: open.sizePercent,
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
    /// openRemotePage hands a local session's page to the Mac leading its pane, as agterm-linux b1445afb's
    /// `ControlActions+FilePages` does; the Mac reads a file page's files back over `session.overlay.page.serve`.
    func openRemotePage(_ id: Foundation.UUID, _ overlay: HtmlOverlay, sizePercent: Int?, color: String?, follow: Bool) -> ControlResponse? {
        guard locals.contains(where: { $0.id == id }) else { return nil }
        // an attached Mac without `page.accept` would hand WebKit an image dropped on the page, its contents included
        if overlay.acceptFiles, let session = localStore.session(withID: id), let recipient = localStore.pageRecipient(session, pane: nil),
           localStore.presentationHub?.supports(PresentationHub.pageAcceptKind, owner: recipient) != true {
            return ControlResponse(ok: false, error: OverlayHtmlError.acceptRemote)
        }
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: sizePercent, backgroundColor: color,
                                                       follow: follow, page: overlay.source, navigation: overlay.navigation,
                                                       javascript: overlay.javascript, acceptFiles: overlay.acceptFiles, fileDrops: overlay.fileDrops,
                                                       chromeless: overlay.chromeless,
                                                       persistent: overlay.persistent, browse: overlay.browse, esc: overlay.esc, textLog: overlay.textLog)
        switch localStore.openRemotePage(id, overlay: overlay, options: options) {
        case .local: return nil
        case .slotTaken: return ControlResponse(ok: false, error: "overlay already open")
        case .paneMissing: return ControlResponse(ok: false, error: PaneOverlayError.paneNotVisible)
        case .unsupported: return ControlResponse(ok: false, error: OverlayHtmlError.presenter)
        case .loopback: return ControlResponse(ok: false, error: OverlayHtmlError.remoteLoopback)
        case .tooLarge: return ControlResponse(ok: false, error: OverlayHtmlError.remoteTooLarge)
        case .pointsUnsupported: return ControlResponse(ok: false, error: OverlayPointError.remote)
        case .opened:
            if overlay.source.kind != .url { NativeOrigin.shared.schedulePageClaimExpiry(after: AppStore.pageClaimWindow) }
            setNeedsRebuild()
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, pageID: overlay.id.uuidString))
        }
    }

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
