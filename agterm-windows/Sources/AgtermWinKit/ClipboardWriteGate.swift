import Foundation
import agtermCore

/// ClipboardWriteMode is Settings ▸ General's answer to a program setting the clipboard (OSC 52, OSC 1337 Copy,
/// OSC 5522), macOS's `clipboard-write`.
public enum ClipboardWriteMode: String, Codable, CaseIterable, Sendable {
    case allow, ask, deny
}

/// ClipboardWriteGate decides each program write under the mode and the choice remembered for this run. While a pane's
/// prompt is open its later writes replace the one waiting, so a program looping OSC 52 gets one prompt, and the answer
/// applies to its latest text.
public struct ClipboardWriteGate: Sendable {
    public enum Step: Equatable, Sendable {
        case write(String), drop, ask, queued
    }

    private var policy = ClipboardPromptPolicy()
    private var waiting: [UUID: String] = [:]

    public init() {}

    public mutating func request(_ text: String, from pane: UUID, mode: ClipboardWriteMode) -> Step {
        switch mode {
        case .allow: return .write(text)
        case .deny: return .drop
        case .ask:
            switch policy.decision(for: .write) {
            case .allow: return .write(text)
            case .deny: return .drop
            case .prompt:
                let asking = waiting[pane] != nil
                waiting[pane] = text
                return asking ? .queued : .ask
            }
        }
    }

    /// answer closes `pane`'s prompt and returns the text to write, nil when denied.
    public mutating func answer(for pane: UUID, allow: Bool, remember: Bool) -> String? {
        if remember { policy.remember(.write, allow: allow) }
        let text = waiting.removeValue(forKey: pane)
        return allow ? text : nil
    }
}
