import AgtermWinKit
import WinSDK

extension SettingsWindow {
    /// languageTags are the Language list's rows: nil follows Windows, then the manifest's languages in its order.
    static var languageTags: [String?] { [nil] + L10n.manifest.locales.map(\.tag) }

    func addLanguage() {
        let manifest = L10n.manifest
        let system = LanguageChoice.resolve(chosen: nil, preferred: SystemLanguage.preferred, homeRegion: SystemLanguage.homeRegion,
                                            manifest: manifest)
        add("STATIC", L10n.t("settings.language.label"), 0, 28, 56, 300, 18)
        let combo = add("COMBOBOX", "", Self.dropList, 28, 76, 220, 300, id: Control.language.rawValue)
        let followsWindows = L10n.t("settings.language.system", ["language": manifest.entry(system)?.endonym ?? system])
        let chosen = original.general.language.flatMap(manifest.entry)?.tag
        fill(combo, [followsWindows] + manifest.locales.map(\.endonym), selected: Self.languageTags.firstIndex(of: chosen) ?? 0)
        add("STATIC", L10n.t("settings.language.hint"), 0, 260, 72, 232, 56)
    }

    /// language is the Language list's choice, nil to follow Windows.
    var language: String? {
        let tags = Self.languageTags
        let chosen = row(.language)
        return tags.indices.contains(chosen) ? tags[chosen] : original.general.language
    }
}
