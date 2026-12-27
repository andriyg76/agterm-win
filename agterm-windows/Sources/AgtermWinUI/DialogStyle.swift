import WinSDK

/// DialogFace is a dialog control's font: Settings and the windows AgtermWinUI shares make one font per face.
public enum DialogFace { case body, heading, caption }

/// DialogButton holds the styles dialog buttons are made with.
public enum DialogButton {
    public static let push = Int32(BS_PUSHBUTTON) | Int32(WS_TABSTOP)
}
