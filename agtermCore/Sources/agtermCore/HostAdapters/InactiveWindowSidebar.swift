/// InactiveWindowSidebar is Settings ▸ Interface ▸ Sidebar ▸ Active window only (`AppSettings.autoHideSidebarInactiveWindows`)
/// for a host that keeps one sidebar visibility for all its windows: with more than one window open, only the frontmost
/// shows its sidebar, as a Mac's `WindowLibrary.applyInactiveWindowSidebarHiding` collapses every other window's, and a
/// lone window always shows it. Fork delta: macOS keeps a visibility per window; agterm-win asks this for each window.
public enum InactiveWindowSidebar {
    /// shows is whether a window draws its sidebar: `visible` is the user's Show or Hide Sidebar, `activeOnly` the
    /// setting, `frontmost` whether this is the window last activated, `openWindows` how many windows are open.
    public static func shows(visible: Bool, activeOnly: Bool, frontmost: Bool, openWindows: Int) -> Bool {
        visible && (!activeOnly || frontmost || openWindows <= 1)
    }

    /// reshows is whether activating a window shows the sidebar a Hide Sidebar took away: with the setting on, a hide
    /// lasts until another window comes to the front, which shows its own, as a Mac's frontmost window re-shows it.
    public static func reshows(activeOnly: Bool, frontmostChanged: Bool) -> Bool {
        activeOnly && frontmostChanged
    }
}
