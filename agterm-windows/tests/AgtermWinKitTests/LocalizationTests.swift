import AgtermWinKit
import Foundation
import Testing

struct LocalizationTests {
    static let manifest = LocaleManifest(locales: [
        .init(tag: "en", parent: nil, endonym: "English", tier: .base, file: "en.json"),
        .init(tag: "uk", parent: nil, endonym: "Українська", tier: .core, file: "uk.json"),
        .init(tag: "uk-x-balak", parent: "uk", endonym: "По-львівськи", tier: .dialect, file: "uk-x-balak.json", overlay: true),
        .init(tag: "es", parent: nil, endonym: "Español", tier: .core, file: "es.json"),
        .init(tag: "es-MX", parent: "es", endonym: "Español (México)", tier: .regional, file: "es-MX.json", overlay: true),
        .init(tag: "en-emodeng", parent: "en", endonym: "Early Modern English", tier: .fun, file: "en-emodeng.json", overlay: true),
        .init(tag: "uk-x-hutsul", parent: "uk", endonym: "Гуцульська бесіда", tier: .dialect, file: "uk-x-hutsul.json", overlay: true),
        .init(tag: "uk-x-bukovyna", parent: "uk-x-pokuttia", endonym: "Буковинська бесіда", tier: .dialect, file: "uk-x-bukovyna.json",
              overlay: true),
        .init(tag: "uk-x-pokuttia", parent: "uk", endonym: "Покутська бесіда", tier: .dialect, file: "uk-x-pokuttia.json", overlay: true),
    ])

    static func catalog(_ json: String) throws -> LocaleCatalog { try LocaleCatalog(json: Data(json.utf8)) }

    @Test func nestedKeysFlattenToDottedOnes() throws {
        let catalog = try Self.catalog(#"{"menu": {"new": "New", "tint": {"window": "Tint Window: {{color}}"}}, "cancel": "Cancel"}"#)
        #expect(catalog.strings == ["menu.new": "New", "menu.tint.window": "Tint Window: {{color}}", "cancel": "Cancel"])
    }

    @Test func aChainWalksParentsAndEndsInTheBase() {
        #expect(Self.manifest.chain("uk-x-balak").map(\.tag) == ["uk-x-balak", "uk", "en"])
        #expect(Self.manifest.chain("ES-mx").map(\.tag) == ["es-MX", "es", "en"])
        #expect(Self.manifest.chain("en").map(\.tag) == ["en"])
        #expect(Self.manifest.chain("xx").map(\.tag) == ["en"])
    }

    @Test func aMissingKeyFallsBackThroughParentsThenToTheKeyItself() throws {
        let localizer = try Localizer(tag: "uk-x-balak", layers: [
            Self.catalog(#"{"companion": "кумпель"}"#),
            Self.catalog(#"{"companion": "супутник", "cancel": "Скасувати"}"#),
            Self.catalog(#"{"companion": "companion", "cancel": "Cancel", "save": "Save"}"#),
        ])
        #expect(localizer.string("companion") == "кумпель")
        #expect(localizer.string("cancel") == "Скасувати")
        #expect(localizer.string("save") == "Save")
        #expect(localizer.string("nowhere.at.all") == "nowhere.at.all")
    }

    @Test func placeholdersAreFilledAndAnUnknownOneStays() throws {
        let localizer = try Localizer(tag: "en", layers: [Self.catalog(#"{"rename": "Rename “{{name}}” in {{where}}"}"#)])
        #expect(localizer.string("rename", ["name": "build"]) == "Rename “build” in {{where}}")
    }

    @Test func englishReadsTheBaseLayerWhateverTheLocale() throws {
        let localizer = try Localizer(tag: "uk", layers: [Self.catalog(#"{"busy": "{{what}} ще копіюється"}"#),
                                                          Self.catalog(#"{"busy": "{{what}} is still copying"}"#)])
        #expect(localizer.string("busy", ["what": "a"]) == "a ще копіюється")
        #expect(localizer.english("busy", ["what": "a"]) == "a is still copying")
    }

    @Test func ukrainianPluralsUseOneFewMany() throws {
        let localizer = try Localizer(tag: "uk", layers: [Self.catalog(
            #"{"sessions_one": "{{count}} сесія", "sessions_few": "{{count}} сесії", "sessions_many": "{{count}} сесій", "sessions_other": "{{count}} сесії"}"#)])
        let forms = [1, 2, 4, 5, 11, 12, 14, 21, 22, 25, 101, 111].map { localizer.plural("sessions", count: $0) }
        #expect(forms == ["1 сесія", "2 сесії", "4 сесії", "5 сесій", "11 сесій", "12 сесій", "14 сесій", "21 сесія", "22 сесії", "25 сесій",
                          "101 сесія", "111 сесій"])
    }

    @Test func pluralCategoriesFollowEachLanguage() {
        #expect([0, 1, 2].map { PluralRules.category($0, language: "en") } == [.other, .one, .other])
        #expect([0, 1, 2, 1_000_000].map { PluralRules.category($0, language: "fr-CA") } == [.one, .one, .other, .many])
        #expect([1, 2, 1_000_000].map { PluralRules.category($0, language: "es") } == [.one, .other, .many])
        #expect([1, 2, 3].map { PluralRules.category($0, language: "he") } == [.one, .two, .other])
        #expect(PluralRules.categories(language: "uk") == [.one, .few, .many])
        #expect(PluralRules.categories(language: "de") == [.one, .other])
        #expect(PluralRules.categories(language: "tpi") == [.other])
    }

    @Test func aMissingPluralFormFallsBackToOtherThenTheBareKey() throws {
        let localizer = try Localizer(tag: "uk", layers: [Self.catalog(#"{"files_other": "{{count}} файлів", "pages": "сторінки"}"#)])
        #expect(localizer.plural("files", count: 1) == "1 файлів")
        #expect(localizer.plural("pages", count: 3) == "сторінки")
    }

    @Test func theCheckerFindsMissingUnknownPlaceholderAndPluralIssues() throws {
        let base = try Self.catalog(#"{"save": "Save", "rename": "Rename {{name}}", "files_one": "{{count}} file", "files_other": "{{count}} files"}"#)
        let full = try Self.catalog(#"{"rename": "Перейменувати {{title}}", "old": "Старе", "files_one": "{{count}} файл", "files_other": "{{count}} файлу"}"#)
        let issues = LocaleChecker.check(full, language: "uk", overlay: false, base: base)
        #expect(issues.contains(.missing("save")))
        #expect(issues.contains(.unknown("old")))
        #expect(issues.contains(.placeholders(key: "rename", expected: ["name"], found: ["title"])))
        #expect(issues.contains(.pluralForm(key: "files", category: .few)) && issues.contains(.pluralForm(key: "files", category: .many)))
        #expect(!issues.contains(.pluralForm(key: "files", category: .one)))
    }

    @Test func anOverlayMayLeaveKeysOutAndASingularMaySpellTheNumber() throws {
        let base = try Self.catalog(#"{"save": "Save", "files_one": "{{count}} file", "files_other": "{{count}} files"}"#)
        #expect(LocaleChecker.check(try Self.catalog(#"{"save": "Файно"}"#), language: "uk", overlay: true, base: base).isEmpty)
        let spelled = try Self.catalog(#"{"save": "Speichern", "files_one": "eine Datei", "files_other": "{{count}} Dateien"}"#)
        #expect(LocaleChecker.check(spelled, language: "de", overlay: false, base: base).isEmpty)
    }

    @Test func aChoiceTheManifestHasWinsAndAnUnknownOneFollowsWindows() {
        #expect(LanguageChoice.resolve(chosen: "en-emodeng", preferred: ["uk-UA"], homeRegion: "UA", manifest: Self.manifest) == "en-emodeng")
        #expect(LanguageChoice.resolve(chosen: "xx", preferred: ["uk-UA"], homeRegion: nil, manifest: Self.manifest) == "uk")
    }

    @Test func windowsLanguagesPickARegionalVariantThenTheLanguage() {
        let resolve = { (preferred: [String], region: String?) in
            LanguageChoice.resolve(chosen: nil, preferred: preferred, homeRegion: region, manifest: Self.manifest)
        }
        #expect(resolve(["es-MX", "en-US"], nil) == "es-MX")
        #expect(resolve(["es-ES"], "MX") == "es-MX")
        #expect(resolve(["es-ES"], "ES") == "es")
        #expect(resolve(["ru-RU", "uk-UA"], nil) == "uk")
        #expect(resolve(["de-DE"], "DE") == "en")
        #expect(resolve([], nil) == "en")
    }

    @Test func windowsNeverPicksADialectOrAFunLocale() {
        let resolve = { (preferred: [String]) in
            LanguageChoice.resolve(chosen: nil, preferred: preferred, homeRegion: nil, manifest: Self.manifest)
        }
        #expect(resolve(["uk-x-balak"]) == "uk")
        #expect(resolve(["en-emodeng"]) == "en")
    }

    @Test func aLanguageListsTheDialectsOfItsOwnLanguageWhereverTheyHang() {
        #expect(Self.manifest.languages.map(\.tag) == ["en", "uk", "es", "es-MX"])
        #expect(Self.manifest.dialects(of: "uk").map(\.tag) == ["uk-x-balak", "uk-x-hutsul", "uk-x-bukovyna", "uk-x-pokuttia"])
        #expect(Self.manifest.dialects(of: "en").map(\.tag) == ["en-emodeng"])
        #expect(Self.manifest.dialects(of: "es-MX").isEmpty)
        #expect(Self.manifest.language(of: "uk-x-bukovyna")?.tag == "uk")
    }

    @Test func aDialectShowsOnlyOverItsOwnLanguageAndOtherwiseTheLanguageShowsPlain() {
        let resolve = { (chosen: String?, dialect: String?, preferred: [String]) in
            LanguageChoice.resolve(chosen: chosen, dialect: dialect, preferred: preferred, homeRegion: nil, manifest: Self.manifest)
        }
        #expect(resolve(nil, "uk-x-hutsul", ["uk-UA"]) == "uk-x-hutsul")
        #expect(resolve("uk", "UK-X-Bukovyna", ["en-US"]) == "uk-x-bukovyna")
        #expect(resolve(nil, "uk-x-hutsul", ["en-US"]) == "en")
        #expect(resolve("es", "uk-x-hutsul", ["uk-UA"]) == "es")
        #expect(resolve(nil, "uk-x-gone", ["uk-UA"]) == "uk")
        #expect(resolve(nil, "es-MX", ["es-ES"]) == "es")
    }

    @Test func metaNamesUndescribedAndStaleKeysAndDescribesAPluralOnce() throws {
        let base = try LocaleCatalog(json: Data(#"{"a":"A","n_one":"{{count}} n","n_other":"{{count}} n","b":"B"}"#.utf8))
        let meta = try LocaleCatalog(json: Data(#"{"a":"Label","n":"Count of n","gone":"Old"}"#.utf8))
        #expect(LocaleChecker.checkMeta(base: base, meta: meta) == [.undescribed("b"), .staleDescription("gone")])
    }

    @Test func everyKeyTheSourcesNameIsInTheBaseCatalog() throws {
        let sources = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let base = try LocaleCatalog.load(sources.deletingLastPathComponent().appendingPathComponent("Resources/locales/en.json"))
        let prefixes = Set(base.strings.keys.map { $0.split(separator: ".").dropLast().joined(separator: ".") + "." })
        let call = try Regex(#"L10n\.(?:t|plural)\("([A-Za-z0-9_.]+)(\\\()?"#)
        var named = 0
        for case let file as URL in FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) ?? .init()
        where file.pathExtension == "swift" {
            for match in try String(contentsOf: file, encoding: .utf8).matches(of: call) {
                let key = String(match.output[1].substring ?? "")
                named += 1
                if match.output[2].substring != nil {
                    #expect(prefixes.contains(key), "\(file.lastPathComponent): no en.json keys start with \(key)")
                } else {
                    #expect(base.strings[key] != nil || base.strings["\(key)_other"] != nil, "\(file.lastPathComponent): \(key) is not in en.json")
                }
            }
        }
        #expect(named > 0)
    }

    @Test func everyKeyTheShimNamesIsInTheBaseCatalogUnderShim() throws {
        let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let base = try LocaleCatalog.load(root.appendingPathComponent("Resources/locales/en.json"))
        let call = try Regex(#"nt::text\("([A-Za-z0-9_.]+)""#)
        var named = 0
        for case let file as URL in FileManager.default.enumerator(at: root.appendingPathComponent("Sources/NativeShim"), includingPropertiesForKeys: nil) ?? .init()
        where file.pathExtension == "cpp" {
            for match in try String(contentsOf: file, encoding: .utf8).matches(of: call) {
                let key = String(match.output[1].substring ?? "")
                named += 1
                #expect(key.hasPrefix("shim.") && base.strings[key] != nil, "\(file.lastPathComponent): \(key) is not a shim. key in en.json")
            }
        }
        #expect(named > 0)
    }

    @Test func noBaseStringIsLeftoverSwiftSource() throws {
        let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let base = try LocaleCatalog.load(root.appendingPathComponent("Resources/locales/en.json"))
        let source = try Regex(#"^\.\w+, ""#)
        for (key, text) in base.strings { #expect(text.firstMatch(of: source) == nil, "\(key): \(text)") }
    }

    @Test func everyMenuCommandHasAnEnglishTitle() {
        for command in NativeMenu.Command.allCases { #expect(command.title != "menu.command.\(command)", "\(command) has no title") }
        #expect(NativeMenu.Command.copy.title == "Copy")
    }

    @Test func everyBundledCatalogPassesTheChecker() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/locales")
        let manifest = try LocaleManifest.load(directory.appendingPathComponent("manifest.json"))
        let base = try LocaleCatalog.load(directory.appendingPathComponent("en.json"))
        let meta = try LocaleCatalog.load(directory.appendingPathComponent("en.meta.json"))
        #expect(LocaleChecker.checkMeta(base: base, meta: meta).isEmpty, "\(LocaleChecker.checkMeta(base: base, meta: meta))")
        #expect(manifest.entry(LocaleManifest.base)?.tier == .base)
        #expect(manifest.locales.allSatisfy { !$0.tag.lowercased().hasPrefix("ru") })
        for entry in manifest.locales {
            let catalog = try LocaleCatalog.load(directory.appendingPathComponent(entry.file))
            let issues = LocaleChecker.check(catalog, language: entry.tag, overlay: entry.isOverlay, base: base)
            #expect(issues.isEmpty, "\(entry.file): \(issues)")
            if let parent = entry.parent { #expect(manifest.entry(parent) != nil, "\(entry.tag): parent \(parent) is not in the manifest") }
        }
    }
}
