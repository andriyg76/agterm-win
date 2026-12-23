import AgtermWinKit
import agtermCore

extension NativeShell {
    /// pickLogLevel asks for the log level, applies it until agterm restarts and says so in a HUD over the selected session.
    func pickLogLevel() {
        present(LogLevel.dialog(LogState.level)) { [weak self] answer in
            guard let level = LogLevel.picked(answer) else { return }
            LogState.level = level
            guard let self, let selected else { return }
            _ = NativeStructure(store: localStore, huds: self)
                .openHud(selected.uuidString, window: nil, spec: HudSpec(message: "Log level: \(level.rawValue), until agterm restarts", hideAfter: 4))
        }
    }
}
