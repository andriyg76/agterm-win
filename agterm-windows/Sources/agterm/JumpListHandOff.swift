import AgtermWinKit
import Foundation
import NativeShim
import WinSDK

/// JumpListHandOff carries a Jump List task (#833) from the process the task started to the agterm already running on
/// the same state directory: a WM_COPYDATA to that agterm's app message window, the one its global hotkey and clicked
/// toasts already reach.
enum JumpListHandOff {
    static let className = "agterm-app"

    /// send hands `task` over and lets the receiver come to the front; false when no agterm serves `stateDirectory` or
    /// it did not take the task, and this process starts agterm itself.
    static func send(_ task: JumpListTask, stateDirectory: String) -> Bool {
        send(task.rawValue, tag: JumpListTask.copyDataTag, stateDirectory: stateDirectory)
    }

    /// sendLink hands an `ssh://` link Windows passed this process (#909) to the running agterm, as `send` a task.
    static func sendLink(_ link: String, stateDirectory: String) -> Bool {
        send(link, tag: SshLink.copyDataTag, stateDirectory: stateDirectory)
    }

    private static func send(_ text: String, tag: UInt, stateDirectory: String) -> Bool {
        let name = Array(JumpListTask.windowName(stateDirectory: stateDirectory).utf16) + [0]
        // HWND_MESSAGE: the message-only windows, where the app window lives
        guard let window = FindWindowExW(HWND(bitPattern: -3), nil, Array(className.utf16) + [0], name) else { return false }
        var owner: DWORD = 0
        GetWindowThreadProcessId(window, &owner)
        // the person clicked the task, so this process may bring a window forward and passes that right on
        AllowSetForegroundWindow(owner)
        var payload = Array(text.utf16)
        var result: DWORD_PTR = 0
        let sent = payload.withUnsafeMutableBytes { bytes -> LRESULT in
            var data = COPYDATASTRUCT(dwData: ULONG_PTR(tag), cbData: DWORD(bytes.count), lpData: bytes.baseAddress)
            return withUnsafeMutablePointer(to: &data) { pointer in
                SendMessageTimeoutW(window, UINT(WM_COPYDATA), 0, LPARAM(Int(bitPattern: pointer)), UINT(SMTO_ABORTIFHUNG), 5000, &result)
            }
        }
        return sent != 0 && result == 1
    }

    /// received is the task a WM_COPYDATA's `lParam` carries, nil when it is another sender's data.
    static func received(_ lParam: LPARAM) -> JumpListTask? {
        guard let data = UnsafePointer<COPYDATASTRUCT>(bitPattern: Int(lParam))?.pointee,
              data.dwData == ULONG_PTR(JumpListTask.copyDataTag), let bytes = data.lpData, data.cbData % 2 == 0, data.cbData <= 256 else { return nil }
        let units = UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt16.self), count: Int(data.cbData) / 2)
        return JumpListTask(rawValue: String(decoding: units, as: UTF16.self))
    }

    /// receivedLink is the `ssh://` link a WM_COPYDATA's `lParam` carries, nil when it is another sender's data.
    static func receivedLink(_ lParam: LPARAM) -> String? {
        guard let data = UnsafePointer<COPYDATASTRUCT>(bitPattern: Int(lParam))?.pointee, data.dwData == ULONG_PTR(SshLink.copyDataTag),
              let bytes = data.lpData, data.cbData % 2 == 0, data.cbData <= DWORD(SshLink.maxLength * 2) else { return nil }
        let units = UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt16.self), count: Int(data.cbData) / 2)
        return String(decoding: units, as: UTF16.self)
    }
}
