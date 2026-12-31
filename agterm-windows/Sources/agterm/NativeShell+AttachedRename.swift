import AgtermWinKit
import Foundation
import agtermCore

/// Renaming a row attached from another host, as upstream #1196 does on a Mac (#623): the rename goes to the origin over
/// the row's presentation stream when this PC presents the session or leads one of its panes, and the origin's manual
/// name comes back to every attached client. An origin that takes no renames, or a binding that predates the stream,
/// keeps the rename here.
extension NativeShell {
    /// renameAttached renames attached row `id` through its origin; nil when done, else why it was refused, with
    /// nothing changed. An unanswered rename is refused as unconfirmed: the origin may have applied it.
    func renameAttached(_ id: Foundation.UUID, to name: String) async -> String? {
        let reason = await localStore.renameSession(id, to: name, origin: attachedPresentations.clients[id])
        log(.outcome(reason == nil), "native shell: rename attached [\(id)]: \(reason ?? "ok")")
        syncAttachedName(id)
        return reason
    }

    /// renameAttachedFromUI renames from the sidebar: a refusal shows in a HUD over the row while it is selected, else
    /// as a notification, since a HUD over a row out of view would expire unseen.
    func renameAttachedFromUI(_ id: Foundation.UUID, to name: String) {
        Task { @MainActor [weak self] in
            guard let self, let reason = await renameAttached(id, to: name) else { return }
            guard selected == id else {
                _ = deliver(id, title: L10n.t("shell.action.renameSession"), body: reason, source: .control)
                return
            }
            NativeRemoteAttachHud(host: self, session: id, action: L10n.t("shell.action.renameSession")) { [weak self] in self?.present(.notice($0)) }
                .fail(reason)
        }
    }

    /// syncAttachedName copies the store's local alias of row `id` into its sidebar row, which a rename confirmed by the
    /// origin, or the origin's name dropping the copied attach label, changes.
    func syncAttachedName(_ id: Foundation.UUID) {
        guard let index = locals.firstIndex(where: { $0.id == id }) else { return }
        locals[index].customName = localStore.session(withID: id)?.customName
        rebuild()
    }
}
