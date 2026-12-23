import AgtermWinKit
import Foundation
import WinSDK

/// The notice bar's place in the window: what it takes from the content band, and what moves and closes it.
extension NativeShell {
    /// contentSpan is the client band the sidebar and the sessions share: under the title bar, less the notice bar
    /// while it shows a notice.
    var contentSpan: (top: Int32, bottom: Int32) {
        var top = titleBar.contentTop, bottom = clientRect.bottom
        if let bar = noticeWindow, bar.state.shown != nil {
            if bar.state.position == .top { top += bar.height } else { bottom -= bar.height }
        }
        return (top, max(bottom, top + 1))
    }

    func setNoticePosition(_ position: NoticeBar.Position) {
        log("native shell: notice bar at \(position.rawValue)")
        noticeWindow?.state.position = position
        if settings.noticeBarPosition != position {
            settings.noticeBarPosition = position
            saveSettings()
        }
        layout()
    }

    func dismissNotice() -> Bool {
        guard noticeWindow?.state.dismissShown() == true else { return false }
        layout()
        return true
    }

    /// openLog opens agterm-win.log with what Windows opens .log files with, else Open with.
    func openLog() {
        let file = stateDirectory.appendingPathComponent("agterm-win.log")
        // with no problem so far there is no file yet, and nothing opens a missing one
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
        Self.openInEditor(file, owner: window)
    }
}
