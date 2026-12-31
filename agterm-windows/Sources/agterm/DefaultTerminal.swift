import AgtermWinKit
import Foundation
import NativeShim
import WinSDK

/// ConsoleHandoff is a console program Windows handed to agterm as its default terminal (#908): the handles
/// `nt_defterm_listen` delivered, which the pane's `PseudoConsole(handoff:)` then owns.
struct ConsoleHandoff: @unchecked Sendable {
    let input: HANDLE
    let output: HANDLE
    let signal: HANDLE
    let reference: HANDLE?
    let server: HANDLE?
    let client: HANDLE
    let title: String
    /// show is the program's SW_* show state, -1 when it asked for none.
    let show: Int32

    /// discard closes a handoff no pane took, which ends its console.
    func discard() {
        [input, output, signal, client].forEach { CloseHandle($0) }
        [reference, server].compactMap { $0 }.forEach { CloseHandle($0) }
    }
}

/// DefaultTerminal makes agterm Windows' default terminal application for this user (#908) and takes the consoles
/// Windows hands it. The chain is Windows' own: a console program started outside a terminal gets the console host named
/// by `HKCU\Console\%%Startup` DelegationConsole, here Windows Terminal's OpenConsole.exe that agterm ships, which creates
/// the DelegationTerminal class, agterm's, and hands it the console over the `ITerminalHandoff` interfaces, marshalled by
/// OpenConsoleProxy.dll. A session for a handoff runs the command `marker` + token, which `take` turns back into the
/// handoff when its pane starts; such a session never runs under Live sessions, as its program already runs.
enum DefaultTerminal {
    /// clsid is agterm's DelegationTerminal class.
    static let clsid = "{5C270304-1889-451F-BBC7-67FB692348ED}"
    /// openConsoleClsid is the class OpenConsole.exe serves as a console host: Windows Terminal's, built into the exe.
    static let openConsoleClsid = "{2EACA947-7F5F-4CFA-BA87-8F7FBEEFBE69}"
    /// proxyClsid is OpenConsoleProxy.dll's proxy/stub class, and `handoffIIDs` the interfaces it marshals.
    static let proxyClsid = "{3171DE52-6EFA-4AEF-8A9F-D02BD67E7A4F}"
    static let handoffIIDs = ["{59D55CCE-FC8A-48B4-ACE8-0A9286C6557F}", "{AA6B364F-4A50-4176-9002-0AE755E7B5EF}",
                              "{6F23DA90-15C5-4203-9DB0-64E73F1B1B00}", "{E686C757-9A35-4A1C-B3CE-0BCC8B5C69F4}",
                              "{746E6BC0-AB05-4E38-AB14-71E86763141F}"]
    /// windowsDecides is the `%%Startup` value for "Let Windows decide".
    static let windowsDecides = "{00000000-0000-0000-0000-000000000000}"
    /// marker starts a handed-over session's command.
    static let marker = "agterm-handoff:"

    nonisolated(unsafe) private static var pending: [String: ConsoleHandoff] = [:]
    private static let lock = NSLock()
    nonisolated(unsafe) private static var receive: (@Sendable (ConsoleHandoff, String) -> Void)?

    /// listen registers agterm's class, so the console host reaches this agterm; `onHandoff` runs on the main thread with
    /// each handoff's command, the session's to run. A second listen does nothing.
    static func listen(onHandoff: @escaping @MainActor (ConsoleHandoff, String) -> Void) {
        receive = { handoff, command in DispatchQueue.main.async { MainActor.assumeIsolated { onHandoff(handoff, command) } } }
        let result = nt_defterm_listen(Array(clsid.utf16) + [0], { _, input, output, signal, reference, server, client, title, show in
            guard let input, let output, let signal, let client else { return }
            let handoff = ConsoleHandoff(input: input, output: output, signal: signal, reference: reference, server: server, client: client,
                                         title: title.map { String(decodingCString: $0, as: UTF16.self) } ?? "", show: show)
            let token = UUID().uuidString
            DefaultTerminal.lock.withLock { DefaultTerminal.pending[token] = handoff }
            log("default terminal: a console handed over (\(handoff.title.isEmpty ? "untitled" : handoff.title))")
            DefaultTerminal.receive?(handoff, DefaultTerminal.marker + token)
        }, nil)
        log(.outcome(result >= 0), "default terminal: class \(result >= 0 ? "registered" : "not registered (0x\(String(UInt32(bitPattern: result), radix: 16)))")")
    }

    /// Held is what a launch made for a hand-over found before claiming anything: the program whose console Windows is
    /// handing over (its full path, empty when Windows would not say), or none within the wait, after which the class is
    /// revoked and a later one is turned down.
    enum Held: Equatable {
        case program(String)
        /// hidden is a program that asked for no window: turned down already, so Windows runs it in its own hidden console.
        case hidden
        case none
    }

    /// hold registers agterm's class and holds the hand-over this launch was made for, unanswered, so `claimStateDirectory`
    /// can turn down agterm-server's own console before it takes the state (#948). `answer` settles it.
    static func hold() -> Held {
        var image = [UInt16](repeating: 0, count: 1024)
        let length = nt_defterm_hold(Array(clsid.utf16) + [0], 5000, &image, Int32(image.count))
        switch length {
        case -3:
            log(.warn, "default terminal: refused a hidden program's console; Windows keeps it hidden")
            return .hidden
        case -2:
            log(.warn, "default terminal: could not register the class to hold a hand-over")
            return .none
        case ..<0:
            log(.warn, "default terminal: no hand-over within 5 s")
            return .none
        default: return .program(String(decoding: image.prefix(Int(length)), as: UTF16.self))
        }
    }

    /// answer takes the held hand-over, which reaches `listen`'s callback once the app is up, or turns it down, so Windows
    /// opens the program in its own console.
    /// It is false when the hand-over had stopped waiting for the answer, and Windows opened the program itself.
    @discardableResult
    static func answer(take: Bool) -> Bool {
        let waiting = nt_defterm_answer(take ? 1 : 0) != 0
        if !take || !waiting {
            log(.warn, "default terminal: \(waiting ? "refused a hand-over" : "a hand-over stopped waiting"); Windows opens the program in its own console")
        }
        return waiting
    }

    /// noticeOnce tells the user, once, why the program opened in Windows' console (#928). It is called after `answer` turned
    /// the hand-over down, so the program already runs and never waits on the banner. It shows again only once agterm has
    /// held its state in between (`noticeEnded`).
    static func noticeOnce(held: Bool) {
        guard Registry.string(saved, value: HandOverNotice.shownValue) == nil else { return }
        let icon = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()
            .appendingPathComponent("agterm.png")
        let iconPath = FileManager.default.fileExists(atPath: icon.path) ? icon.path : ""
        let ready = nt_toast_init(nil, 0, Array(NativeShell.appUserModelID.utf16) + [0], Array("agterm".utf16) + [0],
                                  Array(iconPath.utf16) + [0]) != 0
        let shown = ready && nt_toast_show(Array(HandOverNotice.toast(held: held).utf16) + [0], Array("handover".utf16) + [0],
                                           Array("agterm-default-terminal".utf16) + [0]) != 0
        // marked only once shown, so a banner Windows would not show (failed, or notifications off) is tried again next time
        let enabled = shown && nt_toast_enabled() != 0
        if enabled { Registry.write(saved, value: HandOverNotice.shownValue, "1") }
        log(.warn, "default terminal: the banner that says why was "
            + (enabled ? "shown" : shown ? "handed to Windows, which has agterm's notifications turned off" : "not shown"))
    }

    /// serverHoldsState is whether agterm-server is what holds the state lock this launch found taken: the processes that
    /// have the lock file open, as the Restart Manager lists them. A holder it cannot name (another user's, or Windows
    /// would not say) is not taken for the server, so the banner never blames it without seeing it.
    static func serverHoldsState(_ lockFile: URL) -> Bool {
        var pids = [UInt32](repeating: 0, count: 16)
        let path = lockFile.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } ?? "" }
            .replacingOccurrences(of: "/", with: "\\")
        let count = nt_file_holders(Array(path.utf16) + [0], &pids, Int32(pids.count))
        guard count > 0 else {
            log(.warn, "default terminal: could not tell who holds the state (\(count < 0 ? "Windows would not say" : "nobody listed"))")
            return false
        }
        let images = pids.prefix(Int(min(count, Int32(pids.count)))).compactMap(imagePath)
        log("default terminal: the state is held by \(images.isEmpty ? "a process agterm cannot name" : images.joined(separator: ", "))")
        // the lock is exclusive, so only its holder keeps the file open for long; another launch that tried the lock shows
        // here for a moment as well, and must not hide the server behind it
        return images.contains(where: HandOverClient.isServer)
    }

    private static func imagePath(_ pid: UInt32) -> String? {
        guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, pid) else { return nil }
        defer { CloseHandle(process) }
        var buffer = [WCHAR](repeating: 0, count: 32768)
        var size = DWORD(buffer.count)
        guard QueryFullProcessImageNameW(process, 0, &buffer, &size) else { return nil }
        return String(decoding: buffer[..<Int(size)], as: UTF16.self)
    }

    /// noticeEnded clears the mark of a banner shown, when agterm holds its state again: the next refusal is news again.
    static func noticeEnded() {
        if Registry.string(saved, value: HandOverNotice.shownValue) != nil { Registry.deleteValue(saved, value: HandOverNotice.shownValue) }
    }

    /// take is the handoff a session's `commandLine` names, once; nil for any other command, or one taken already.
    static func take(_ commandLine: String) -> ConsoleHandoff? {
        guard commandLine.hasPrefix(marker) else { return nil }
        let token = String(commandLine.dropFirst(marker.count))
        return lock.withLock { pending.removeValue(forKey: token) }
    }

    static func isHandoff(_ commandLine: String) -> Bool { commandLine.hasPrefix(marker) }

    // MARK: registration

    /// State is who Windows hands console programs to.
    enum State: Equatable {
        case agterm
        /// windows is conhost, Windows' own choice.
        case windows
        /// other is another terminal, Windows Terminal or one of its builds.
        case other
        /// missing is a copy without OpenConsole.exe or its proxy beside agterm.exe.
        case missing
        /// packaged is the MSIX package, whose registry writes stay inside it.
        case packaged
        /// unsupported is Windows 10, whose console host hands no console to another terminal.
        case unsupported

        /// canChoose is whether agterm can be turned on or off here.
        var canChoose: Bool { ![.missing, .packaged, .unsupported].contains(self) }
    }

    /// firstBuild is Windows 11's first build, the first whose console host delegates to a terminal.
    private static let firstBuild: UInt32 = 22000

    private static var folder: String { parent(SshLinkHandler.executable) }

    /// parent is a backslash path without its last part.
    private static func parent(_ path: String) -> String { path.lastIndex(of: "\\").map { String(path[..<$0]) } ?? path }
    private static var openConsole: String { folder + #"\OpenConsole.exe"# }
    private static var proxy: String { folder + #"\OpenConsoleProxy.dll"# }
    private static let startup = #"Console\%%Startup"#
    private static let saved = #"Software\agterm\DefaultTerminal"#
    /// choiceValues are the two values of Windows' choice, which agterm keeps and gives back one by one.
    private static let choiceValues = ["DelegationConsole", "DelegationTerminal"]

    static var state: State {
        if nt_is_packaged() != 0 { return .packaged }
        // the choice first, so a copy whose OpenConsole went missing can still be turned off
        if isChosen { return .agterm }
        let build = nt_windows_build()
        if build != 0, build < firstBuild { return .unsupported }
        guard FileManager.default.fileExists(atPath: openConsole), FileManager.default.fileExists(atPath: proxy) else { return .missing }
        return (Registry.string(startup, value: "DelegationTerminal") ?? windowsDecides) == windowsDecides ? .windows : .other
    }

    /// isChosen is Windows' choice naming agterm's class, whatever is beside agterm.exe.
    private static var isChosen: Bool {
        Registry.string(startup, value: "DelegationTerminal")?.caseInsensitiveCompare(clsid) == .orderedSame
    }

    /// Shared is a key OpenConsole's chain shares with other terminals (Windows Terminal's own unpackaged builds register
    /// the same classes): its path and the value agterm writes there.
    private struct Shared {
        let path: String
        let value: String?
        let data: String
    }

    private static var shared: [Shared] {
        let classes = #"Software\Classes\"#
        return [Shared(path: classes + #"CLSID\"# + openConsoleClsid + #"\LocalServer32"#, value: nil, data: "\"\(openConsole)\""),
                Shared(path: classes + #"CLSID\"# + proxyClsid + #"\InprocServer32"#, value: nil, data: proxy)]
            + handoffIIDs.map { Shared(path: classes + #"Interface\"# + $0 + #"\ProxyStubClsid32"#, value: nil, data: proxyClsid) }
    }

    private static let displaced = saved + #"\Displaced"#

    /// register writes agterm's class, OpenConsole's and the proxy's for this user, keeps the choice and any other
    /// terminal's registrations it replaces, and makes agterm the default terminal.
    @discardableResult
    static func register() -> Bool {
        let classes = #"Software\Classes\"#
        // the first registration keeps every shared key another terminal already holds, even one with agterm's own value,
        // so unregister leaves that terminal working; later ones find agterm's own values there
        if Registry.string(saved, value: "DelegationTerminal") == nil {
            for key in shared {
                if let held = Registry.string(key.path, value: key.value) { Registry.write(displaced, value: key.path, held) }
            }
        }
        // the choice agterm replaces now, which a user may have changed in Windows since an earlier registration
        if !isChosen {
            // each value on its own, an absent one kept as absent, so unregister leaves them exactly as they were
            for name in choiceValues { Registry.write(saved, value: name, TerminalChoice.saved(Registry.string(startup, value: name))) }
            Registry.write(saved, value: "Format", TerminalChoice.format)
        }
        var ok = Registry.write(classes + #"CLSID\"# + clsid, value: nil, "agterm default terminal")
            && Registry.write(classes + #"CLSID\"# + clsid + #"\LocalServer32"#, value: nil, "\"\(SshLinkHandler.executable)\"")
            && Registry.write(classes + #"CLSID\"# + proxyClsid + #"\InprocServer32"#, value: "ThreadingModel", "Both")
        for key in shared {
            ok = ok && Registry.write(key.path, value: key.value, key.data)
        }
        ok = ok && Registry.write(startup, value: "DelegationConsole", openConsoleClsid)
            && Registry.write(startup, value: "DelegationTerminal", clsid)
        log(.outcome(ok), "default terminal: \(ok ? "agterm is the default terminal" : "registration failed")")
        return ok
    }

    /// unregister gives the choice back as agterm found it, value by value (an absent one deleted), unless the user picked
    /// another terminal since, and puts back the shared keys it displaced, removing those it wrote that still point into
    /// its folder.
    static func unregister() {
        let classes = #"Software\Classes\"#
        // nothing to undo when agterm never registered: shared keys with agterm's values may be another terminal's
        guard Registry.string(saved, value: "DelegationTerminal") != nil else {
            Registry.deleteTree(classes + #"CLSID\"# + clsid)
            // only the banner's mark can be there (#928)
            Registry.deleteTree(saved)
            return
        }
        // a terminal the user picked since stays theirs
        if isChosen {
            let format = Registry.string(saved, value: "Format")
            for name in choiceValues {
                if let value = TerminalChoice.restored(Registry.string(saved, value: name), format: format) {
                    Registry.write(startup, value: name, value)
                } else {
                    Registry.deleteValue(startup, value: name)
                }
            }
        }
        for key in shared where Registry.string(key.path, value: key.value)?.caseInsensitiveCompare(key.data) == .orderedSame {
            if let previous = Registry.string(displaced, value: key.path) {
                Registry.write(key.path, value: key.value, previous)
            } else {
                // only the subkey agterm wrote; the class or interface above it goes only when nothing else is left there
                Registry.deleteTree(key.path)
                Registry.deleteIfEmpty(parent(key.path))
            }
        }
        Registry.deleteTree(saved)
        Registry.deleteTree(classes + #"CLSID\"# + clsid)
        log("default terminal: agterm is no longer the default terminal")
    }

    /// openWindowsSettings opens Windows' own picker, System ▸ Advanced ▸ Terminal.
    static func openWindowsSettings() {
        ShellExecuteW(nil, Array("open".utf16) + [0], Array("ms-settings:developers".utf16) + [0], nil, nil, SW_SHOWNORMAL)
    }
}
