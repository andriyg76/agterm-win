import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// `keymap.conf` commands as a Mac's `CustomCommandRunner` and agterm-linux's `runCustomCommand` start them; the launch
/// itself is `NativeCustomCommands`.
extension NativeShell {
    /// runCustomCommand starts `command` from the pane `terminal` is, else session `id`'s focused pane, else the selected
    /// session's. With no session it runs only when `sessionless` (a key chord) allows it and it names no session token.
    /// The answer is why it did not start, nil once it has. `openerPath` runs it as the `open` rule for that clicked file,
    /// `openerLine` the line the click named.
    @discardableResult
    func runCustomCommand(_ command: CustomCommand, from terminal: NativeTerminal? = nil, session id: Foundation.UUID? = nil,
                          sessionless: Bool = false, openerPath: String? = nil, openerLine: Int? = nil,
                          openerHost: String? = nil, pane named: NativePane? = nil) -> String? {
        let origin = terminal.flatMap(paneOrigin)
        let sessionID = id ?? origin?.session ?? selected
        let row = sessionID.flatMap { paneRow($0) ?? serverRow($0) }
        if row == nil {
            guard sessionless else { return "no active session" }
            if let refusal = NativeCustomCommands.sessionlessRefusal(command) {
                present(.notice(refusal))
                return refusal
            }
        }
        let session = row?.row
        // `keymap.run.pane` names its pane; otherwise the clicked terminal's, else the one in view
        let pane = named ?? origin?.pane ?? (session?.splitFocused == true ? .split : .primary)
        let contextPane = CommandContext.Pane(rawValue: pane.rawValue) ?? .left
        let workspace = session.flatMap { row?.store.workspace(forSession: $0.id) }
        let reported = session?.cwd(for: contextPane) ?? ""
        let home = ProcessInfo.processInfo.environment["USERPROFILE"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        let context = CommandContext(sessionID: session?.id.uuidString ?? "", sessionName: session?.displayName ?? "", sessionPWD: reported,
                                     sessionHost: TerminalText.sanitized(session?.remoteHost(for: contextPane) ?? ""),
                                     workspaceID: workspace?.id.uuidString ?? "", workspaceName: workspace?.name ?? "",
                                     windowID: windowID.uuidString, windowName: serverName ?? NativeApp.book.entries.first { $0.id == windowID }?.name ?? "",
                                     pane: contextPane, paneID: session?.paneToken(for: contextPane) ?? "",
                                     selection: (terminal ?? sessionID.flatMap { paneTerminal($0, pane) })?.selection ?? "",
                                     socket: NativeApp.socketPath)
        // a session's directory that is not a folder here (a server's, a deleted one) starts the command in HOME
        let directory = session.map { session -> String in
            let path = session.localWorkingDirectory(reported: reported, homeDirectory: home)
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue ? path : home
        }
        let launch = NativeCustomCommands.launch(command, context: context, directory: directory,
                                                 cliDirectory: Bundle.main.executableURL?.deletingLastPathComponent().path,
                                                 base: ProcessInfo.processInfo.environment, openerPath: openerPath,
                                                 openerLine: openerLine)
        if openerPath == nil { CustomCommandUsageStore(directory: NativeApp.stateDirectory).record(command) }
        let errors = command.errorHud ? Self.errorsFile() : nil
        let process: HiddenProcess
        do {
            process = try HiddenProcess(detached: launch.commandLine, errors: errors, environment: launch.environment, directory: launch.directory)
        } catch {
            errors.map { try? FileManager.default.removeItem(at: $0) }
            let reason = "\(error)"
            log(.warn, "custom command \(command.name) did not start: \(reason)")
            reportCommandFailure(command, reason: reason, detail: nil, sessionID: context.sessionID)
            return reason
        }
        if let openerPath, let session, let store = row?.store {
            store.emitOpenerRun(session: session, pane: contextPane.rawValue, path: openerPath, selector: command.name, host: openerHost)
        }
        let windowID = windowID, sessionText = context.sessionID
        Thread {
            process.waitUntilExit()
            let status = process.terminationStatus
            // read and remove the file whatever the status, or every clean run leaves one behind
            let tail = errors.flatMap { try? Data(contentsOf: $0) }.map { [UInt8]($0.suffix(CommandFailure.tailLimit)) }
            errors.map { try? FileManager.default.removeItem(at: $0) }
            guard status != 0 else { return }
            let detail = tail.flatMap(CommandFailure.detail)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    NativeApp.shells.first { $0.windowID == windowID }?
                        .reportCommandFailure(command, reason: "exit \(status)", detail: detail, sessionID: sessionText)
                }
            }
        }.start()
        return nil
    }

    /// reportCommandFailure banners a failed command, as a Mac's `notifyCommandFailure` does, and an `--error-hud` command
    /// also shows the panel, session-wide when its pane cannot take it.
    func reportCommandFailure(_ command: CustomCommand, reason: String, detail: String?, sessionID: String) {
        if toastsReady, settings.notifications.banners {
            let xml = NotificationRules.toast(title: "Command failed", body: "\(command.name) (\(reason))", session: "agterm", sound: false)
            _ = nt_toast_show(Array(xml.utf16) + [0], Array(String("command-\(command.name)".prefix(64)).utf16) + [0],
                              Array("agterm-commands".utf16) + [0])
        }
        guard command.errorHud, !sessionID.isEmpty else { return }
        Task { @MainActor in
            let placed = await NativeApp.handle(NativeCustomCommands.failureHud(command, sessionID: sessionID, reason: reason, detail: detail,
                                                                                pane: command.errorPane))
            guard !placed.ok, command.errorPane != nil else { return }
            _ = await NativeApp.handle(NativeCustomCommands.failureHud(command, sessionID: sessionID, reason: reason, detail: detail, pane: nil))
        }
    }

    /// showCustomCommands opens the Custom Commands button's menu under it and runs the row picked, as the palette does.
    func showCustomCommands(under button: TitleBar.Button) {
        let commands = Keys.keymap.keymap.commands
        var point = POINT(x: titleBar.span(of: button).left, y: titleBar.height)
        ClientToScreen(window, &point)
        let entries = NativeMenu.customCommands(commands, usage: CustomCommandUsageStore(directory: NativeApp.stateDirectory).load())
        guard case .customCommand(let index)? = showMenu(entries, owner: window, at: point), commands.indices.contains(index) else { return }
        runCustomCommand(commands[index])
        focus()
    }

    /// paneOrigin is the session and pane `terminal` belongs to; an overlay names the pane underneath it, as on a Mac.
    func paneOrigin(_ terminal: NativeTerminal) -> (session: Foundation.UUID, pane: NativePane)? {
        for session in locals {
            for pane in [NativePane.primary, .split, .scratch] where session.pane(pane) === terminal { return (session.id, pane) }
            if session.overlay?.terminal === terminal { return (session.id, session.stored.splitFocused ? .split : .primary) }
        }
        guard let running, let row = runningRow?.row else { return nil }
        if terminal === remoteTerminal { return (running, .primary) }
        if terminal === remoteSplitTerminal { return (running, .split) }
        if terminal === remoteScratchTerminal { return (running, .scratch) }
        if serverOverlays[running]?.terminal === terminal { return (running, row.splitFocused ? .split : .primary) }
        return nil
    }

    private func paneTerminal(_ id: Foundation.UUID, _ pane: NativePane) -> NativeTerminal? {
        if let session = local(id) { return session.pane(pane) }
        guard id == running else { return nil }
        return switch pane {
        case .primary: remoteTerminal
        case .split: remoteSplitTerminal
        case .scratch: remoteScratchTerminal
        }
    }

    private static func errorsFile() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-command-\(Foundation.UUID().uuidString).err")
        return FileManager.default.createFile(atPath: url.path, contents: nil) ? url : nil
    }
}
