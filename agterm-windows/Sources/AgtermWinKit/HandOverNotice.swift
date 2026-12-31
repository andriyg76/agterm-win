/// HandOverNotice is the one banner a refused console hand-over brings (#928): agterm is Windows' default terminal, but an
/// agterm-server on this PC holds the state directory, so the launch Windows made only turned the hand-over down and the
/// program opened in Windows' own console. agterm's Settings are out of reach then, as agterm cannot start, so the banner
/// names Windows' own setting and its button opens that page.
public enum HandOverNotice {
    /// shownValue, under the default terminal's saved key, marks the banner shown until agterm starts again on its own.
    public static let shownValue = "HandOverNotice"
    /// settingsURI is the Windows Settings page that holds the default terminal choice.
    public static let settingsURI = "ms-settings:developers"
    public static var title: String { L10n.t("handOver.title") }
    static var setting: String { L10n.t("handOver.setting") }

    /// body says why: another program holds agterm's state folder (agterm-server, as a running agterm-win would have
    /// taken the program itself), or agterm could not use that folder at all.
    public static func body(held: Bool) -> String {
        L10n.t(held ? "handOver.held" : "handOver.noFolder") + " " + setting
    }

    /// toast is the banner's XML; clicking it, or its button, opens `settingsURI`.
    public static func toast(held: Bool) -> String {
        let body = body(held: held)
        return "<toast activationType=\"protocol\" launch=\"\(settingsURI)\"><visual><binding template=\"ToastGeneric\">"
            + "<text>\(NotificationRules.escaped(title))</text><text>\(NotificationRules.escaped(body))</text></binding></visual>"
            + "<actions><action content=\"\(NotificationRules.escaped(L10n.t("handOver.open")))\" activationType=\"protocol\" arguments=\"\(settingsURI)\"/></actions></toast>"
    }
}
