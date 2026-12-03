import ArgumentParser
import agtermCore

/// `agtermctl dialog` — how the app draws its own dialogs; fork delta, served only by agterm-win.
struct Dialog: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "App dialog style.",
        subcommands: [Style.self],
        defaultSubcommand: Style.self
    )

    /// Sets Settings ▸ Interface ▸ Dialog style; app-wide, so no `--window`. `tree` reads it back as `dialogStyle`.
    struct Style: RequestCommand {
        static let configuration = CommandConfiguration(
            commandName: "style", abstract: "Dialog style (classic|terminal|toggle).")
        @Argument(help: "Style: classic, terminal, or toggle (default).") var style: String = "toggle"
        @OptionGroup var options: BasicOptions

        func validate() throws {
            guard ControlDialogStyleMode.parse(style) != nil else {
                throw ValidationError("style must be classic, terminal, or toggle")
            }
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .dialogStyle, args: ControlArgs(mode: style))
        }
    }
}
