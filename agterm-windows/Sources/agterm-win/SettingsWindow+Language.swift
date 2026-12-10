import AgtermWinKit
import WinSDK

extension SettingsWindow {
    /// languageTags are the Language list's rows: nil follows Windows, then the manifest's languages in its order.
    static var languageTags: [String?] { [nil] + L10n.manifest.languages.map(\.tag) }

    /// systemLanguage is the language "Same as Windows" stands for right now.
    private static var systemLanguage: String {
        LanguageChoice.resolve(chosen: nil, preferred: SystemLanguage.preferred, homeRegion: SystemLanguage.homeRegion,
                               manifest: L10n.manifest)
    }

    func addLanguage() {
        let manifest = L10n.manifest
        let system = Self.systemLanguage
        add("STATIC", L10n.t("settings.language.label"), 0, 28, 48, 300, 18)
        let combo = add("COMBOBOX", "", Self.dropList, 28, 68, 220, 300, id: Control.language.rawValue)
        let followsWindows = L10n.t("settings.language.system", ["language": manifest.entry(system)?.endonym ?? system])
        let chosen = original.general.language.flatMap(manifest.entry)?.tag
        fill(combo, [followsWindows] + manifest.languages.map(\.endonym), selected: Self.languageTags.firstIndex(of: chosen) ?? 0)
        add("STATIC", L10n.t("settings.language.dialect"), 0, 28, 112, 300, 18)
        add("COMBOBOX", "", Self.dropList, 28, 132, 220, 300, id: Control.dialect.rawValue)
        add("STATIC", L10n.t("settings.language.dialectHint"), 0, 28, 164, 440, 36)
        fillDialects(selecting: original.general.dialect)
    }

    /// languageCommand answers Language's controls; false for another section's.
    func languageCommand(_ id: Int32, notification: Int32) -> Bool {
        guard id == Control.language.rawValue, notification == CBN_SELCHANGE else { return false }
        fillDialects(selecting: dialect)
        return true
    }

    /// fillDialects lists the dialects of the language the Language list shows, keeping `tag` when it is one of them;
    /// the list stays visible and is disabled when that language has none.
    private func fillDialects(selecting tag: String?) {
        let combo = item(.dialect)
        SendMessageW(combo, UINT(CB_RESETCONTENT), 0, 0)
        let dialects = shownDialects
        let selected = dialects.firstIndex { $0.tag.caseInsensitiveCompare(tag ?? "") == .orderedSame }.map { $0 + 1 } ?? 0
        fill(combo, [L10n.t("settings.language.dialectNone")] + dialects.map(\.endonym), selected: selected)
        EnableWindow(combo, dialects.isEmpty ? false : true)
    }

    /// shownDialects are the dialects of the language the Language list now names.
    private var shownDialects: [LocaleManifest.Entry] { L10n.manifest.dialects(of: language ?? Self.systemLanguage) }

    /// language is the Language list's choice, nil to follow Windows.
    var language: String? {
        let tags = Self.languageTags
        let chosen = row(.language)
        return tags.indices.contains(chosen) ? tags[chosen] : nil
    }

    /// dialect is the Dialect list's choice. None keeps a saved dialect of another language, which shows again once its
    /// language does; it clears one of the language shown.
    var dialect: String? {
        let dialects = shownDialects
        let chosen = row(.dialect) - 1
        if dialects.indices.contains(chosen) { return dialects[chosen].tag }
        guard let saved = original.general.dialect, !dialects.contains(where: { $0.tag.caseInsensitiveCompare(saved) == .orderedSame })
        else { return nil }
        return saved
    }
}
