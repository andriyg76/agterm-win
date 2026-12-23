import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// agterm-win holds an agent's question for a paired phone while nobody is at this PC or at a Mac or PC attached to its
/// sessions, as a Mac's `ControlServer+HeldQuestions` does since umputun/agterm#1197 (#624): the window must be one the
/// phone's catalog serves, and an attached viewer must not show the pane. A PC coming into use hands held questions back.
extension NativeOrigin {
    static let heldSweepInterval: UInt64 = 2_000_000_000

    /// attachHeldQuestions gives a local window's store the app's book, its hold check and the phone push.
    func attachHeldQuestions(to store: AppStore) {
        store.heldQuestions = heldBook
        store.mayHoldQuestion = { [weak self] session, pane in self?.mayHoldQuestion(session, pane: pane) ?? false }
        store.phonePush = phonePush
        guard heldBook.onChange == nil else { return }
        // a question handed back may end the wait a snooze episode is about, as a Mac's `attachHeldQuestions` notes it
        heldBook.onReleased = { [weak self] hold in
            guard let store = self?.localStore(forSession: hold.session), let session = store.session(withID: hold.session) else { return }
            store.noteSnoozeEpisode(session)
        }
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
                             send: PhonePushRelay.sender { message in Task { @MainActor in log(.warn, "phone: alert not sent: \(message)") } })
        push.held = heldBook
        // nothing goes out while this PC or a Mac attached to its sessions is in use
        push.away = { [weak self] in self?.pcsAway() ?? true }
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

    /// sweepHeldQuestions ends holds whose hook went quiet, and hands back any `mayHoldQuestion` no longer admits: this
    /// PC or an attached one came into use, the phone was removed, or the catalog no longer serves the window.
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
        PhoneHoldPolicy.mayHold(phonePaired: phonePaired(), away: pcsAway(), servesWindow: servesWindow(of: session),
                                viewedByAttached: presentationHub.viewed(session: session.id, pane: pane))
    }

    /// pcsAway is whether nobody is at this PC or at a Mac or PC attached to its sessions, the check alerts use too.
    func pcsAway() -> Bool {
        PhoneHoldPolicy.away(pcInUse: Self.pcInUse(), viewerInUse: presentationHub.viewerInUse())
    }

    private func phonePaired() -> Bool { AuthorizedPhones.anyPaired(file: HostIdentity.current().defaultKeysFile) }

    /// servesWindow is whether the phone list can reach `session`: the check a catalog subscription makes.
    private func servesWindow(of session: Session) -> Bool {
        guard let shell = NativeApp.shells.first(where: { $0.serverName == nil && $0.localStore.session(withID: session.id) === session })
        else { return false }
        return catalogServes(window: shell.windowID)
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

    /// pcInUse is this PC's activity judged with Settings ▸ Phones' inactivity timer, read on every call.
    static func pcInUse() -> Bool {
        pcActivity().inUse(idleMinutes: NativeApp.settings.effectivePhoneIdleMinutes)
    }

    /// pcActivity reads the display, the lock and the last input. A locked workstation has another input desktop, which
    /// this process cannot open; the display state comes from the power notification `PCDisplay` keeps.
    static func pcActivity() -> MacActivity {
        let desktop = OpenInputDesktop(0, false, DWORD(DESKTOP_SWITCHDESKTOP))
        if let desktop { CloseDesktop(desktop) }
        var input = LASTINPUTINFO()
        input.cbSize = UINT(MemoryLayout<LASTINPUTINFO>.size)
        let idle = GetLastInputInfo(&input)
            ? TimeInterval(DWORD(truncatingIfNeeded: GetTickCount64()) &- input.dwTime) / 1000 : nil
        return MacActivity(displayAsleep: PCDisplay.asleep, screenLocked: desktop == nil, idleSeconds: idle)
    }
}

/// PCDisplay follows the console display's power state (`GUID_CONSOLE_DISPLAY_STATE`), which Windows reports to a window
/// that registers for it, at once and on each change; a dimmed display still counts as awake.
@MainActor
enum PCDisplay {
    private(set) static var asleep = false
    // GUID_CONSOLE_DISPLAY_STATE, spelled out: the SDK only declares it, and no import library defines it
    private static let displayState = GUID(Data1: 0x6FE6_9556, Data2: 0x704A, Data3: 0x47A0,
                                           Data4: (0x8F, 0x24, 0xC2, 0x8D, 0x93, 0x6F, 0xDA, 0x47))

    /// register asks for the notification on each shell window, so it outlives any one of them; it ends with its window.
    static func register(_ window: HWND) {
        var guid = displayState
        _ = RegisterPowerSettingNotification(UnsafeMutableRawPointer(window), &guid, DWORD(DEVICE_NOTIFY_WINDOW_HANDLE))
    }

    /// powerBroadcast takes a window's WM_POWERBROADCAST; true when it was the display state.
    static func powerBroadcast(_ wParam: WPARAM, _ lParam: LPARAM) -> Bool {
        guard wParam == WPARAM(PBT_POWERSETTINGCHANGE),
              let setting = UnsafePointer<POWERBROADCAST_SETTING>(bitPattern: Int(lParam)) else { return false }
        var guid = displayState
        guard withUnsafeBytes(of: &guid, { mine in withUnsafeBytes(of: setting.pointee.PowerSetting) { mine.elementsEqual($0) } }),
              setting.pointee.DataLength >= DWORD(MemoryLayout<DWORD>.size) else { return false }
        let state = UnsafeRawPointer(setting).advanced(by: MemoryLayout<POWERBROADCAST_SETTING>.offset(of: \.Data)!)
            .loadUnaligned(as: DWORD.self)
        asleep = state == 0
        return true
    }
}
