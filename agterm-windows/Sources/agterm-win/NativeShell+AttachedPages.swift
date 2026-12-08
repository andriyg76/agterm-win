import AgtermWinKit
import Foundation
import agtermCore

/// AttachedPages keeps what each attached page row of a window's local store loads from: the page its origin handed
/// over and the channel serving it.
@MainActor
final class AttachedPages {
    struct Page {
        let presentation: PresentationPage
        let host: String
        let channel: ReplicaPageServeClient?
    }

    var pages: [Foundation.UUID: Page] = [:]

    func end(_ id: Foundation.UUID) {
        pages.removeValue(forKey: id)?.channel?.close()
    }
}

/// Page sessions attached from another host, as agterm-linux 4c71d2b5 `LinuxRemotePageCompanions` shows them: the origin
/// hands the page over with `session overlay page-attach`, and this window shows it as a page row loading through the
/// origin's page channel, as a server window's replica page does. The page stays the origin's.
extension NativeShell {
    enum AttachedPagePlace {
        case companion(Foundation.UUID)
        case root(workspace: Foundation.UUID, name: String)
    }

    /// pageAttach asks `host` for page session `session`'s page.
    func pageAttach(_ host: String, session: String) async -> Result<PresentationPage, String> {
        let reply = await originCommand(host, ["session", "overlay", "page-attach", "--target", session])
        guard reply.ok, let page = reply.result?.companionPage else {
            return .failure(reply.error ?? "\(host) did not hand over the page")
        }
        return .success(page)
    }

    /// attachRemotePage shows `page`, origin session `originSession` of `host`, as a page row at `place`.
    func attachRemotePage(_ page: PresentationPage, originSession: String, host: String, place: AttachedPagePlace,
                          binding: RemoteBinding, select: Bool) -> ControlResponse {
        if case .url(let text) = page.source, HtmlSource.isLoopback(text) {
            return ControlResponse(ok: false, error: "a page on \(host)'s loopback cannot be shown on this machine")
        }
        if case .forwarded = page.source { return ControlResponse(ok: false, error: "no free local port for the page's forward") }
        let channel: ReplicaPageServeClient?
        do {
            channel = page.source.usesChannel ? try ReplicaPageServeClient.start(host: RemoteHost(name: host), token: page.token) : nil
        } catch {
            return ControlResponse(ok: false, error: "the page cannot be reached on \(host)")
        }
        let placed = switch place {
        case .companion(let parent):
            localStore.addReplicaPageCompanion(to: parent, page: page, select: select, remoteSessionID: originSession)
        case .root(let workspace, let name):
            localStore.addReplicaPageRoot(toWorkspace: workspace, host: host, name: name, page: page, select: select,
                                          remoteSessionID: originSession)
        }
        switch placed {
        case .failure(let refusal):
            channel?.close()
            return ControlResponse(ok: false, error: refusal.message)
        case .success(let row):
            attachedPages.pages[row.id] = AttachedPages.Page(presentation: page, host: host, channel: channel)
            localStore.bindRemote(binding, forSession: row.id)
            localStore.setRemoteConnection(.connected, forSession: row.id)
            structureChanged(localStore, selectionMoved: select)
            log("native shell: attached page \(page.page) of \(host) [\(originSession)] as [\(row.id)]")
            return ControlResponse(ok: true, result: ControlResult(id: row.id.uuidString, parent: row.parentID?.uuidString))
        }
    }

    /// attachRemotePageRow attaches page session `remote` from `host`: a companion under the row showing its parent here,
    /// a top-level page in `workspace`.
    func attachRemotePageRow(_ host: String, _ remote: ControlRemoteSession, tree: ControlRemoteTree, parent: Foundation.UUID?,
                             workspace target: ControlAttachWorkspace?, select: Bool) async -> ControlResponse {
        let page: PresentationPage
        switch await pageAttach(host, session: remote.id) {
        case .failure(let error): return ControlResponse(ok: false, error: error)
        case .success(let handed): page = handed
        }
        let origin = RemoteBinding.Origin(host: host, endpoint: tree.endpoint, sessionName: remote.name)
        let binding = RemoteBinding(remoteSessionID: remote.id, daemonsByLocalPane: [:], presentationVersion: tree.presentation,
                                    origin: origin, originHeadless: tree.headless == true)
        if let parent {
            guard localStore.session(withID: parent) != nil else { return ControlResponse(ok: false, error: "the parent row here is gone") }
            return attachRemotePage(page, originSession: remote.id, host: host, place: .companion(parent), binding: binding, select: select)
        }
        let workspace: Foundation.UUID
        switch NativeRemoteAttach.workspace(target, in: localStore) {
        case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
        case .success(let id): workspace = id
        }
        return attachRemotePage(page, originSession: remote.id, host: host, place: .root(workspace: workspace, name: remote.name),
                                binding: binding, select: select)
    }

    /// showAttachedPage draws attached page row `id`'s page, asking its origin for it again when the row was restored.
    func showAttachedPage(_ id: Foundation.UUID) {
        guard let index = locals.firstIndex(where: { $0.id == id }), locals[index].pageFrame == nil else { return }
        guard let entry = attachedPages.pages[id], let page = localStore.session(withID: id)?.htmlOverlay else {
            return refillAttachedPage(id)
        }
        let frame = viewerPageFrame(id, page: page, store: localStore)
        locals[index].pageFrame = frame
        loadReplicaPageContent(id, pageID: page.id, presentation: entry.presentation, frame: frame, channel: entry.channel,
                               store: localStore, host: entry.host,
                               bridge: { [weak self, weak frame] json in
                                   guard let self, let frame else { return }
                                   replicaBridgeRequest(json, frame: frame, channel: attachedPages.pages[id]?.channel)
                               },
                               text: { [weak self] text in
                                   guard let self, let index = locals.firstIndex(where: { $0.id == id }) else { return }
                                   locals[index].textPage = text
                               })
        placeOverlays()
    }

    private func refillAttachedPage(_ id: Foundation.UUID) {
        guard let row = localStore.session(withID: id), let host = row.remoteHost,
              let session = row.remotePresentation?.binding.remoteSessionID else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch await pageAttach(host, session: session) {
            case .failure(let error):
                log("native shell: attached page [\(id)] of \(host) not shown again: \(error)")
            case .success(let page):
                let channel: ReplicaPageServeClient?
                do {
                    channel = page.source.usesChannel ? try ReplicaPageServeClient.start(host: RemoteHost(name: host), token: page.token) : nil
                } catch {
                    return log("native shell: attached page [\(id)] of \(host) cannot be reached")
                }
                guard case .success = localStore.fillReplicaPage(id, page: page) else {
                    channel?.close()
                    return
                }
                attachedPages.pages[id] = AttachedPages.Page(presentation: page, host: host, channel: channel)
                localStore.setRemoteConnection(.connected, forSession: id)
                showAttachedPage(id)
                rebuild()
            }
        }
    }
}
