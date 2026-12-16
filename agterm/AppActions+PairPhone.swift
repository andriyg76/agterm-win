import agtermCore
import AppKit
import SwiftUI

extension AppActions {
    /// pairPhoneToCurrentWindow pairs a phone with the host the frontmost window shows: a remote window's host through its
    /// own `agtermctl phone pair`, which confirms the phone, or this Mac as Settings ▸ Phones' Add Phone does.
    func pairPhoneToCurrentWindow() {
        guard let windowID = library.activeWindowID, uiActionsEnabled(for: windowID),
              let window = WindowRegistry.shared.window(windowID), window.attachedSheet == nil else { return }
        let flow: any PhonePairingFlow
        var release: @MainActor () -> Void = {}
        if store?.isRemoteWindow == true {
            guard let made = remoteAttacher?.phonePairing(forWindow: windowID) else { return }
            flow = made.pairing
            release = made.release
        } else {
            let settings = PhonesSettings.live()
            settings.select(settingsModel?.settings.pairingSshd ?? PairingSshd())
            guard let pairing = settings.pairing() else {
                let alert = NSAlert()
                alert.messageText = "This Mac cannot pair a phone"
                alert.informativeText = settings.setupProblem ?? ""
                alert.beginSheetModal(for: window)
                return
            }
            flow = AddPhoneModel(settings: settings, identity: pairing.identity, port: pairing.port)
        }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        sheet.contentViewController = NSHostingController(rootView: AddPhoneSheet(flow: flow, onDone: { [weak window, weak sheet] in
            guard let sheet else { return }
            window?.endSheet(sheet)
        }))
        window.beginSheet(sheet) { _ in release() }
    }
}
