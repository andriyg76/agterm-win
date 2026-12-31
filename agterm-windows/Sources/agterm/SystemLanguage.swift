import WinSDK

/// SystemLanguage is what Windows says the user reads, which Settings ▸ Language's "Same as Windows" follows.
enum SystemLanguage {
    /// preferred is the user's display languages in order, as BCP 47 tags.
    static var preferred: [String] {
        var count: ULONG = 0
        var size: ULONG = 0
        guard GetUserPreferredUILanguages(DWORD(MUI_LANGUAGE_NAME), &count, nil, &size), size > 0 else { return [] }
        var buffer = [WCHAR](repeating: 0, count: Int(size))
        guard GetUserPreferredUILanguages(DWORD(MUI_LANGUAGE_NAME), &count, &buffer, &size) else { return [] }
        return buffer.split(separator: 0).map { String(decoding: $0, as: UTF16.self) }
    }

    /// homeRegion is the Windows home region's ISO 3166 code; nil for a UN M.49 area such as 419.
    static var homeRegion: String? {
        var buffer = [WCHAR](repeating: 0, count: 16)
        let length = GetUserDefaultGeoName(&buffer, Int32(buffer.count))
        guard length > 1 else { return nil }
        let name = String(decoding: buffer.prefix(Int(length) - 1), as: UTF16.self)
        return name.allSatisfy(\.isLetter) ? name : nil
    }
}
