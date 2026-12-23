import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// NativeUpdates is agterm-win's Sparkle: Help ▸ Check for Updates…, the scheduled check, `update.check`, the update
/// dialog and the title bar's update button, over the install channel's source (`WindowsUpdates`).
/// AGTERM_WIN_UPDATE_CHANNEL and AGTERM_WIN_UPDATE_FEED stand in for the channel file and GitHub in integration cases.
@MainActor
final class NativeUpdates {
    static let shared = NativeUpdates()

    let channel: WindowsUpdates.Channel?
    private let feed: URL
    private(set) var flow = UpdateFlow()
    /// offer is the find waiting on the user, behind the title-bar button or an open dialog.
    private var offer: (version: String, action: WindowsUpdates.Action)?
    private var dialogShown = false
    private var tick: DispatchSourceTimer?
    #if arch(arm64)
    private let arch = "arm64"
    #else
    private let arch = "x64"
    #endif

    private init() {
        let environment = ProcessInfo.processInfo.environment
        let folder = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()
        let file = environment["AGTERM_WIN_UPDATE_CHANNEL"] ?? (try? String(contentsOf: folder.appendingPathComponent("channel"), encoding: .utf8))
        channel = WindowsUpdates.Channel.read(file, packaged: environment["AGTERM_WIN_UPDATE_CHANNEL"] == nil && nt_is_packaged() != 0)
        feed = environment["AGTERM_WIN_UPDATE_FEED"].flatMap(URL.init(string:)) ?? WindowsUpdates.feed
        log("updates: channel \(channel?.rawValue ?? "none"), \(channel?.asksStore == true ? "Store" : feed.absoluteString), current \(current)")
    }

    var available: Bool { channel != nil }

    /// current is this build's own version, the one stage.ps1 recorded, not the agterm-server it ships.
    var current: String { appBuildInfo(serverVersion: NativeApp.version).version }

    var status: ControlUpdateStatus? { channel.map(NativeApp.settings.updates.status(channel:)) }

    /// offeredVersion is the find waiting on the user, which About offers as well.
    var offeredVersion: String? { offer?.version }

    /// showsButton is a scheduled find the title bar announces, as macOS's gentle reminder.
    var showsButton: Bool { flow.reminderPending }

    // MARK: schedule

    /// launched marks the first launch and asks about automatic checks on the second, as Sparkle does, then keeps the
    /// daily schedule.
    func launched() {
        guard available else { return }
        if !NativeApp.settings.updates.launchedBefore {
            NativeApp.settings.updates.launchedBefore = true
            NativeApp.saveSettings()
        } else if NativeApp.settings.updates.asksPermission {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.askPermission() } }
        }
        // a dispatch timer on the main queue, which the Win32 loop drains; a Foundation Timer needs RunLoop.main, which
        // nothing runs on Windows. AGTERM_WIN_UPDATE_TICK (seconds) shortens it for the integration case.
        let seconds = ProcessInfo.processInfo.environment["AGTERM_WIN_UPDATE_TICK"].flatMap(Double.init) ?? 15 * 60
        let tick = DispatchSource.makeTimerSource(queue: .main)
        tick.schedule(deadline: .now() + seconds, repeating: seconds)
        tick.setEventHandler { MainActor.assumeIsolated { NativeUpdates.shared.checkIfDue(tick: true) } }
        tick.resume()
        self.tick = tick
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { MainActor.assumeIsolated { self.checkIfDue() } }
    }

    private func askPermission() {
        let titles = ["Check Automatically", "Don't Check"]
        ask(caption: "agterm", instruction: "Check for updates automatically?",
            content: "Should agterm-win automatically check for updates? You can always check for updates manually from the Help menu.",
            buttons: titles) { [self] picked in
            NativeApp.settings.updates.automaticChecks = picked == 0
            NativeApp.saveSettings()
            log("updates: automatic checks \(picked == 0 ? "on" : "off")")
            checkIfDue()
        }
    }

    private func checkIfDue(tick: Bool = false) {
        guard flow.phase == .idle, NativeApp.settings.updates.checkDue(now: Date().timeIntervalSince1970) else { return }
        if tick { log("updates: a check fell due on the schedule tick") }
        flow.reserveCheck()
        fetch { [self] result in
            switch result {
            case .success(let found?) where NativeApp.settings.updates.offers(found.version, userInitiated: false):
                offer = found
                let iconShown = NativeApp.shells.contains { UpdateFlow.iconCanShow(elementShown: !$0.settings.interface.hidden.contains(.updates), toolbarMode: $0.settings.interface.toolbar) && !$0.fullscreen }
                let dialog = UpdateFlow.sparkleShowsScheduledUpdate(iconShown: iconShown, immediateFocus: false)
                flow.updateFound(sparkleShows: dialog)
                log("updates: scheduled check found \(found.version)\(dialog ? "" : ", shown in the title bar")")
                if dialog { present() } else { refreshTitleBars() }
            case .success:
                flow.updateCycleEnded()
            case .failure(let error):
                log(.warn, "updates: scheduled check failed: \(error.text)")
                flow.updateCycleEnded()
            }
        }
    }

    // MARK: checks

    /// checkFromMenu is Check for Updates… and the title-bar button: an offer waiting comes up again, a running check is
    /// left alone, and a new check reports up to date or its failure, as Sparkle's own window does.
    func checkFromMenu() {
        guard available else { return }
        switch UpdateCheck.decide(phase: flow.phase, sparkleCanCheck: true) {
        case .busy: return
        case .focus:
            flow.reminderEnded()
            refreshTitleBars()
            present()
        case .probe:
            flow.reserveCheck()
            fetch { [self] result in
                switch result {
                case .success(let found?):
                    offer = found
                    flow.updateFound(sparkleShows: true)
                    present()
                case .success(nil):
                    flow.updateCycleEnded()
                    message(WindowsUpdates.upToDate, WindowsUpdates.upToDateText(current: current), icon: MB_ICONINFORMATION)
                case .failure(let error):
                    flow.updateCycleEnded()
                    message("Update Error", "The update check failed: \(error.text)", icon: MB_ICONWARNING)
                }
            }
        }
    }

    /// checkFromControl answers `update.check`: an offer waiting comes up, else a check whose find opens the dialog; a
    /// skipped version is not offered, and no-update and failure only reply, as on macOS.
    func checkFromControl() async -> ControlResponse {
        let host = UpdateCheck.hostName
        guard available else { return UpdateCheck.refusal(UpdateCheck.noFeed) }
        switch UpdateCheck.decide(phase: flow.phase, sparkleCanCheck: true) {
        case .busy:
            return UpdateCheck.refusal(UpdateCheck.busy)
        case .focus:
            flow.reminderEnded()
            refreshTitleBars()
            DispatchQueue.main.async { MainActor.assumeIsolated { self.present() } }
            return UpdateCheck.focusReply(host: host)
        case .probe:
            flow.reserveCheck()
            let result = await withCheckedContinuation { continuation in fetch { continuation.resume(returning: $0) } }
            switch result {
            case .success(let found?) where NativeApp.settings.updates.offers(found.version, userInitiated: false):
                offer = found
                flow.updateFound(sparkleShows: true)
                DispatchQueue.main.async { MainActor.assumeIsolated { self.present() } }
                return UpdateCheck.reply(.found(version: found.version), host: host)
            case .success:
                flow.updateCycleEnded()
                return UpdateCheck.reply(.none, host: host)
            case .failure(let error):
                flow.updateCycleEnded()
                return UpdateCheck.reply(.failed(error.text), host: host)
            }
        }
    }

    struct Failure: Error {
        let text: String
    }

    /// fetch asks the channel's source off the main thread and records the check's time; it finds only a newer version.
    private func fetch(_ done: @escaping @MainActor (Result<(version: String, action: WindowsUpdates.Action)?, Failure>) -> Void) {
        guard let channel else { return }
        let feed = feed, current = current, arch = arch
        let owner = NativeApp.front?.window.map { UInt(bitPattern: $0) }
        DispatchQueue.global().async {
            let result: Result<(version: String, action: WindowsUpdates.Action)?, Failure>
            if channel.asksStore {
                var version = [UInt16](repeating: 0, count: 64)
                let outcome = nt_store_update(owner.flatMap { UnsafeMutableRawPointer(bitPattern: $0) }, 0, &version, Int32(version.count))
                switch outcome {
                case 1: result = .success((String(decodingCString: version, as: UTF16.self), .store))
                case 0: result = .success(nil)
                default: result = .failure(Failure(text: "the Store did not answer"))
                }
            } else {
                switch Self.download(feed) {
                case .failure(let failure): result = .failure(failure)
                case .success(let data):
                    if let release = WindowsUpdates.Release.parse(data) {
                        result = .success(WindowsUpdates.isNewer(release.version, than: current)
                            ? (release.version, WindowsUpdates.action(channel: channel, release: release, arch: arch)) : nil)
                    } else {
                        result = .failure(Failure(text: "the release feed could not be read"))
                    }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    NativeApp.settings.updates.lastCheck = Date().timeIntervalSince1970
                    NativeApp.saveSettings()
                    switch result {
                    case .success(let found): log("updates: \(channel.rawValue) check: \(found.map { "found \($0.version)" } ?? "up to date")")
                    case .failure(let error): log(.warn, "updates: \(channel.rawValue) check failed: \(error.text)")
                    }
                    done(result)
                }
            }
        }
    }

    // MARK: dialog

    /// present shows the offer's dialog once; its answer acts, waits for the next check, or skips the version.
    private func present() {
        guard let offer, !dialogShown else { return }
        dialogShown = true
        let text = WindowsUpdates.dialogText(version: offer.version, current: current, action: offer.action)
        // Esc and the close box remind later, the dialog's second button
        ask(caption: "Software Update", instruction: text.instruction, content: text.content,
            buttons: WindowsUpdates.dialogButtons(offer.action), cancel: 1) { [self] picked in
            dialogShown = false
            let answer = WindowsUpdates.answer(button: picked)
            log("updates: \(offer.version) answered \(answer)")
            self.offer = nil
            flow.updateCycleEnded()
            refreshTitleBars()
            switch answer {
            case .later: break
            case .skip:
                NativeApp.settings.updates.skippedVersion = offer.version
                NativeApp.saveSettings()
            case .act: act(offer.action, version: offer.version)
            }
        }
    }

    private func act(_ action: WindowsUpdates.Action, version: String) {
        switch action {
        case .command(let line):
            NativeTerminal.writeClipboard(Array(line.utf16) + [0], owner: NativeApp.front?.window)
        case .page(let url):
            ShellExecuteW(nil, Array("open".utf16) + [0], Array(url.absoluteString.utf16) + [0], nil, nil, SW_SHOWNORMAL)
        case .store:
            let owner = NativeApp.front?.window.map { UInt(bitPattern: $0) }
            DispatchQueue.global().async {
                let outcome = nt_store_update(owner.flatMap { UnsafeMutableRawPointer(bitPattern: $0) }, 1, nil, 0)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        log("updates: Store install of \(version) ended \(outcome)")
                        if outcome < 0 { self.message("Update Error", "The Store could not install agterm-win \(version).", icon: MB_ICONWARNING) }
                    }
                }
            }
        case .install(let installer, let name, let checksum):
            install(installer, name: name, checksum: checksum, version: version)
        }
    }

    /// install downloads the setup.exe beside its `.sha256`, checks it and runs its wizard, which closes agterm-win; the
    /// notice bar says what is happening meanwhile.
    private func install(_ installer: URL, name: String, checksum: URL, version: String) {
        notice = NoticeBar.Message(source: "updates", text: "Downloading agterm-win \(version)…", severity: .progress)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-win-update")
        DispatchQueue.global().async {
            var failure: String?
            let file = folder.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: file)
            switch (Self.download(checksum), Self.download(installer, to: file)) {
            case (.failure(let error), _), (_, .failure(let error)): failure = error.text
            case (.success(let recorded), .success):
                if let digest = Self.sha256(file), WindowsUpdates.checksumMatches(String(decoding: recorded, as: UTF8.self), digest: digest) {
                    let opened = ShellExecuteW(nil, Array("open".utf16) + [0], Array(file.path.utf16) + [0],
                                               Array("/CHANNEL=github".utf16) + [0], nil, SW_SHOWNORMAL)
                    if Int(bitPattern: opened) <= 32 { failure = "the installer did not start" }
                } else {
                    failure = "\(name) does not match its sha256"
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    log(.outcome(failure == nil), "updates: install of \(version) \(failure.map { "failed: \($0)" } ?? "started \(file.path)")")
                    self.notice = failure.map {
                        NoticeBar.Message(source: "updates", text: "agterm-win \(version) was not installed: \($0)", severity: .error, actions: [.openLog])
                    }
                }
            }
        }
    }

    /// notice is the download's line in every window's notice bar.
    private(set) var notice: NoticeBar.Message? {
        didSet { NativeApp.shells.forEach { $0.layout() } }
    }

    // MARK: helpers

    private func refreshTitleBars() {
        NativeApp.shells.forEach {
            $0.invalidateTitleBar()
            $0.updateTips()
        }
    }

    /// ask shows the question over the front window and runs `then` with the picked button's index; a dismissal picks
    /// `cancel`, else the last button.
    private func ask(caption: String, instruction: String, content: String, buttons: [String], cancel: Int? = nil,
                     then: @escaping (Int) -> Void) {
        let ids = buttons.indices.map { "button\($0)" }
        let dialog = AppDialog(caption: caption, title: instruction, message: content,
                               buttons: zip(ids, buttons).map { ControlAskButton(id: $0, label: $1) },
                               cancelID: cancel.map { ids[$0] })
        AppDialogs.present(dialog, owner: NativeApp.front?.window) { answer in
            then(answer.buttonID.flatMap(ids.firstIndex(of:)) ?? cancel ?? buttons.count - 1)
        }
    }

    private func message(_ title: String, _ text: String, icon: Int32) {
        AppDialogs.present(AppDialog.notice("\(title)\n\n\(text)", caption: "Software Update"), owner: NativeApp.front?.window)
    }

    nonisolated private static let system32 = (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\System32\\"

    /// download fetches `url` with the curl.exe every Windows has, as `agtermctl server install` does, into `file` or memory;
    /// only https leaves the machine, a test feed may be a file URL.
    nonisolated private static func download(_ url: URL, to file: URL? = nil) -> Result<Data, Failure> {
        var arguments = ["--fail", "--silent", "--show-error", "--location", "--max-filesize", "536870912",
                         "--user-agent", "agterm-win", "--header", "Accept: application/vnd.github+json"]
        if url.scheme == "https" { arguments += ["--proto", "=https", "--proto-redir", "=https"] }
        if let file { arguments += ["--output", file.path] }
        let line = ([system32 + "curl.exe"] + arguments + [url.absoluteString]).map(WindowsCommandLine.quoted).joined(separator: " ")
        guard let process = try? HiddenProcess(commandLine: line, captureErrors: true) else { return .failure(Failure(text: "curl.exe did not start")) }
        process.closeInput()
        let output = process.readToEnd()
        let errors = String(decoding: process.readErrorsToEnd(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            return .failure(Failure(text: errors.isEmpty ? "curl exited \(process.terminationStatus)" : errors))
        }
        return .success(output)
    }

    /// sha256 asks certutil for the file's digest, the one line of 64 hex digits it prints.
    nonisolated private static func sha256(_ file: URL) -> String? {
        let line = [system32 + "certutil.exe", "-hashfile", file.path, "SHA256"].map(WindowsCommandLine.quoted).joined(separator: " ")
        guard let process = try? HiddenProcess(commandLine: line, captureErrors: false) else { return nil }
        process.closeInput()
        let output = process.readToEnd()
        process.waitUntilExit()
        return String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline)
            .map { $0.filter { !$0.isWhitespace }.lowercased() }
            .first { $0.count == 64 && $0.allSatisfy(\.isHexDigit) }
    }
}
