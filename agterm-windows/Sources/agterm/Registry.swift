import Foundation
import WinSDK

/// Registry reads and writes this user's keys (HKEY_CURRENT_USER) for the handlers agterm registers: `ssh://` links
/// (#909) and the default terminal (#908).
enum Registry {
    private static let currentUser = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))  // HKEY_CURRENT_USER

    /// classesRoot is HKEY_CLASSES_ROOT: this user's classes over the machine's, what Windows actually uses.
    static let classesRoot = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0000)))

    private static func wide(_ text: String) -> [UInt16] { Array(text.utf16) + [0] }

    /// string is the REG_SZ `value` of `path` under `root` (this user's keys when nil), its default value for nil; nil when
    /// there is none.
    static func string(_ path: String, value: String? = nil, root: HKEY? = nil) -> String? {
        let root = root ?? currentUser
        var size: DWORD = 0
        let name = value.map(wide)
        guard RegGetValueW(root, wide(path), name, DWORD(RRF_RT_REG_SZ), nil, nil, &size) == ERROR_SUCCESS, size > 0 else { return nil }
        var buffer = [UInt16](repeating: 0, count: Int(size) / 2 + 1)
        guard RegGetValueW(root, wide(path), name, DWORD(RRF_RT_REG_SZ), nil, &buffer, &size) == ERROR_SUCCESS else { return nil }
        return String(decodingCString: buffer, as: UTF16.self)
    }

    /// write sets `value` of `path` (its default value for nil) to `data`, creating the key.
    @discardableResult
    static func write(_ path: String, value: String?, _ data: String) -> Bool {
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

    static func deleteTree(_ path: String) {
        _ = RegDeleteTreeW(currentUser, wide(path))
        _ = RegDeleteKeyW(currentUser, wide(path))
    }

    /// deleteIfEmpty removes `path` only when it holds no subkey and no value, so a key another program also uses stays.
    static func deleteIfEmpty(_ path: String) {
        var key: HKEY?
        guard RegOpenKeyExW(currentUser, wide(path), 0, DWORD(KEY_QUERY_VALUE), &key) == ERROR_SUCCESS, let key else { return }
        var subkeys: DWORD = 0, values: DWORD = 0
        let read = RegQueryInfoKeyW(key, nil, nil, nil, &subkeys, nil, nil, &values, nil, nil, nil, nil)
        RegCloseKey(key)
        if read == ERROR_SUCCESS, subkeys == 0, values == 0 { _ = RegDeleteKeyW(currentUser, wide(path)) }
    }

    static func deleteValue(_ path: String, value: String) {
        _ = RegDeleteKeyValueW(currentUser, wide(path), wide(value))
    }
}
