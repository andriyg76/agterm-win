import AgtermWinKit
import Foundation
import NativeShim
import WinSDK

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
                let answer = Self.prompt(owner: owner)
                if let text = self.gate.answer(for: pane, allow: answer.allow, remember: answer.remember) {
                    NativeTerminal.writeClipboard(Array(text.utf16) + [0], owner: owner)
                }
            }
        }
    }

    private static func prompt(owner: HWND?) -> (allow: Bool, remember: Bool) {
        let buttons = ["Allow", "Deny"].map { Array($0.utf16) + [0] }
        var remember: Int32 = 0
        let picked = withWideStrings(buttons) {
            nt_ask_choice_verified(UnsafeMutableRawPointer(owner), Array("agterm".utf16) + [0],
                                   Array("Allow a program to set the clipboard?".utf16) + [0],
                                   Array("A program running in the terminal is trying to replace your clipboard contents.".utf16) + [0],
                                   $0, Int32(buttons.count), Array("Don't ask again this session".utf16) + [0], &remember)
        }
        return (picked == 0, remember != 0)
    }
}
