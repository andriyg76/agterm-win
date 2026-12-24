import AgtermWinKit
import Foundation
import NativeShim
import WinSDK

/// SshLinkHandler registers agterm as a handler of `ssh://` links for this user (#909): the `agterm.ssh` ProgID, the
/// `ssh` scheme when no other app holds it, and agterm's Capabilities, so Settings ▸ Apps ▸ Default apps lists agterm for
/// the link type. Windows lets no app make itself the default over the user's own choice: when another app is chosen,
/// `openDefaultApps` opens Windows' page for agterm. The MSIX package declares the scheme in its manifest instead, since
/// its registry writes stay in the package.
enum SshLinkHandler {
    static let progID = "agterm.ssh"
    private static let classes = #"Software\Classes\"#
    private static let capabilities = #"Software\agterm\Capabilities"#
    private static let registeredApplications = #"Software\RegisteredApplications"#
    private static let userChoices = [#"Software\Microsoft\Windows\Shell\Associations\UrlAssociations\ssh\UserChoiceLatest"#,
                                      #"Software\Microsoft\Windows\Shell\Associations\UrlAssociations\ssh\UserChoice"#]

    /// State is who opens `ssh://` links for this user.
    enum State: Equatable {
        /// agterm opens them.
        case agterm
        /// registered is agterm registered while the user chose `other` (a ProgID) in Default apps.
        case registered(other: String)
        /// off is agterm not registered.
        case off
        /// packaged is the MSIX package, whose manifest registers the scheme.
        case packaged
    }

    static var executable: String {
        (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).path.replacingOccurrences(of: "/", with: "\\")
    }

    private static var command: String { SshLink.handlerCommand(executable: executable) }

    static var state: State {
        if nt_is_packaged() != 0 { return .packaged }
        guard readString(classes + progID + #"\shell\open\command"#)?.caseInsensitiveCompare(command) == .orderedSame else { return .off }
        if let choice = userChoices.lazy.compactMap({ readString($0, value: "ProgId") }).first {
            return choice == progID ? .agterm : .registered(other: choice)
        }
        // with no choice made, the scheme's own key decides, which register leaves to an app that holds it
        if let held = readString(#"ssh\shell\open\command"#, root: classesRoot), held.caseInsensitiveCompare(command) != .orderedSame {
            let program = held.split(separator: "\"").first.map(String.init) ?? held
            return .registered(other: program.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? program)
        }
        return .agterm
    }

    /// register writes agterm's keys; the `ssh` scheme's own key only when it is free or already agterm's.
    @discardableResult
    static func register() -> Bool {
        let command = command, icon = "\"\(executable)\",0"
        var ok = writeString(classes + progID, value: nil, "agterm ssh link")
            && writeString(classes + progID, value: "URL Protocol", "")
            && writeString(classes + progID + #"\DefaultIcon"#, value: nil, icon)
            && writeString(classes + progID + #"\shell\open\command"#, value: nil, command)
            && writeString(capabilities, value: "ApplicationName", "agterm")
            && writeString(capabilities, value: "ApplicationDescription", "A simply good terminal with a full control API.")
            && writeString(capabilities + #"\URLAssociations"#, value: SshLink.scheme, progID)
            && writeString(registeredApplications, value: "agterm", capabilities)
        // the merged view, so a machine-wide handler is found too and never shadowed by a key of this user's
        let held = readString(#"ssh\shell\open\command"#, root: classesRoot)
        if held == nil || held?.caseInsensitiveCompare(command) == .orderedSame {
            ok = ok && writeString(classes + "ssh", value: nil, "URL:ssh")
                && writeString(classes + "ssh", value: "URL Protocol", "")
                && writeString(classes + #"ssh\DefaultIcon"#, value: nil, icon)
                && writeString(classes + #"ssh\shell\open\command"#, value: nil, command)
        }
        changed()
        log(.outcome(ok), "ssh links: \(ok ? "registered" : "registration failed") for \(executable)")
        return ok
    }

    /// unregister removes agterm's keys, and the `ssh` scheme's only while it still runs agterm. Windows' choice for
    /// `ssh` is protected, so one naming agterm stays behind: Default apps then opens for the user to pick another app.
    static func unregister() {
        let chosen = userChoices.lazy.compactMap({ readString($0, value: "ProgId") }).first == progID
        if readString(classes + #"ssh\shell\open\command"#)?.caseInsensitiveCompare(command) == .orderedSame { deleteTree(classes + "ssh") }
        deleteTree(classes + progID)
        deleteValue(registeredApplications, value: "agterm")
        deleteTree(capabilities + #"\URLAssociations"#)
        changed()
        log("ssh links: unregistered\(chosen ? "; Windows still names agterm for ssh, Default apps opened" : "")")
        if chosen {
            ShellExecuteW(nil, Array("open".utf16) + [0], Array("ms-settings:defaultapps".utf16) + [0], nil, nil, SW_SHOWNORMAL)
        }
    }

    /// openDefaultApps opens Windows' Default apps page for agterm, where the user picks it for `ssh`.
    static func openDefaultApps() {
        ShellExecuteW(nil, Array("open".utf16) + [0], Array("ms-settings:defaultapps?registeredAppUser=agterm".utf16) + [0], nil, nil,
                      SW_SHOWNORMAL)
    }

    // MARK: registry

    private static let currentUser = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))  // HKEY_CURRENT_USER

    private static func wide(_ text: String) -> [UInt16] { Array(text.utf16) + [0] }

    // HKEY_CLASSES_ROOT: this user's classes over the machine's, the scheme handler Windows falls back to
    private static let classesRoot = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0000)))

    private static func readString(_ path: String, value: String? = nil, root: HKEY? = nil) -> String? {
        let root = root ?? currentUser
        var size: DWORD = 0
        let name = value.map(wide)
        guard RegGetValueW(root, wide(path), name, DWORD(RRF_RT_REG_SZ), nil, nil, &size) == ERROR_SUCCESS, size > 0 else { return nil }
        var buffer = [UInt16](repeating: 0, count: Int(size) / 2 + 1)
        guard RegGetValueW(root, wide(path), name, DWORD(RRF_RT_REG_SZ), nil, &buffer, &size) == ERROR_SUCCESS else { return nil }
        return String(decodingCString: buffer, as: UTF16.self)
    }

    private static func writeString(_ path: String, value: String?, _ data: String) -> Bool {
        var key: HKEY?
        guard RegCreateKeyExW(currentUser, wide(path), 0, nil, 0, DWORD(KEY_SET_VALUE), nil, &key, nil) == ERROR_SUCCESS, let key else {
            return false
        }
        defer { RegCloseKey(key) }
        let bytes = wide(data)
        return bytes.withUnsafeBytes { raw in
            RegSetValueExW(key, value.map(wide), 0, DWORD(REG_SZ), raw.baseAddress?.assumingMemoryBound(to: BYTE.self), DWORD(raw.count))
        } == ERROR_SUCCESS
    }

    private static func deleteTree(_ path: String) {
        _ = RegDeleteTreeW(currentUser, wide(path))
        _ = RegDeleteKeyW(currentUser, wide(path))
    }

    private static func deleteValue(_ path: String, value: String) {
        _ = RegDeleteKeyValueW(currentUser, wide(path), wide(value))
    }

    /// changed tells Explorer and Settings that an association changed.
    private static func changed() {
        SHChangeNotify(LONG(SHCNE_ASSOCCHANGED), UINT(SHCNF_IDLIST), nil, nil)
    }
}
