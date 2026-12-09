import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// agterm-win holds an agent's question for a paired phone while nobody views its pane, as a Mac's
/// `ControlServer+HeldQuestions` does: the window must be one the phone's catalog serves, and the pane is in view while
/// it is drawn in a window that is not minimized on a PC in use, or reported shown by a Mac attached to it.
extension NativeOrigin {
    /// idleLimit is how long without keyboard or mouse input the PC stops counting as watched, a Mac's `macIdleLimit`.
    static let idleLimit: TimeInterval = 120
    static let heldSweepInterval: UInt64 = 2_000_000_000

    /// attachHeldQuestions gives a local window's store the app's book, its hold check and the phone push.
    func attachHeldQuestions(to store: AppStore) {
        store.heldQuestions = heldBook
        store.mayHoldQuestion = { [weak self] session, pane in self?.mayHoldQuestion(session, pane: pane) ?? false }
        store.phonePush = phonePush
        guard heldBook.onChange == nil else { return }
        heldBook.onChange = { [weak self] in
            guard let self else { return }
            markActivityDirty()
            presentationHub.publishHeld(heldBook.heldPanes)
            startHeldSweep()
        }
        presentationHub.onHandBack = { [weak self] _, pane in self?.heldBook.handBack(pane: pane) }
    }

    func makePhonePush() -> PhonePush {
        let push = PhonePush(book: .standard(), phones: AuthorizedPhones(file: HostIdentity.current().defaultKeysFile),
                             hostName: ProcessInfo.processInfo.hostName,
                             send: PhonePushRelay.sender { message in Task { @MainActor in log("phone: alert not sent: \(message)") } })
        push.held = heldBook
        push.windowOf = { id in NativeApp.shells.first { $0.serverName == nil && $0.localStore.session(withID: id) != nil }?.windowID }
        push.paneQuiet = { [weak self] id, pane in
            guard let self, let store = localStore(forSession: id), let session = store.session(withID: id),
                  !presentationHub.viewed(session: id, pane: pane) else { return false }
            return store.mayHoldQuestion?(session, pane) == true
        }
        return push
    }

    /// handBackHeld returns a question held for `pane` to its agent, for the first key pressed there; false when none is.
    func handBackHeld(pane: Foundation.UUID) -> Bool {
        guard heldBook.held.contains(where: { $0.pane == pane }) else { return false }
        heldBook.handBack(pane: pane)
        return true
    }

    /// startHeldSweep runs the sweep while a question is held; the loop ends with the last hold.
    private func startHeldSweep() {
        guard heldSweep == nil, !heldBook.held.isEmpty else { return }
        heldSweep = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.heldSweepInterval)
                guard let self else { return }
                sweepHeldQuestions()
                if heldBook.held.isEmpty {
                    heldSweep = nil
                    return
                }
            }
        }
    }

    /// sweepHeldQuestions ends holds whose hook went quiet, and hands back any whose pane came into view, its phone
    /// was removed, or whose window the catalog no longer serves.
    private func sweepHeldQuestions() {
        heldBook.sweep()
        guard !heldBook.held.isEmpty else { return }
        for hold in heldBook.held {
            let store = localStore(forSession: hold.session)
            if let store, let session = store.session(withID: hold.session), mayHoldQuestion(session, pane: hold.pane) { continue }
            heldBook.cancel(hold.ask.id)
        }
    }

    func mayHoldQuestion(_ session: Session, pane: Foundation.UUID) -> Bool {
        phonePaired() && servesWindow(of: session) && !paneInView(session, pane: pane)
    }

    private func phonePaired() -> Bool { AuthorizedPhones.anyPaired(file: HostIdentity.current().defaultKeysFile) }

    /// servesWindow is whether the phone list can reach `session`: the check a catalog subscription makes.
    private func servesWindow(of session: Session) -> Bool {
        guard let shell = NativeApp.shells.first(where: { $0.serverName == nil && $0.localStore.session(withID: session.id) === session })
        else { return false }
        return catalogServes(window: shell.windowID)
    }

    /// paneInView is the pane shown on this PC in use, or reported shown by an attached Mac.
    func paneInView(_ session: Session, pane: Foundation.UUID) -> Bool {
        (Self.pcInUse() && paneShown(session, pane: pane)) || presentationHub.viewed(session: session.id, pane: pane)
    }

    /// paneShown is the pane's terminal drawn in a window that is not minimized, and not under the cover another
    /// device's lead puts on it.
    func paneShown(_ session: Session, pane: Foundation.UUID) -> Bool {
        let surface = session.paneIdentity == pane ? session.surface : session.splitPaneIdentity == pane ? session.splitSurface : nil
        guard let terminal = surface as? NativeTerminal, IsWindowVisible(terminal.window),
              let shell = NativeApp.shells.first(where: { $0.localStore.session(withID: session.id) === session }),
              let window = shell.window, IsWindowVisible(window), !IsIconic(window) else { return false }
        return !ZmxLeadBook.shared.covered(pane: pane)
    }

    /// pcInUse is an unlocked session with keyboard or mouse input within `idleLimit`. A locked workstation has another
    /// input desktop, which this process cannot open.
    static func pcInUse() -> Bool {
        guard let desktop = OpenInputDesktop(0, false, DWORD(DESKTOP_SWITCHDESKTOP)) else { return false }
        CloseDesktop(desktop)
        var input = LASTINPUTINFO()
        input.cbSize = UINT(MemoryLayout<LASTINPUTINFO>.size)
        guard GetLastInputInfo(&input) else { return true }
        let idle = DWORD(truncatingIfNeeded: GetTickCount64()) &- input.dwTime
        return TimeInterval(idle) / 1000 < idleLimit
    }
}
