import Foundation

/// WindowsShellPrompt makes a Windows shell report its working directory with OSC 9;9, the sequence ConPTY passes
/// through: agterm-win's profiles and agterm-server-win's panes start cmd and PowerShell with it.
public enum WindowsShellPrompt {
    /// cmd is a `prompt` command; it replaces a PROMPT of the user's own, which cmd offers no way to wrap.
    public static let cmd = #"prompt $e]9;9;$P$e\$P$G"#

    /// powerShell wraps whatever prompt the profile left, so a prompt theme keeps working; Windows PowerShell 5.1
    /// has no `e escape, hence [char]27.
    public static let powerShell = #"""
    $global:__agtermPrompt = $function:prompt
    function global:prompt {
        $location = $executionContext.SessionState.Path.CurrentLocation
        if ($location.Provider.Name -eq 'FileSystem') { [Console]::Write("$([char]27)]9;9;$($location.ProviderPath)$([char]27)\") }
        if ($global:__agtermPrompt) { & $global:__agtermPrompt } else { "PS $location> " }
    }
    """#

    /// encoded is `-EncodedCommand`'s form: base64 of the UTF-16LE script, which no quoting can break.
    public static func encoded(_ script: String) -> String {
        Data(script.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }).base64EncodedString()
    }
}
