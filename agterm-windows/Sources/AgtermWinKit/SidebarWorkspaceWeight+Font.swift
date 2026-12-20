import agtermCore

extension SidebarWorkspaceWeight {
    /// fontWeight is the DirectWrite weight the drawn sidebar gives a workspace's name, as a Mac's `Font.Weight` for it:
    /// light 300, regular 400 (a session name's), medium 500, semibold 600 and bold 700.
    public var fontWeight: Int32 {
        switch self {
        case .light: 300
        case .regular: 400
        case .medium: 500
        case .semibold: 600
        case .bold: 700
        }
    }
}
