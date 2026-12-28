import AgtermWinKit
import Foundation
import Testing
import agtermCore

/// A held key on Windows (upstream e5e4db065's rule from agtermCore's `Action.isRepeatable`): only a primary shortcut of a
/// step repeats; any other binding, a custom command, a leader and a sequence's tail run once per press.
struct WindowsKeymapRepeatTests {
    private func chord(_ key: String, _ mods: Modifier = []) -> Chord { Chord(mods: mods, key: key) }

    @Test func aHeldNewSessionRunsOncePerPress() {
        var keymap = WindowsKeymap(text: "map ctrl+shift+t new_session")
        let held = chord("t", [.control, .shift])
        #expect(keymap.press(held) == .command(.newSession))
        #expect(keymap.press(held, repeating: true) == .consumed)
        #expect(keymap.press(held, repeating: true) == .consumed)
        #expect(keymap.press(held) == .command(.newSession))
    }

    @Test func aHeldStepRepeatsAFunctionKeyStepToo() {
        var keymap = WindowsKeymap(text: "map ctrl+alt+right next_session\nmap ctrl+shift+= increase_font_size\nmap f6 previous_session\nmap ctrl+0 reset_font_size")
        for (held, command) in [(chord("right", [.control, .option]), NativeMenu.Command.nextSession), (chord("=", [.control, .shift]), .fontBigger)] {
            #expect(keymap.press(held) == .command(command))
            #expect(keymap.press(held, repeating: true) == .command(command))
        }
        #expect(keymap.press(chord("f6")) == .command(.previousSession))
        #expect(keymap.press(chord("f6"), repeating: true) == .command(.previousSession))
        #expect(keymap.press(chord("0", [.control])) == .command(.fontReset))
        #expect(keymap.press(chord("0", [.control]), repeating: true) == .consumed)
    }

    @Test func aHeldCustomCommandRunsOnce() {
        var keymap = WindowsKeymap(text: "command \"git\" ctrl+alt+g lazygit")
        let held = chord("g", [.control, .option])
        guard case .custom(let command) = keymap.press(held) else { Issue.record("no custom command"); return }
        #expect(command.command == "lazygit")
        #expect(keymap.press(held, repeating: true) == .consumed)
    }

    @Test func aHeldLeaderDoesNotArmAgainAndItsTailRunsOncePerPress() {
        var keymap = WindowsKeymap(text: "map ctrl+a>n --repeat next_session")
        let leader = chord("a", [.control]), tail = chord("n")
        #expect(keymap.press(leader) == .consumed)
        #expect(keymap.press(leader, repeating: true) == .consumed)
        #expect(keymap.press(tail) == .command(.nextSession))
        #expect(keymap.press(tail, repeating: true) == .consumed)
        // a fresh press of a --repeat tail still steps, as the matcher keeps the sequence live
        #expect(keymap.press(tail) == .command(.nextSession))
    }

    @Test func typingRepeatsAndAnUnseenBoundRepeatIsConsumed() {
        var keymap = WindowsKeymap(text: "map ctrl+shift+t new_session")
        #expect(keymap.press(chord("x")) == .pass)
        #expect(keymap.press(chord("x"), repeating: true) == .pass)
        // its press went elsewhere, such as to a page, so its repeats must not run it
        #expect(keymap.press(chord("t", [.control, .shift]), repeating: true) == .consumed)
    }

    @Test func undoCloseIsPrimaryOnlyForItsOwnChord() {
        let keymap = WindowsKeymap(text: "map ctrl+shift+z undo_close")
        #expect(keymap.isPrimary(chord("z", [.control, .shift]), for: .undoClose))
        #expect(!keymap.isPrimary(chord("z", [.control]), for: .undoClose))
        #expect(!keymap.isPrimary(chord("z", [.control, .shift]), for: .newSession))
    }

    @Test func pasteRepeatsAsNativeEditingAndQuitDoesNot() {
        #expect(WindowsKeymap.fixedCommandRepeats(.paste) && WindowsKeymap.fixedCommandRepeats(.copy))
        #expect(!WindowsKeymap.fixedCommandRepeats(.quit) && !WindowsKeymap.fixedCommandRepeats(.settings))
    }

    @Test func aPageChordMessageReadsAsTheKeymapsChord() {
        let json = #"{"agtermPageChord":{"key":90,"ctrl":true,"alt":false,"shift":true}}"#
        #expect(PageShortcutKeys.chord(fromMessage: json) == chord("z", [.control, .shift]))
        #expect(PageShortcutKeys.chord(fromMessage: #"{"agtermPageEscape":true}"#) == nil)
        #expect(PageShortcutKeys.chord(fromMessage: #"{"agtermPageChord":{"key":17,"ctrl":true,"alt":false,"shift":false}}"#) == nil)
        #expect(PageShortcutKeys.script.contains("e.repeat") && PageShortcutKeys.script.contains("defaultPrevented"))
    }

    @Test func aPressTheHostPassedOnRepeatsToTheProgram() {
        var keymap = WindowsKeymap(text: "map f5 reload_page")
        #expect(keymap.press(chord("f5", [])) == .command(.reloadPage))
        keymap.passedOn(chord("f5", []))
        #expect(keymap.press(chord("f5", []), repeating: true) == .pass)
    }

    @Test func aPageChordMessageNamesTheKeyAndModifiersTheHostChecks() {
        let press = PageShortcutKeys.press(fromMessage: #"{"agtermPageChord":{"key":90,"ctrl":true,"alt":false,"shift":true}}"#)
        #expect(press?.key == 90 && press?.mods == 5 && press?.chord == chord("z", [.control, .shift]))
        #expect(PageShortcutKeys.press(fromMessage: #"{"agtermPageChord":{"key":75,"ctrl":false,"alt":true,"shift":false}}"#)?.mods == 2)
    }
}
