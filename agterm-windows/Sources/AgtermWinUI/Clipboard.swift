import WinSDK

/// Clipboard writes text to the Windows clipboard for agterm and agterm-server's tray icon.
public enum Clipboard {
    /// write puts `text` (UTF-16, NUL-terminated) on the clipboard; `concealed` keeps it out of the clipboard history, the
    /// cloud clipboard and clipboard monitors, as a pairing code must be.
    public static func write(_ text: [UInt16], owner: HWND?, concealed: Bool = false) {
        guard OpenClipboard(owner) else { return }
        defer { CloseClipboard() }
        EmptyClipboard()
        guard let memory = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(text.count * 2)), let pointer = GlobalLock(memory) else { return }
        text.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        GlobalUnlock(memory)
        SetClipboardData(UINT(CF_UNICODETEXT), memory)
        guard concealed else { return }
        for format in ["CanIncludeInClipboardHistory", "CanUploadToCloudClipboard"] {
            guard let flag = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(MemoryLayout<DWORD>.size)), let value = GlobalLock(flag) else { continue }
            value.storeBytes(of: DWORD(0), as: DWORD.self)
            GlobalUnlock(flag)
            SetClipboardData(RegisterClipboardFormatW(Array(format.utf16) + [0]), flag)
        }
        SetClipboardData(RegisterClipboardFormatW(Array("ExcludeClipboardContentFromMonitorProcessing".utf16) + [0]), GlobalAlloc(UINT(GMEM_MOVEABLE), 1))
    }
}
