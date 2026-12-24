import Foundation
import agtermCore

/// `session.page` and `session.companion.page`, as agterm-linux's `createLinuxPageSession`/`createLinuxPageCompanion`: the
/// store places the row and opens its page, and the window shows it once `syncLocals` takes the new row.
extension NativeStructure {
    public func createPageSession(_ target: String?, window: String?, options: ControlSessionOverlayOpenOptions) async -> ControlResponse {
        withPage(target, options: options, needsPage: OverlayHtmlError.pageSessionNeedsPage) { id, overlay in
            switch store.addPageSession(after: id, overlay: overlay, select: options.follow, backgroundColor: options.backgroundColor) {
            case .failure: return failure("could not create page session")
            case .success(let row): return ControlResponse(ok: true, result: ControlResult(id: row.id.uuidString, pageID: overlay.id.uuidString))
            }
        }
    }

    public func createPageCompanion(_ target: String?, window: String?, options: ControlSessionOverlayOpenOptions) async -> ControlResponse {
        withPage(target, options: options, needsPage: OverlayHtmlError.companionNeedsPage) { id, overlay in
            switch store.addPageCompanion(to: id, overlay: overlay, select: options.follow, backgroundColor: options.backgroundColor) {
            case .failure(.remoteParent): return failure("a remote session's companion is created by its server")
            case .failure: return failure("could not create page companion")
            case .success(let companion):
                return ControlResponse(ok: true, result: ControlResult(id: companion.id.uuidString, pageID: overlay.id.uuidString,
                                                                       parent: companion.parentID?.uuidString))
            }
        }
    }

    private func withPage(_ target: String?, options: ControlSessionOverlayOpenOptions, needsPage: String,
                          _ body: (UUID, HtmlOverlay) -> ControlResponse) -> ControlResponse {
        guard let source = options.page else { return failure(needsPage) }
        guard NativeControl.pageSupported(source) else { return failure(NativeOverlay.pageRefusal) }
        let overlay = HtmlOverlay(source: source, navigation: options.navigation, javascript: options.javascript, acceptFiles: options.acceptFiles,
                                  fileDrops: options.fileDrops, chromeless: options.chromeless,
                                  persistent: options.persistent, browse: options.browse, textLog: options.textLog)
        return withSession(target) { body($0, overlay) }
    }
}
