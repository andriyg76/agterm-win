import ArgumentParser
import agtermCore

/// `agtermctl app` — the app's own look; fork delta, served only by agterm-win.
struct App: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "App icon, interface language and dialect.",
        subcommands: [Icon.self, Language.self, Dialect.self],
        defaultSubcommand: Icon.self
    )

    /// Sets Settings ▸ Interface ▸ App icon; app-wide, so no `--window`. `tree` reads it back as `appIcon`.
    struct Icon: RequestCommand {
        static let configuration = CommandConfiguration(
            commandName: "icon", abstract: "App icon color (indigo|emerald|blue|terracotta|red|crimson|navy|ocean|lime).")
        @Argument(help: "Color: indigo, emerald, blue, terracotta, red, crimson, navy, ocean, or lime.") var color: String
        @OptionGroup var options: BasicOptions

        func validate() throws {
            guard AppIconColor(rawValue: color) != nil else {
                throw ValidationError("color must be one of \(AppIconColor.allCases.map(\.rawValue).joined(separator: ", "))")
            }
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .appIcon, args: ControlArgs(mode: color))
        }
    }

    /// Sets Settings ▸ Language, applied at once; `tree` reads it back as `language`, `locale list` lists the tags.
    struct Language: RequestCommand {
        static let configuration = CommandConfiguration(
            commandName: "language", abstract: "Interface language (a tag from `locale list`, or system).")
        @Argument(help: "A language tag from `agtermctl locale list`, or system to follow Windows.") var tag: String
        @OptionGroup var options: BasicOptions

        func validate() throws {
            guard !tag.isEmpty, tag.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
                throw ValidationError("language must be a tag such as uk or en-GB, or system")
            }
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .appLanguage, args: ControlArgs(mode: tag))
        }
    }

    /// Sets Settings ▸ Language ▸ Dialect; `tree` reads it back as `dialect`, `locale list` marks the one shown.
    struct Dialect: RequestCommand {
        static let configuration = CommandConfiguration(
            commandName: "dialect", abstract: "Interface dialect (a dialect or fun tag from `locale list`, or none).")
        @Argument(help: "A dialect tag from `agtermctl locale list`, or none for the standard language.") var tag: String
        @OptionGroup var options: BasicOptions

        func validate() throws {
            guard !tag.isEmpty, tag.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
                throw ValidationError("dialect must be a tag such as uk-x-hutsul, or none")
            }
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .appDialect, args: ControlArgs(mode: tag))
        }
    }
}

/// `agtermctl locale` — the interface languages the app bundles; fork delta, served only by agterm-win.
struct LocaleGroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "locale",
        abstract: "Interface languages.",
        subcommands: [List.self],
        defaultSubcommand: List.self
    )

    struct List: RequestCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List the bundled interface languages.")
        @OptionGroup var options: BasicOptions

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .localeList)
        }
    }
}
