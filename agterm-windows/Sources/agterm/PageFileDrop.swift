import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// PageFileDrop hands a page opened with `--accept-files` the paths of its drops and pastes, never their contents, as the
/// Mac's `HtmlOverlayFileDrop` does: a gesture is taken only while the page's wait is ready, its paths are valid where the
/// page's bridge runs (this PC, or `origin` for a server's page, which they are copied to first), and a newer wait or a
/// close drops a copy still in flight.
@MainActor
final class PageFileDrop {
    private let origin: String?
    private let relayWindow: Foundation.UUID?
    private let owner: HWND?
    private let deliver: (String) -> Void
    private let refuse: (String) -> Void
    private var wait: Int?
    // a gesture answers only the wait that admitted it, so whatever ends or replaces that wait moves this on
    private var generation = 0
    private var busy = false

    /// `deliver` runs a script in the page; `refuse` shows why a gesture delivered nothing.
    init(origin: String?, relayWindow: Foundation.UUID? = nil, owner: HWND?, deliver: @escaping (String) -> Void,
         refuse: @escaping (String) -> Void) {
        self.origin = origin
        self.relayWindow = relayWindow
        self.owner = owner
        self.deliver = deliver
        self.refuse = refuse
    }

    /// take answers whether `json` was the page's files message, acting on it when it was.
    func take(_ json: String) -> Bool {
        guard let message = WindowsPageFiles.message(fromJSON: json) else { return false }
        switch message {
        case .wait(let id):
            retire(WindowsPageFiles.changed)
            wait = id
            log("page files: wait \(id) armed")
        case .gesture(let kind, let x, let y, let paths):
            gesture(kind, x: x, y: y, paths: paths)
        }
        return true
    }

    func close() {
        retire("page closed")
    }

    private func gesture(_ kind: WindowsPageFiles.Kind, x: Double?, y: Double?, paths: [String]) {
        // a drop's files are the page's own; a paste reads the clipboard here, files or an image as a pane takes them
        let offer: NativePasteOffer? = switch kind {
        case .drop: paths.isEmpty ? nil : NativePasteOffer(files: paths)
        case .paste: NativePasteOffer.clipboard(owner: owner)
        }
        // text and links never reach here; what else is neither files nor an image is refused as a pane refuses it
        guard let offer, offer.offer.route(onOrigin: true) == .sendToOrigin else {
            log("page files: \(kind.rawValue) offered neither files nor an image")
            _ = MessageBeep(UINT(MB_OK))
            return
        }
        guard let id = wait, !busy else {
            log(.warn, "page files: \(kind.rawValue) refused, wait \(wait.map(String.init) ?? "none"), busy \(busy)")
            return refuse(WindowsPageFiles.notReady)
        }
        log("page files: \(kind.rawValue) taken for wait \(id)")
        busy = true
        let started = generation
        let origin = origin, relayWindow = relayWindow
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Self.paths(offer, origin: origin, relayWindow: relayWindow) }.value
            guard let self, started == generation else { return }
            busy = false
            switch result {
            case .success(let paths):
                wait = nil
                deliver(WindowsPageFiles.deliverScript(id: id, paths: paths, kind: kind, x: x, y: y))
            case .failure(let failure):
                log(.warn, "page files: \(kind.rawValue) failed: \(failure.reason)")
                refuse(failure.reason)
            }
        }
    }

    /// paths are where the page's bridge opens the offer: this PC's files as they are and an image saved here, or both
    /// copied to `origin`.
    nonisolated private static func paths(_ paste: NativePasteOffer, origin: String?,
                                          relayWindow: Foundation.UUID?) -> Result<[String], NativePasteFailure> {
        if let origin { return NativePasteTransfer.send(paste.offer, to: origin, relayWindow: relayWindow) }
        return paste.paths.isEmpty ? NativePasteTransfer.stageImage(paste.offer).map { [$0] } : .success(paste.paths)
    }

    private func retire(_ reason: String) {
        generation += 1
        busy = false
        guard let previous = wait else { return }
        wait = nil
        deliver(WindowsPageFiles.retireScript(id: previous, reason: reason))
    }
}
