import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// ClipboardWrites applies Settings ▸ General's clipboard-write to every terminal's program writes, the quick
/// terminal's and overlays' included; a "Don't ask again" answer lasts until agterm quits, as on macOS.
@MainActor
final class ClipboardWrites {
    static let shared = ClipboardWrites()
    var mode: () -> ClipboardWriteMode = { .allow }
    private var gate = ClipboardWriteGate()

    func request(_ text: String, from terminal: NativeTerminal) {
        let pane = terminal.clipboardRequester
        switch gate.request(text, from: pane, mode: mode()) {
        case .write(let text): NativeTerminal.writeClipboard(Array(text.utf16) + [0], owner: terminal.window)
        case .drop, .queued: break
        case .ask:
            // after the feed returns: the dialog's message loop must not reenter it
            DispatchQueue.main.async { [weak terminal] in
                let owner = terminal?.window.flatMap { GetAncestor($0, UINT(GA_ROOT)) }
                // Deny is no cancel button: a cancel answers without its check box, and "Don't ask again" counts on Deny too
                let dialog = AppDialog(title: "Allow a program to set the clipboard?",
                                       message: "A program running in the terminal is trying to replace your clipboard contents.",
                                       buttons: [ControlAskButton(id: "allow", label: "Allow"), ControlAskButton(id: "deny", label: "Deny")],
                                       defaultID: "allow", check: "Don't ask again this session")
                AppDialogs.present(dialog, owner: owner) { answer in
                    let allow = answer.buttonID == "allow"
                    if let text = self.gate.answer(for: pane, allow: allow, remember: answer.buttonID != nil && answer.checked) {
                        NativeTerminal.writeClipboard(Array(text.utf16) + [0], owner: owner)
                    }
                }
            }
        }
    }
}
