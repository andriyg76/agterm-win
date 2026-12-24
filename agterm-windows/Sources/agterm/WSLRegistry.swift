import AgtermWinKit
import WinSDK

enum WSLRegistry {
    /// hasDistributions is whether HKCU's Lxss key holds a distribution (a `{GUID}` subkey). Without WSL installed,
    /// the inbox wsl.exe starts `wsl --update --confirm` in a console of its own, which no CREATE_NO_WINDOW hides (#818),
    /// so a listing is only worth running when there is something to list.
    static func hasDistributions() -> Bool {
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

    /// distributionNames are the WSL distributions' names, read from the same key, sorted; Settings ▸ System offers them
    /// for an `ssh://` link's ssh (#909).
    static func distributionNames() -> [String] {
        let user = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))  // HKEY_CURRENT_USER
        let base = #"Software\Microsoft\Windows\CurrentVersion\Lxss"#
        var key: HKEY?
        guard RegOpenKeyExW(user, Array(base.utf16) + [0], 0, 0x20019, &key) == 0, let key else { return [] }  // KEY_READ
        defer { RegCloseKey(key) }
        var names: [String] = []
        var index: DWORD = 0
        while true {
            var sub = [UInt16](repeating: 0, count: 64)
            var length = DWORD(sub.count)
            guard RegEnumKeyExW(key, index, &sub, &length, nil, nil, nil, nil) == 0 else { break }
            index += 1
            guard sub.first == UInt16(UInt8(ascii: "{")) else { continue }
            var size: DWORD = 0
            let path = Array((base + "\\" + String(decodingCString: sub, as: UTF16.self)).utf16) + [0]
            let value = Array("DistributionName".utf16) + [0]
            guard RegGetValueW(user, path, value, DWORD(RRF_RT_REG_SZ), nil, nil, &size) == 0, size > 0 else { continue }
            var buffer = [UInt16](repeating: 0, count: Int(size) / 2 + 1)
            guard RegGetValueW(user, path, value, DWORD(RRF_RT_REG_SZ), nil, &buffer, &size) == 0 else { continue }
            let name = String(decodingCString: buffer, as: UTF16.self)
            if SshRunner.isName(name) { names.append(name) }
        }
        return names.sorted()
    }
}
