import Foundation
import Testing
@testable import agtermCore

struct ForkActionTests {
    @Test func everyRawNameRoundTrips() {
        for action in Action.bindable {
            #expect(Action(rawValue: action.rawValue) == action)
        }
    }

    @Test func rawNamesAreTheKittyStyleNames() {
        #expect(Action.newWindow.rawValue == "new_window")
        #expect(Action.toggleSplit.rawValue == "toggle_split")
        #expect(Action.toggleHorizontalSplit.rawValue == "toggle_horizontal_split")
        #expect(Action.toggleTerminalZoom.rawValue == "toggle_terminal_zoom")
        #expect(Action.toggleOverlay.rawValue == "toggle_overlay")
        #expect(Action.toggleSearch.rawValue == "toggle_search")
        #expect(Action.commandPalette.rawValue == "command_palette")
        #expect(Action.customCommandPalette.rawValue == "custom_command_palette")
        #expect(Action.nextAttentionSession.rawValue == "next_attention_session")
        #expect(Action.toggleSidebar.rawValue == "toggle_sidebar")
        #expect(Action.selectTheme.rawValue == "select_theme")
        #expect(Action.toggleFlaggedView.rawValue == "toggle_flagged_view")
        #expect(Action.toggleWorkspaceFilter.rawValue == "toggle_workspace_filter")
        #expect(Action.toggleFlag.rawValue == "toggle_flag")
        #expect(Action.focusWorkspace.rawValue == "focus_workspace")
        #expect(Action.showAttention.rawValue == "show_attention")
        #expect(Action.reopenRecent.rawValue == "reopen_recent")
        #expect(Action.undoClose.rawValue == "undo_close")
        #expect(Action.toggleFullscreen.rawValue == "toggle_fullscreen")
        #expect(Action.dashboard.rawValue == "dashboard")
        #expect(Action.duplicateSession.rawValue == "duplicate_session")
        #expect(Action.newCompanion.rawValue == "new_companion")
        #expect(Action.newCompanion.macDefaultChord == nil)
        #expect(Action.duplicateCompanion.rawValue == "duplicate_companion")
        #expect(Action.convertCompanion.rawValue == "convert_companion")
        #expect(Action.convertCompanion.macDefaultChord == nil)
        #expect(Action.previousWorkspace.rawValue == "previous_workspace")
        #expect(Action.nextWorkspace.rawValue == "next_workspace")
        #expect(Action.toggleWorkspaceCollapse.rawValue == "toggle_workspace_collapse")
        #expect(Action.previousWindow.rawValue == "previous_window")
        #expect(Action.nextWindow.rawValue == "next_window")
        #expect(Action.attachRemote.rawValue == "attach_remote")
        #expect(Action.newRemoteSession.rawValue == "new_remote_session")
        #expect(Action.attachRemoteAttention.rawValue == "attach_remote_attention")
        #expect(Action.editFlaggedSessions.rawValue == "edit_flagged_sessions")
        #expect(Action.editFocusedWorkspaces.rawValue == "edit_focused_workspaces")
        #expect(Action.newRootSession.rawValue == "new_root_session")
        #expect(Action.sessionBack.rawValue == "session_back")
        #expect(Action.sessionForward.rawValue == "session_forward")
        #expect(Action.snooze1h.rawValue == "snooze_1h")
        #expect(Action.goToSnoozed.rawValue == "go_to_snoozed")
        #expect(Action.exposeWindow.rawValue == "expose_window")
        #expect(Action.reloadPage.rawValue == "reload_page")
        #expect(Action.bindable.count == 74)
    }

    @Test func rejectsUnknownName() {
        #expect(Action(rawValue: "not_an_action") == nil)
        #expect(Action(rawValue: "") == nil)
        #expect(Action(rawValue: "New_Window") == nil)
    }

    @Test func arrowBoundActionsShipRealDefaultsThatRoundTrip() {
        // the six arrow-bound actions are ordinary defaultChord-driven actions: the menu holds no
        // hardcoded fallback, so their shipped chords must be spellable in keymap.conf.
        let expected: [Action: (syntax: String, glyph: String)] = [
            .focusLeftPane: ("cmd+opt+left", "⌥⌘←"), .focusRightPane: ("cmd+opt+right", "⌥⌘→"),
            .previousSession: ("cmd+opt+up", "⌥⌘↑"), .nextSession: ("cmd+opt+down", "⌥⌘↓"),
            .previousAttentionSession: ("ctrl+opt+up", "⌃⌥↑"), .nextAttentionSession: ("ctrl+opt+down", "⌃⌥↓"),
        ]
        for (action, want) in expected {
            let chord = action.macDefaultChord
            #expect(chord?.displayString == want.syntax, "default chord mismatch for \(action.rawValue)")
            #expect(chord.map { parseKeybind(want.syntax) == [$0] } == true)
            #expect(chord?.glyphString == want.glyph)
        }
    }

    @Test func everyShippedDefaultRoundTripsExceptTheDocumentedPlusKey() {
        // a default that can't round-trip renders as "(not expressible)" in the starter file. ⌘+ is the
        // ONE documented exception (`+` is the chord joiner); anything else here is a bug in that default.
        let notExpressible = Action.bindable.filter { action in
            guard let chord = action.defaultChord else { return false }
            return parseKeybind(chord.displayString) != [chord]
        }
        // agterm-win's font-size default is ctrl+shift+=, which round-trips
        #if os(Windows)
        #expect(notExpressible.isEmpty)
        #else
        #expect(notExpressible == [.increaseFontSize])
        #endif
    }

    @Test func shippedDefaultsAreAllDistinct() {
        // resolveBuiltinOverrides' termination argument depends on this: every collision must involve at
        // least one user override, so no two shipped defaults may claim the same chord.
        let defaults = Action.bindable.compactMap(\.defaultChord)
        #expect(Set(defaults).count == defaults.count)
    }

    @Test func defaultChordMatchesShippedTable() {
        let expected: [Action: Chord?] = [
            .newWindow: Chord(mods: [.command, .option], key: "n"),
            .renameWindow: nil,
            .deleteWindow: nil,
            .newWorkspace: Chord(mods: [.command, .shift], key: "n"),
            .renameWorkspace: nil,
            .deleteWorkspace: nil,
            .newSession: Chord(mods: [.command], key: "n"),
            .openDirectory: Chord(mods: [.command], key: "o"),
            .renameSession: nil,
            .duplicateSession: nil,
            .newCompanion: nil,
            .duplicateCompanion: nil,
            .convertCompanion: nil,
            .closeSession: Chord(mods: [.command], key: "w"),
            .reopenRecent: Chord(mods: [.command, .shift], key: "t"),
            .undoClose: Chord(mods: [.command], key: "z"),
            .clearStatus: nil,
            .increaseFontSize: Chord(mods: [.command], key: "+"),
            .decreaseFontSize: Chord(mods: [.command], key: "-"),
            .resetFontSize: Chord(mods: [.command], key: "0"),
            .toggleSplit: Chord(mods: [.command], key: "d"),
            .toggleHorizontalSplit: Chord(mods: [.command, .shift], key: "d"),
            .toggleScratch: Chord(mods: [.command], key: "j"),
            .toggleOverlay: Chord(mods: [.command, .shift], key: "j"),
            .toggleTerminalZoom: Chord(mods: [.command, .shift], key: "return"),
            .toggleSearch: Chord(mods: [.command], key: "f"),
            .toggleSidebar: Chord(mods: [.command, .control], key: "s"),
            .toggleFullscreen: Chord(mods: [.command, .control], key: "f"),
            .selectTheme: nil,
            .toggleFlaggedView: nil,
            .toggleWorkspaceFilter: nil,
            .toggleFlag: Chord(mods: [.command, .shift], key: "f"),
            .focusWorkspace: nil,
            .previousWorkspace: nil,
            .nextWorkspace: nil,
            .toggleWorkspaceCollapse: nil,
            .previousWindow: nil,
            .nextWindow: nil,
            .focusLeftPane: Chord(mods: [.command, .option], key: "left"),
            .focusRightPane: Chord(mods: [.command, .option], key: "right"),
            .previousSession: Chord(mods: [.command, .option], key: "up"),
            .nextSession: Chord(mods: [.command, .option], key: "down"),
            .previousAttentionSession: Chord(mods: [.control, .option], key: "up"),
            .nextAttentionSession: Chord(mods: [.control, .option], key: "down"),
            .firstSession: nil,
            .lastSession: nil,
            .sessionBack: Chord(mods: [.command], key: "["),
            .reloadPage: Chord(mods: [.command], key: "r"),
            .sessionForward: Chord(mods: [.command], key: "]"),
            .quickTerminal: Chord(mods: [.control], key: "`"),
            .sessionPalette: Chord(mods: [.control], key: "p"),
            .commandPalette: Chord(mods: [.control, .shift], key: "p"),
            .customCommandPalette: Chord(mods: [.control, .shift], key: "o"),
            .showAttention: Chord(mods: [.control, .shift], key: "i"),
            .dashboard: Chord(mods: [.command, .shift], key: "g"),
            .attachRemote: Chord(mods: [.command, .shift], key: "r"),
            .attachRemoteAttention: Chord(mods: [.command, .option, .shift], key: "r"),
            .openRemoteWindow: nil,
            .detachedSessions: nil,
            .newRemoteSession: nil,
            .newRootSession: nil,
            .pairPhone: nil,
            .snooze1h: nil, .snooze4h: nil, .snooze8h: nil, .snooze1d: nil, .snooze2d: nil, .snooze1w: nil, .goToSnoozed: nil,
            .editFlaggedSessions: nil,
            .editFocusedWorkspaces: nil,
            .exposeWindow: nil,
            .previousVisibleSession: nil, .nextVisibleSession: nil,
        ]
        #expect(expected.count == Action.bindable.count)
        for action in Action.bindable {
            #expect(expected[action] == action.macDefaultChord, "default chord mismatch for \(action.rawValue)")
        }
    }

    @Test func toggleSearchDefaultIsCmdFAndRoundTrips() {
        let chord = Chord(mods: [.command], key: "f")
        #expect(Action.toggleSearch.macDefaultChord == chord)
        #expect(chord.displayString == "cmd+f")
        #expect(parseKeybind(chord.displayString) == [chord])
    }

    @Test func toggleSidebarDefaultIsCmdCtrlSAndRoundTrips() {
        let chord = Chord(mods: [.command, .control], key: "s")
        #expect(Action.toggleSidebar.macDefaultChord == chord)
        #expect(parseKeybind(chord.displayString) == [chord])
    }

    @Test func toggleFullscreenDefaultIsCmdCtrlFAndRoundTrips() {
        let chord = Chord(mods: [.command, .control], key: "f")
        #expect(Action.toggleFullscreen.macDefaultChord == chord)
        #expect(parseKeybind(chord.displayString) == [chord])
    }

    @Test func customCommandPaletteDefaultIsCtrlShiftOAndRoundTrips() {
        let chord = Chord(mods: [.control, .shift], key: "o")
        #expect(Action.customCommandPalette.macDefaultChord == chord)
        #expect(chord.displayString == "ctrl+shift+o")
        #expect(parseKeybind(chord.displayString) == [chord])
    }

    @Test func toggleFlagDefaultIsCmdShiftFAndRoundTrips() {
        let chord = Chord(mods: [.command, .shift], key: "f")
        #expect(Action.toggleFlag.macDefaultChord == chord)
        #expect(chord.displayString == "cmd+shift+f")
        #expect(parseKeybind(chord.displayString) == [chord])
    }

    @Test func toggleWorkspaceFilterIsKeylessAndMappable() {
        // keyless like toggle_flagged_view, but its raw name must still be spellable in keymap.conf —
        // a keyless action the grammar can't name would be unreachable from the keyboard forever.
        #expect(Action.toggleWorkspaceFilter.macDefaultChord == nil)
        let (keymap, diagnostics) = parseKeymap("map cmd+shift+g toggle_workspace_filter")
        #expect(diagnostics.isEmpty)
        let override = Chord(mods: [.command, .shift], key: "g")
        #expect(keymap.builtinOverrides == [.toggleWorkspaceFilter: override])
        #expect(keymap.equivalent(for: .toggleWorkspaceFilter) == override)
        #expect(Keymap(builtinOverrides: [:], commands: []).glyphHint(for: .toggleWorkspaceFilter) == nil)
    }

    @Test func keylessActionsHaveNilDefault() {
        let keyless: Set<Action> = [
            .renameWindow, .deleteWindow, .renameWorkspace, .deleteWorkspace, .renameSession, .duplicateSession, .newCompanion,
            .duplicateCompanion,
            .convertCompanion,
            .clearStatus, .previousVisibleSession, .nextVisibleSession, .firstSession, .lastSession, .selectTheme, .toggleFlaggedView, .focusWorkspace,
            .toggleWorkspaceFilter, .previousWorkspace, .nextWorkspace, .toggleWorkspaceCollapse,
            .previousWindow, .nextWindow, .exposeWindow, .editFlaggedSessions, .editFocusedWorkspaces, .openRemoteWindow, .detachedSessions,
            .newRemoteSession, .newRootSession, .pairPhone,
            .snooze1h, .snooze4h, .snooze8h, .snooze1d, .snooze2d, .snooze1w, .goToSnoozed,
        ]
        for action in keyless {
            #expect(action.macDefaultChord == nil, "expected nil default for \(action.rawValue)")
        }
        #expect(Action.bindable.filter { $0.macDefaultChord == nil } == Action.bindable.filter { keyless.contains($0) })
    }
}
