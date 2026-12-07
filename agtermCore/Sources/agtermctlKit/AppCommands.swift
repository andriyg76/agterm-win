import ArgumentParser
import agtermCore

/// `agtermctl app` — the app's own look; fork delta, served only by agterm-win.
struct App: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "App icon.",
        subcommands: [Icon.self],
        defaultSubcommand: Icon.self
    )

    /// Sets Settings ▸ Interface ▸ App icon; app-wide, so no `--window`. `tree` reads it back as `appIcon`.
    struct Icon: RequestCommand {
        static let configuration = CommandConfiguration(
            commandName: "icon", abstract: "App icon color (indigo|emerald|blue).")
        @Argument(help: "Color: indigo, emerald, or blue.") var color: String
        @OptionGroup var options: BasicOptions

        func validate() throws {
            guard AppIconColor(rawValue: color) != nil else {
                throw ValidationError("color must be indigo, emerald, or blue")
            }
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .appIcon, args: ControlArgs(mode: color))
        }
    }
}
