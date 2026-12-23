import AgtermWinKit
import agtermCore
import Foundation

extension NativeShell {
    /// foregroundAutosaveSeconds is how often a local window records what its panes run: 5 minutes, as upstream's
    /// `ForegroundAutosave` (umputun/agterm#1223). `AGTERM_WIN_FOREGROUND_AUTOSAVE_SECONDS` shortens it for the
    /// `restore-autosave` integration case.
    static var foregroundAutosaveSeconds: UInt64 {
        ProcessInfo.processInfo.environment["AGTERM_WIN_FOREGROUND_AUTOSAVE_SECONDS"].flatMap(UInt64.init).map { max($0, 1) } ?? 300
    }

    /// startForegroundAutosave saves a local window's running commands every interval while it is open, for the exit that
    /// never reaches `closing()`: a crash, a killed process, a power loss.
    func startForegroundAutosave() {
        guard serverName == nil else { return }
        let seconds = Self.foregroundAutosaveSeconds
        windowLoops.append(Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.autosaveForegroundCommands()
            }
        })
    }

    /// autosaveForegroundCommands records each local pane's running program in Re-run commands and Live sessions and
    /// saves the window when a slot changed; in the other modes it drops what an earlier pass recorded. A program is
    /// recorded with the pane's directory, and a save leaves it out once the pane has moved on (`Session`'s sample).
    /// Windows cannot read another process's directory, so a program is taken to run in its pane's: the shell started it there.
    func autosaveForegroundCommands() {
        var changed = localStore.snapshotUnsaved
        guard [.rerun, .live].contains(settings.general.restoreMode) else {
            for session in locals {
                for pane in [StatusPane.left, .right] where session.stored.hasForegroundSample(pane) {
                    if session.stored.recordForegroundSample(nil, pane: pane) { changed = true }
                }
            }
            if changed { localStore.save() }
            return
        }
        let read = foregroundReader()
        for session in locals {
            let panes: [(StatusPane, NativeTerminal?, Foundation.UUID?)] = [
                (.left, session.terminal, session.stored.paneIdentity),
                (.right, session.splitTerminal, session.stored.splitPaneIdentity),
            ]
            for (pane, terminal, identity) in panes {
                if pane == .right, terminal == nil {
                    // no split: nothing runs there
                    if session.stored.hasForegroundSample(.right), session.stored.recordForegroundSample(nil, pane: .right) { changed = true }
                    continue
                }
                // a shell that cannot be found says nothing about what the pane runs
                guard let foreground = read(terminal, identity) else { continue }
                if session.stored.recordForegroundSample(foreground.argv, pane: pane) { changed = true }
            }
        }
        if changed { localStore.save() }
    }
}
