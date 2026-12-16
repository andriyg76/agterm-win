import Foundation

/// PhoneHoldPolicy decides when agterm-win holds an agent's question for a paired phone, as the Mac's
/// `ControlServer.mayHoldQuestion` does since umputun/agterm#1197 (#624): only while this PC and every Mac or PC attached
/// to its sessions is away, whichever session they show, and never for a pane an attached viewer reports shown. The
/// same away check gates the phone's alerts, so a PC coming into use hands held questions back at the next sweep.
public enum PhoneHoldPolicy {
    /// away is whether nobody is at this PC (`pcInUse` false) or at an attached Mac or PC (`viewerInUse` false).
    public static func away(pcInUse: Bool, viewerInUse: Bool) -> Bool {
        !pcInUse && !viewerInUse
    }

    /// mayHold is whether a question for a pane may be held: a phone is paired, everyone is away, the phone's catalog
    /// serves the session's window, and no attached viewer shows the pane.
    public static func mayHold(phonePaired: Bool, away: Bool, servesWindow: Bool, viewedByAttached: Bool) -> Bool {
        phonePaired && away && servesWindow && !viewedByAttached
    }
}
