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
        guard Registry.string(classes + progID + #"\shell\open\command"#)?.caseInsensitiveCompare(command) == .orderedSame else { return .off }
        if let choice = userChoices.lazy.compactMap({ Registry.string($0, value: "ProgId") }).first {
            return choice == progID ? .agterm : .registered(other: choice)
        }
        // with no choice made, the scheme's own key decides, which register leaves to an app that holds it
        if let held = Registry.string(#"ssh\shell\open\command"#, root: Registry.classesRoot), held.caseInsensitiveCompare(command) != .orderedSame {
            let program = held.split(separator: "\"").first.map(String.init) ?? held
            return .registered(other: program.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? program)
        }
        return .agterm
    }

    /// register writes agterm's keys; the `ssh` scheme's own key only when it is free or already agterm's.
    @discardableResult
    static func register() -> Bool {
        let command = command, icon = "\"\(executable)\",0"
        var ok = Registry.write(classes + progID, value: nil, "agterm ssh link")
            && Registry.write(classes + progID, value: "URL Protocol", "")
            && Registry.write(classes + progID + #"\DefaultIcon"#, value: nil, icon)
            && Registry.write(classes + progID + #"\shell\open\command"#, value: nil, command)
            && Registry.write(capabilities, value: "ApplicationName", "agterm")
            && Registry.write(capabilities, value: "ApplicationDescription", "A simply good terminal with a full control API.")
            && Registry.write(capabilities + #"\URLAssociations"#, value: SshLink.scheme, progID)
            && Registry.write(registeredApplications, value: "agterm", capabilities)
        // the merged view, so a machine-wide handler is found too and never shadowed by a key of this user's
        let held = Registry.string(#"ssh\shell\open\command"#, root: Registry.classesRoot)
        if held == nil || held?.caseInsensitiveCompare(command) == .orderedSame {
            ok = ok && Registry.write(classes + "ssh", value: nil, "URL:ssh")
                && Registry.write(classes + "ssh", value: "URL Protocol", "")
                && Registry.write(classes + #"ssh\DefaultIcon"#, value: nil, icon)
                && Registry.write(classes + #"ssh\shell\open\command"#, value: nil, command)
        }
        changed()
        log(.outcome(ok), "ssh links: \(ok ? "registered" : "registration failed") for \(executable)")
        return ok
    }

    /// unregister removes agterm's keys, and the `ssh` scheme's only while it still runs agterm. Windows' choice for
    /// `ssh` is protected, so one naming agterm stays behind: Default apps then opens for the user to pick another app.
    static func unregister() {
        let chosen = userChoices.lazy.compactMap({ Registry.string($0, value: "ProgId") }).first == progID
        if Registry.string(classes + #"ssh\shell\open\command"#)?.caseInsensitiveCompare(command) == .orderedSame { Registry.deleteTree(classes + "ssh") }
        Registry.deleteTree(classes + progID)
        Registry.deleteValue(registeredApplications, value: "agterm")
        Registry.deleteTree(capabilities + #"\URLAssociations"#)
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

    /// changed tells Explorer and Settings that an association changed.
    private static func changed() {
        SHChangeNotify(LONG(SHCNE_ASSOCCHANGED), UINT(SHCNF_IDLIST), nil, nil)
    }
}
