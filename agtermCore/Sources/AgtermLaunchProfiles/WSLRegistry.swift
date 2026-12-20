#if os(Windows)
import WinSDK

extension LaunchProfiles {
    /// wslHasDistributions is whether HKCU's Lxss key holds a distribution (a `{GUID}` subkey). Without WSL installed,
    /// the inbox wsl.exe answers any call by starting `wsl --update --confirm` in a console of its own, which no
    /// CREATE_NO_WINDOW hides (#818), so a listing runs only when there is something to list.
    public static func wslHasDistributions() -> Bool {
        let user = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))  // HKEY_CURRENT_USER
        var key: HKEY?
        guard RegOpenKeyExW(user, Array(#"Software\Microsoft\Windows\CurrentVersion\Lxss"#.utf16) + [0], 0, 0x20019, &key) == 0,  // KEY_READ
              let key else { return false }
        defer { RegCloseKey(key) }
        var index: DWORD = 0
        while true {
            var name = [UInt16](repeating: 0, count: 64)
            var length = DWORD(name.count)
            guard RegEnumKeyExW(key, index, &name, &length, nil, nil, nil, nil) == 0 else { return false }
            if name.first == UInt16(UInt8(ascii: "{")) { return true }
            index += 1
        }
    }
}
#endif
