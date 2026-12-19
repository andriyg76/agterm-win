/// SshDefaultShell is what agterm-win says about sshd's DefaultShell (`HKLM\SOFTWARE\OpenSSH`), which names agterm-sh.exe.
public enum SshDefaultShell {
    /// formerNotice is what to tell the user when DefaultShell still names the shim by its name before #630: that copy no
    /// longer ships, so sshd cannot start a session, and only an administrator can repoint it.
    public static func formerNotice(defaultShell: String?) -> String? {
        guard let defaultShell, defaultShell.lowercased().hasSuffix(#"\agterm-ssh.exe"#) else { return nil }
        let renamed = String(defaultShell.dropLast("agterm-ssh.exe".count)) + "agterm-sh.exe"
        return "sshd's DefaultShell names agterm-ssh.exe, which agterm-win no longer ships, so ssh logins to this PC fail; in an administrator PowerShell run "
            + "New-ItemProperty HKLM:\\SOFTWARE\\OpenSSH DefaultShell -Value \"\(renamed)\" -PropertyType String -Force"
    }
}
