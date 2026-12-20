import AgtermWinKit
import agtermCore
import WinSDK

/// StatusSoundPlayer plays a status sound once, dropping a repeat of the same name within the throttle window.
@MainActor
final class StatusSoundPlayer {
    static let shared = StatusSoundPlayer()

    private var throttle = SoundThrottle(window: .milliseconds(200))

    /// play logs and plays `name`; an unknown name, which only a server can send, plays the default beep.
    func play(_ name: String, source: String) {
        guard throttle.allow(name, at: ContinuousClock().now) else { return }
        let alias = StatusSound.alias(for: name) ?? StatusSound.defaultAlias
        log("status sound \(name) as \(alias) from \(source)")
        Self.playAlias(alias)
    }

    /// preview plays a Settings pick without throttling or a log line.
    func preview(_ name: String) {
        Self.playAlias(StatusSound.alias(for: name) ?? StatusSound.defaultAlias)
    }

    /// previewAlias plays a system sound alias once, for a Settings pick that names one itself.
    static func previewAlias(_ alias: String) { playAlias(alias) }

    private static func playAlias(_ alias: String) {
        let wide = Array(alias.utf16) + [0]
        _ = PlaySoundW(wide, nil, DWORD(SND_ALIAS | SND_ASYNC))
    }
}
