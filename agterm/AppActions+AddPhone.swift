import agtermCore
import AppKit
import SwiftUI

extension AppActions {
    /// addPhoneToRemoteHost pairs a phone with the frontmost remote window's host: the host's own `agtermctl phone pair`
    /// issues the code and confirms the phone, and this Mac shows both in Settings ▸ Phones' Add Phone sheet.
    func addPhoneToRemoteHost() {
        guard let windowID = library.activeWindowID, uiActionsEnabled(for: windowID), store?.isRemoteWindow == true,
              let window = WindowRegistry.shared.window(windowID), window.attachedSheet == nil,
              let made = remoteAttacher?.phonePairing(forWindow: windowID) else { return }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        sheet.contentViewController = NSHostingController(rootView: AddPhoneSheet(flow: made.pairing, onDone: { [weak window, weak sheet] in
            guard let sheet else { return }
            window?.endSheet(sheet)
        }))
        let release = made.release
        window.beginSheet(sheet) { _ in release() }
    }
}
