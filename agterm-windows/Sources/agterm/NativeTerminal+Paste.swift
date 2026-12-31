import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// NativePasteOffer is one paste or drop: core's offer, whose precedence and route every entry point shares, and the
/// Windows paths of the files it names, which a pane on this PC is given as they are.
struct NativePasteOffer: Sendable {
    let offer: PasteOffer
    let paths: [String]

    init(files: [String]) {
        paths = files
        offer = PasteOffer(urls: files.map { URL(fileURLWithPath: $0) })
    }

    init(text: String?, image: Data?) {
        paths = []
        offer = PasteOffer(text: text, image: image)
    }

    /// clipboard reads the clipboard as a paste takes it: files, else text, else an image, encoded as PNG only then.
    static func clipboard(owner: HWND?) -> NativePasteOffer? {
        guard OpenClipboard(owner) else { return nil }
        defer { CloseClipboard() }
        if let handle = GetClipboardData(UINT(CF_HDROP)), let drop = HDROP(bitPattern: UInt(bitPattern: handle)) {
            let files = paths(drop)
            if !files.isEmpty { return NativePasteOffer(files: files) }
        }
        if let handle = GetClipboardData(UINT(CF_UNICODETEXT)), let pointer = GlobalLock(handle) {
            defer { GlobalUnlock(handle) }
            let text = String(decodingCString: pointer.assumingMemoryBound(to: UInt16.self), as: UTF16.self)
            if !text.isEmpty { return NativePasteOffer(text: text, image: nil) }
        }
        var length: Int32 = 0
        guard let bytes = nt_clipboard_png(&length) else { return nil }
        defer { nt_free_bytes(bytes) }
        return NativePasteOffer(text: nil, image: Data(bytes: bytes, count: Int(length)))
    }

    /// paths are the files a drop or a copy in Explorer names, in its order.
    static func paths(_ drop: HDROP) -> [String] {
        (0..<DragQueryFileW(drop, 0xFFFF_FFFF, nil, 0)).map { index in
            var buffer = [WCHAR](repeating: 0, count: Int(DragQueryFileW(drop, index, nil, 0)) + 1)
            DragQueryFileW(drop, index, &buffer, UINT(buffer.count))
            return String(decodingCString: buffer, as: UTF16.self)
        }
    }
}

/// NativePasteOutcome is how a paste ended, or the copy it still waits on.
enum NativePasteOutcome {
    /// finished carries nil once pasted, else why nothing was.
    case finished(String?)
    case copying(Task<String?, Never>)

    var reason: String? {
        get async {
            switch self {
            case .finished(let reason): reason
            case .copying(let task): await task.value
            }
        }
    }
}

extension NativeTerminal {
    static let stillCopying = "a paste is still copying"
    private static let notRunning = "no program runs in this pane"
    private static let paneChanged = "the pane changed while the paste was copying"

    /// paste inserts `paste` as upstream's one seam does: text and this PC's files go in as they are; an image is saved
    /// here, and files or an image for a program running on another host are copied there first, their paths pasted
    /// once the copy answers. Progress and a failure show over the pane's row.
    func paste(_ paste: NativePasteOffer) -> NativePasteOutcome {
        if let refusal = inputRefusal?() { return .finished(refusal) }
        if pasteCopying { return .finished(Self.stillCopying) }
        let origin = pasteOrigin?()
        let relay = pasteRelay?()
        switch paste.offer.route(onOrigin: origin != nil) {
        case .asIs:
            let text = paste.paths.isEmpty ? paste.offer.asIsText : TerminalInput.droppedPaths(paste.paths, wsl: runsInWSL)
            guard let text else { return .finished(nil) }
            return .finished(insertPasted(text) ? nil : Self.notRunning)
        case .stageHere, .sendToOrigin:
            pasteCopying = true
            let hud = pasteHud?()
            if let origin { hud?.progress(L10n.t("paste.copyingTo", ["host": origin])) }
            let wsl = runsInWSL
            return .copying(Task { @MainActor [weak self] in
                let result = await Task.detached(priority: .userInitiated) { Self.transfer(paste.offer, origin: origin, relayWindow: relay, wsl: wsl) }.value
                guard let self else { return Self.notRunning }
                pasteCopying = false
                let reason: String?
                switch result {
                case .success(let text):
                    reason = pasteOrigin?() != origin ? Self.paneChanged : insertPasted(text) ? nil : Self.notRunning
                case .failure(let failure):
                    reason = failure.reason
                }
                if let reason { hud?.fail(reason) } else { hud?.close() }
                return reason
            })
        }
    }

    /// refusePaste shows why a paste did nothing, over the pane's row.
    func refusePaste(_ reason: String) {
        pasteHud?().fail(reason)
    }

    /// transfer is the text a copied paste inserts: an image saved on this PC, else the files or the image copied to
    /// `origin`, their paths quoted for that origin's shell.
    nonisolated private static func transfer(_ offer: PasteOffer, origin: String?, relayWindow: Foundation.UUID?,
                                             wsl: Bool) -> Result<String, NativePasteFailure> {
        guard let origin else {
            return NativePasteTransfer.stageImage(offer).map { TerminalInput.droppedPaths([$0], wsl: wsl) }
        }
        return NativePasteTransfer.send(offer, to: origin, relayWindow: relayWindow).map { paths in
            // a Windows origin's shell reads Windows quoting; any other's, a POSIX shell's
            if paths.contains(where: WirePath.isDrive) { return TerminalInput.droppedPaths(paths, wsl: false) }
            if case .image = offer.action { return ShellEscape.path(paths[0]) }
            return offer.insertText(filePaths: paths) ?? ""
        }
    }
}

/// NativePasteTransfer places a paste's files or image where a program or a page's bridge can open them, for a pane's
/// paste and an accepting page alike; it blocks, so it runs off the main thread.
enum NativePasteTransfer {
    /// stageImage saves an image offer on this PC and answers its Windows path.
    static func stageImage(_ offer: PasteOffer) -> Result<String, NativePasteFailure> {
        guard case .image(let image) = offer.action else { return .failure(NativePasteFailure(reason: "nothing to paste")) }
        return Result { try PasteStaging().stage(image: image, name: PasteOffer.imageName(at: Date())) }
            .map(localPath)
            .mapError { NativePasteFailure(reason: PasteStaging.reason(for: $0)) }
    }

    /// send copies the offer's files or image to `origin` through its `agtermctl paste receive` and answers the paths
    /// there, one per file or one for the image; a Windows origin's, which name a drive, with backslashes. `relayWindow`
    /// names the relayed window (#763) whose host `origin` hands the paste on to.
    static func send(_ offer: PasteOffer, to origin: String, relayWindow: Foundation.UUID? = nil) -> Result<[String], NativePasteFailure> {
        let image: Data? = if case .image(let data) = offer.action { data } else { nil }
        do {
            let entries = try image.map { try PasteBundle.entries(image: $0, name: PasteOffer.imageName(at: Date())) }
                ?? PasteBundle.entries(files: offer.fileURLs)
            let bundle = try PasteBundle.temporaryFile(entries)
            defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
            let reply = PasteStaging.Reply(result: try receive(bundle, on: origin, relayWindow: relayWindow, bytes: entries.reduce(Int64(0)) { $0 + $1.header.size }))
            guard let paths = reply.paths else { return .failure(NativePasteFailure(reason: reply.error ?? "the paste could not be copied")) }
            guard paths.count == (image == nil ? offer.fileURLs.count : 1) else {
                return .failure(NativePasteFailure(reason: "the origin answered for a different paste"))
            }
            // typed into the origin's shell, so a Windows origin's `C:/x` stays its own; its `/C:/x` is taken too
            let typed = paths.map { WirePath.local(windows: $0) }
            guard typed.contains(where: WirePath.isDrive) else { return .success(typed) }
            return .success(typed.map { $0.replacingOccurrences(of: "/", with: "\\") })
        } catch {
            return .failure(NativePasteFailure(reason: PasteStaging.reason(for: error)))
        }
    }

    /// receive runs `origin`'s `agtermctl paste receive` with `bundle` on its stdin, ended after 15 seconds plus one per
    /// megabyte as on a Mac.
    private static func receive(_ bundle: URL, on origin: String, relayWindow: Foundation.UUID?, bytes: Int64) throws -> RemoteCommandResult {
        let command = try RemoteSession.pasteReceiveCommand(host: origin, relayWindow: relayWindow)
        let process = try RemoteHost(name: origin).start(command, input: bundle, captureErrors: true)
        process.closeInput()
        let deadline = 15 + Double(bytes) / 1_000_000
        DispatchQueue.global().asyncAfter(deadline: .now() + deadline) { if process.isRunning { process.terminate() } }
        let stdout = process.readToEnd()
        let stderr = process.readErrorsToEnd()
        process.waitUntilExit()
        return RemoteCommandResult(status: process.terminationStatus, stdout: String(decoding: stdout, as: UTF8.self),
                                   stderr: RemoteCommands.outputText(stderr))
    }

    private static func localPath(_ path: String) -> String {
        let url = URL(fileURLWithPath: path)
        return (url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? path).replacingOccurrences(of: "/", with: "\\")
    }
}

struct NativePasteFailure: Error, Sendable {
    let reason: String
}
