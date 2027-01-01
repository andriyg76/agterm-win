import Foundation
import agtermCore

/// The `session.overlay.*` surface for local and connected catalog sessions, in the Mac's wording and reply shapes.
extension NativeControl {
    static func overlay(_ request: ControlRequest, host: NativeControlHost) async -> ControlResponse {
        let args = request.args
        if let refusal = overlayRefusal(request) { return failure(refusal) }
        // a page's outcome outlives the page, its session and its window, so `--page` names no session
        if request.cmd == .sessionOverlayResult, let page = args?.page {
            guard let id = UUID(uuidString: page) else { return failure(OverlayHtmlError.invalidPageID) }
            guard let outcome = HtmlPageOutcomes.shared.outcome(for: id) else { return failure(OverlayHtmlError.unknownPage) }
            return ControlResponse(ok: true, result: ControlResult(pageOutcome: outcome))
        }
        let id: UUID
        switch resolve(request.target, host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(let resolved): id = resolved
        }
        let slot: OverlaySlot
        if host.isServerSession(id) {
            guard host.isConnectedServerSession(id) else { return failure(NativeOverlay.serverDisconnectedRefusal) }
            let state = host.serverOverlayState(for: id) ?? (nil, nil)
            let page = host.serverPageOverlay(for: id)
            slot = OverlaySlot(program: state.overlay, exitCode: state.exitCode, page: page?.page,
                               pageHidden: page?.hidden ?? false)
        } else if let session = host.localStore.session(withID: id) {
            // a review over another session goes home rather than closing, as on a Mac
            if request.cmd == .sessionOverlayClose, let closed = await host.localStore.closeVisit(over: id) {
                host.reviewChanged(id, opened: false)
                return closed
            }
            var program = session.programOverlayActive ? NativeOverlay(sizePercent: session.overlaySizePercent, wait: session.overlayWait) : nil
            program?.hidden = session.overlayHidden
            let page = session.htmlOverlayActive ? session.htmlOverlay : nil
            slot = OverlaySlot(program: program, exitCode: session.overlayExitCode, page: page, pageHidden: page != nil && session.overlayHidden,
                               remote: session.remoteOverlays.slot(nil) != nil)
        } else {
            return failure("no such session: \(id.uuidString)")
        }
        let done = ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        if request.cmd == .sessionOverlayPage { return await readPage(id, slot: slot, visibleText: args?.visibleText == true, host: host) }
        switch request.cmd {
        case .sessionOverlayOpen:
            if slot.pageHidden || slot.program?.hidden == true { return failure(OverlayVisibilityError.hidden) }
            if slot.occupied { return failure("overlay already open") }
            switch ControlOverlayOpen.parse(command: args?.command ?? "", args: args) {
            case .failure(let reason): return failure(reason.message)
            case .success(let source):
                if let source {
                    guard pageSupported(source) else { return failure(NativeOverlay.pageRefusal) }
                    let esc = args?.esc.flatMap(PageEscape.init)
                    if args?.esc != nil {
                        guard source.kind == .url else { return failure(OverlayHtmlError.escRequiresURL) }
                        guard esc != nil else { return failure(OverlayHtmlError.escValue) }
                    }
                    if args?.fileDrops == true, args?.url == nil || args?.javascript != true || args?.chromeless != true {
                        return failure(OverlayHtmlError.fileDropsRequires)
                    }
                    if let path = source.pdfPath, case .failure(let refusal) = PdfPage.check(path: path) {
                        return failure("session.overlay.open: \(refusal)")
                    }
                    // Settings' shared web page profile opens every --url page as --persistent, and an --html page on the
                    // same saved store (PageOverlayFrame)
                    var persistent = args?.persistent ?? false
                    if case .url = source, host.webPagesShared { persistent = true }
                    let savedStore: Bool = switch source {
                    case .url: persistent
                    case .file: host.webPagesShared
                    default: false
                    }
                    // a Mac's persistent page gets no store while it is cleared
                    if savedStore, host.browserClearing { return failure(BrowserClearError.clearing) }
                    let page = HtmlOverlay(source: source, navigation: args?.navigation ?? false, javascript: args?.javascript ?? false,
                                           acceptFiles: args?.acceptFiles ?? false, fileDrops: args?.fileDrops ?? false,
                                           chromeless: args?.chromeless ?? false, persistent: persistent,
                                           browse: args?.browse ?? false, esc: esc, textLog: source.textPath == nil ? nil : textLog(args))
                    if let handed = host.openRemotePage(id, page, sizePercent: args?.sizePercent, color: args?.color,
                                                        follow: args?.follow == true) { return handed }
                    host.openPageOverlay(id, page, sizePercent: args?.sizePercent)
                    if args?.follow == true { host.followSession(id) }
                    return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, pageID: page.id.uuidString))
                } else {
                    let open = NativeOverlay.Open(command: args?.command ?? "", cwd: args?.cwd, wait: args?.wait == true,
                                                  sizePercent: args?.sizePercent, background: NativeOverlay.background(args?.color),
                                                  color: args?.color, follow: args?.follow == true)
                    // the Mac showing it follows, not this window
                    if let handed = host.openRemoteOverlay(id, open) { return handed }
                    host.openOverlay(id, open)
                }
                if args?.follow == true { host.followSession(id) }
                return done
            }
        case .sessionOverlaySubmit:
            // a page handed to the Mac leading the session is answered here, as macOS answers one it handed
            if slot.remote {
                if let refusal = host.localStore.submitHtmlOverlay(id, pane: nil, value: args?.value ?? "") { return failure(refusal.message) }
                return done
            }
            guard let page = slot.page else { return failure(slot.program == nil ? OverlayHtmlError.noOverlay : OverlayHtmlError.notHtml) }
            // the outcome is recorded first, so the close's own dismissal finds the page answered
            HtmlPageOutcomes.shared.settle(page.id, like: ControlHtmlPageOutcome(pageID: page.id.uuidString, outcome: .submitted, value: args?.value))
            host.closeOverlay(id)
            return done
        case .sessionOverlayResult:
            if let session = host.localStore.session(withID: id) { return session.overlayResult(pane: nil) }
            if slot.page != nil { return failure(OverlayHtmlError.noResult) }
            if slot.program != nil { return failure(OverlayResultError.stillRunning) }
            guard let code = slot.exitCode else { return failure(OverlayResultError.noResult) }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, exitCode: code))
        default:
            break
        }
        if let page = slot.page {
            switch request.cmd {
            case .sessionOverlayClose:
                host.closeOverlay(id)
            case .sessionOverlayResize:
                host.resizeOverlay(id, sizePercent: args?.full == true ? nil : args?.sizePercent)
            case .sessionOverlayText, .sessionOverlayCopy:
                return failure(OverlayHtmlError.noRead)
            case .sessionOverlayHide, .sessionOverlayShow, .sessionOverlayToggle:
                let hidden = request.cmd == .sessionOverlayHide || request.cmd == .sessionOverlayToggle && !slot.pageHidden
                host.setOverlayHidden(id, hidden)
                // a page session's page is its content and stays on screen, as the Mac answers (upstream 728aacec0)
                let text = host.localStore.session(withID: id)?.content == .page ? "shown" : hidden ? "hidden" : "shown"
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, text: text))
            case .sessionOverlayNavigate:
                // overlayRefusal has checked `to`
                if let refusal = host.navigatePage(id, HtmlNavigation(rawValue: args?.to ?? "") ?? .back) { return failure(refusal) }
            case .sessionOverlayReload:
                if let refusal = host.reloadPage(id, current: args?.current ?? false) { return failure(refusal) }
            default:
                break
            }
            return done
        }
        if slot.remote {
            switch request.cmd {
            case .sessionOverlayClose:
                host.localStore.closeRemoteOverlay(id, pane: nil)
            case .sessionOverlayResize:
                if host.localStore.resizeRemoteOverlay(id, sizePercent: args?.full == true ? nil : args?.sizePercent) == false {
                    return failure(OverlayResultError.viewerGone)
                }
            case .sessionOverlayHide, .sessionOverlayShow, .sessionOverlayToggle:
                // a page shown on the presenting Mac is asked to change; a program there is refused
                let mode: OverlayVisibilityMode = request.cmd == .sessionOverlayHide ? .hide : request.cmd == .sessionOverlayShow ? .show : .toggle
                let wasHidden = host.localStore.session(withID: id)?.remoteOverlays.slot(nil)?.page?.hidden ?? false
                if let refusal = host.localStore.applyOverlayVisibility(id, pane: nil, mode: mode) { return failure(refusal.message) }
                let hidden = mode == .hide || mode == .toggle && !wasHidden
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, text: hidden ? "hidden" : "shown"))
            case .sessionOverlayNavigate, .sessionOverlayReload, .sessionOverlayText, .sessionOverlayCopy:
                return failure(host.localStore.session(withID: id)?.remoteOverlays.slot(nil)?.page != nil
                               ? OverlayHtmlError.remotePage : OverlayResultError.shownElsewhere)
            default:
                return failure(OverlayResultError.shownElsewhere)
            }
            return done
        }
        guard let overlay = slot.program else { return failure("no overlay") }
        switch request.cmd {
        case .sessionOverlayNavigate, .sessionOverlayReload:
            return failure(OverlayHtmlError.notHtml)
        case .sessionOverlayClose:
            host.closeOverlay(id)
        case .sessionOverlayResize:
            host.resizeOverlay(id, sizePercent: args?.full == true ? nil : args?.sizePercent)
        case .sessionOverlayText:
            guard let screen = host.overlayScreen(of: id) else { return failure("overlay not realized") }
            return ControlResponse(ok: true, result: ControlResult(text: text(screen.lines, rows: screen.rows, all: args?.all == true, last: args?.lines)))
        case .sessionOverlayCopy:
            guard let selection = host.overlaySelection(of: id), !selection.isEmpty else { return failure("no selection") }
            return ControlResponse(ok: true, result: ControlResult(text: selection))
        case .sessionOverlayHide, .sessionOverlayShow, .sessionOverlayToggle:
            let hidden = request.cmd == .sessionOverlayHide || request.cmd == .sessionOverlayToggle && !overlay.hidden
            host.setOverlayHidden(id, hidden)
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, text: hidden ? "hidden" : "shown"))
        default:
            break
        }
        return done
    }

    /// readPage is `session.overlay.page` (upstream #1285): read only where the page renders, so one shown on another
    /// device, which carries that device's logins, is refused rather than relayed.
    private static func readPage(_ id: UUID, slot: OverlaySlot, visibleText: Bool, host: NativeControlHost) async -> ControlResponse {
        if slot.remote {
            let elsewhere = host.localStore.session(withID: id)?.remoteOverlays.slot(nil)?.page != nil
            return failure(elsewhere ? OverlayHtmlError.pageElsewhere : OverlayHtmlError.notHtml)
        }
        guard let page = slot.page else { return failure(slot.program == nil ? OverlayHtmlError.noOverlay : OverlayHtmlError.notHtml) }
        if let refusal = OverlayPageRead.refusal(page) { return failure(refusal) }
        guard let outcome = await host.readPage(id, visibleText: visibleText) else { return failure(OverlayHtmlError.notRealized) }
        return OverlayPageRead.response(outcome, session: id, visibleText: visibleText)
    }

    private struct OverlaySlot {
        var program: NativeOverlay?
        var exitCode: Int?
        var page: HtmlOverlay?
        var pageHidden: Bool
        /// remote is a program this window handed to the Mac leading the session's pane.
        var remote = false
        var occupied: Bool { program != nil || page != nil || remote }
    }

    static func pageSupported(_ source: HtmlSource) -> Bool {
        switch source {
        case .file, .url, .image, .markdown, .text, .pdf: return true
        default: return false
        }
    }

    /// overlayRefusal checks what needs no session, in the order the Mac's dispatcher does.
    private static func overlayRefusal(_ request: ControlRequest) -> String? {
        let args = request.args
        if args?.pane != nil {
            return request.cmd == .sessionOverlayResize ? PaneOverlayError.resizeUnsupported : NativeOverlay.paneRefusal
        }
        if args?.width != nil || args?.height != nil { return NativeOverlay.pointsRefusal }
        switch request.cmd {
        case .sessionOverlayOpen:
            // upstream 0.51's, each refused until Windows draws it (#992)
            for (option, given) in [("--folder", args?.folder != nil), ("--session", args?.session != nil), ("--ctrl-tab", args?.ctrlTab == true)] where given {
                return ControlActionsUnsupported.message("session.overlay.open \(option)")
            }
            if args?.command?.isEmpty != false, args?.html == nil, args?.url == nil,
               args?.image == nil, args?.markdownFile == nil, args?.textFile == nil, args?.pdf == nil {
                return "session.overlay.open requires a command"
            }
            if let color = args?.color, !WatermarkConfig.isValidColorHex(color) { return "invalid color: \(color) (#rrggbb)" }
            if let percent = args?.sizePercent, !(1...100).contains(percent) { return "session.overlay.open: --size-percent must be 1...100" }
        case .sessionOverlayResize:
            let full = args?.full == true, percent = args?.sizePercent
            if full, percent != nil { return "session.overlay.resize: --full is mutually exclusive with --size-percent" }
            if !full, percent == nil { return "session.overlay.resize requires --size-percent, --width/--height or --full" }
            if let percent, !(1...100).contains(percent) { return "session.overlay.resize: --size-percent must be 1...100" }
        case .sessionOverlaySubmit:
            if args?.value == nil { return OverlayHtmlError.submitValue }
        case .sessionOverlayNavigate:
            if args?.to.flatMap(HtmlNavigation.init(rawValue:)) == nil { return OverlayHtmlError.navigation }
        case .sessionOverlayText:
            if args?.all == true, args?.lines != nil { return "--all and --lines are exclusive" }
            if let lines = args?.lines, lines <= 0 { return "--lines must be positive" }
        default:
            break
        }
        return nil
    }
}