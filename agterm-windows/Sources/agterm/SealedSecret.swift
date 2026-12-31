import AgtermWinKit
import AgtermWinUI
import Foundation
import NativeShim
import WinSDK

/// SealedSecret is an answer typed into a masked field (#588), sealed with CryptProtectMemory for this process by the
/// shim: Swift holds only the block's address, never its text. Writing it to the askpass pipe unseals it into a scratch
/// block that is wiped; the block itself is wiped and freed with the object.
final class SealedSecret {
    private var block: UnsafeMutableRawPointer?
    private let bytes: UInt32
    private let capacity: UInt32

    private init(block: UnsafeMutableRawPointer, bytes: UInt32, capacity: UInt32) {
        self.block = block
        self.bytes = bytes
        self.capacity = capacity
    }

    /// take seals `field`'s text and empties the control; nil when it held nothing.
    static func take(from field: HWND) -> SealedSecret? {
        var bytes: UInt32 = 0, capacity: UInt32 = 0
        guard let block = nt_secret_take(UnsafeMutableRawPointer(field), &bytes, &capacity) else { return nil }
        return SealedSecret(block: block, bytes: bytes, capacity: capacity)
    }

    /// adopt takes a block the classic card sealed.
    static func adopt(_ block: UnsafeMutableRawPointer?, bytes: UInt32, capacity: UInt32) -> SealedSecret? {
        block.map { SealedSecret(block: $0, bytes: bytes, capacity: capacity) }
    }

    /// answer sends the secret to an askpass question; the secret stays sealed and this object's.
    func answer(_ connection: UnsafeMutableRawPointer) {
        nt_askpass_answer(connection, block, bytes, capacity)
    }

    func wipe() {
        nt_secret_free(block, capacity)
        block = nil
    }

    deinit { wipe() }
}

/// SecretDialog is a secret dialog on its way or on screen: `dismiss` takes it down unanswered, and `footnote` changes its
/// dim footer line ("3 connections wait for it").
struct SecretDialog {
    let dismiss: () -> Void
    let footnote: (String?) -> Void
}

extension NativeShell {
    /// presentSecret shows `dialog` with its field masked and runs `then` with the answer and the sealed text, nil for an
    /// empty field or an answer that is no answer. The text is never in `AppDialog.Answer`.
    func presentSecret(_ dialog: AppDialog, then: @escaping (AppDialog.Answer, SealedSecret?) -> Void) -> SecretDialog {
        var dialog = dialog
        dialog.secret = true
        guard shownDialogStyle == .terminal, window != nil else {
            let owner = window
            let token = AppDialogs.nextToken()
            let card = AppDialogs.Dismissal()
            final class Note { var text: String? }
            let note = Note()
            note.text = dialog.footnote
            MainQueue.modal {
                guard !card.dismissed else { return then(AppDialog.Answer(buttonID: nil), nil) }
                var block: UnsafeMutableRawPointer?, bytes: UInt32 = 0, capacity: UInt32 = 0
                // the card reads these while it is up, so they live through the whole call
                let name = Array((dialog.fieldName ?? "").utf16) + [0]
                let footnote = Array((note.text ?? "").utf16) + [0]
                let alert = Array((dialog.alert ?? "").utf16) + [0]
                var shown = dialog
                shown.footnote = nil
                let answer = name.withUnsafeBufferPointer { name in footnote.withUnsafeBufferPointer { footnote in alert.withUnsafeBufferPointer { alert in
                    nt_ask_dialog_secret(&block, &bytes, &capacity, dialog.fieldName == nil ? nil : name.baseAddress, footnote.baseAddress,
                                         alert.baseAddress)
                    defer { nt_ask_dialog_secret_end() }
                    return AppDialogs.classic(shown, owner: owner, token: token)
                } } }
                then(answer, SealedSecret.adopt(block, bytes: bytes, capacity: capacity))
            }
            return SecretDialog(dismiss: {
                card.dismissed = true
                nt_ask_dialog_close(token)
            }, footnote: { text in
                note.text = text
                nt_ask_dialog_footnote(token, Array((text ?? "").utf16) + [0])
            })
        }
        final class Holder { weak var run: AppDialogRun? }
        let holder = Holder()
        let live = presentLive(dialog) { answer in
            let secret = holder.run?.secret as? SealedSecret
            holder.run?.secret = nil
            then(answer, secret)
        }
        holder.run = appDialogs.runs.last { $0.dialog == dialog }
        return SecretDialog(dismiss: live.dismiss, footnote: { [weak self] text in
            guard let run = holder.run, !run.finished else { return }
            run.dialog.footnote = text
            self?.interactionsChanged(follow: false)
        })
    }
}
