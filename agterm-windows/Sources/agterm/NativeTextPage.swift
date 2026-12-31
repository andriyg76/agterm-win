import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// NativePageDriver drives a native page: `NativeTextController` for a text or log page, `NativeMarkdownController` for
/// a markdown one.
@MainActor
protocol NativePageDriver: TextPageDriver {
    /// clearSearch empties an open search for Esc, false when none is open.
    func clearSearch() -> Bool
}

/// NativeTextPage is the `OverlayPage` that draws a text or log page without a browser (#862): windowless RichEdit in
/// `NativeText.cpp`, beside the WebView2 page it replaces for those files.
@MainActor
final class NativeTextPage: OverlayPage {
    /// Events carries the C callback's context: the page, held weakly, since the window may outlive a close by a message.
    private final class Events {
        weak var page: NativeTextPage?
    }

    private var handle: UnsafeMutableRawPointer?
    /// card is the failure card's window, made the first time the page fails (`fail`)
    private var card: UnsafeMutableRawPointer?
    private var placed: (x: Int32, y: Int32, width: Int32, height: Int32) = (0, 0, 1, 1)
    /// failure is why the controller could not show the page's file, nil while it shows one; the page reads failed and
    /// shows the failure card meanwhile, and a Reload that reads the file takes both away
    private(set) var failure: String?
    /// onFailureReload runs the card's Reload
    var onFailureReload: (() -> Void)?
    private let events = Events()
    let usesSavedStore = false
    /// controller reads the page's file and drives it.
    weak var controller: (any NativePageDriver)?
    var textSteps: (any TextPageSteps)? { controller }
    var history: (back: Bool, forward: Bool) { (false, false) }
    var onEscape: (() -> Void)?
    var onReload: (() -> Void)?
    var onFind: (() -> Void)?
    var onChord: ((Chord) -> Void)?
    var onZoom: ((Double) -> Void)?
    /// the bar's search and Wrap, which the controller answers from the model
    var onQuery: ((String) -> Void)?
    var onStep: ((Bool) -> Void)?
    var onClear: (() -> Void)?
    var onWrap: (() -> Void)?
    var onExpand: (() -> Void)?
    /// a markdown page's Headings button, and its view's first character after a scroll
    var onHeadings: (() -> Void)?
    var onMoved: ((Int) -> Void)?
    var onColumn: (() -> Void)?
    /// onPainted and onLoaded say the first screen of the shown text is drawn, and its whole text is in.
    var onPainted: (() -> Void)?
    var onLoaded: (() -> Void)?
    var onCharacter: ((Character) -> Void)?
    /// a log's Follow button, and a user scroll that left its end (false) or came back to it (true)
    var onFollow: (() -> Void)?
    var onScrolled: ((Bool) -> Void)?
    /// a markdown page lays its document out again in a new theme's colors
    var onTheme: (() -> Void)?
    /// a markdown page's clicked link, by its place among the document's links
    var onLink: ((Int) -> Void)?
    /// owner is the window a page's question belongs to
    private(set) var owner: HWND?
    private var markdown = false
    /// currentTheme is the theme the page shows, or agterm's default dark one before it has one.
    var currentTheme: HtmlOverlayTheme { theme ?? HtmlOverlayTheme(background: "#1e1e1e", foreground: "#d4d4d4", dark: true) }
    /// mono is the code face text.css's `--mono` resolves to on this PC, the one the page draws a text page in.
    var mono: String {
        guard let handle else { return "Consolas" }
        var buffer = [UInt16](repeating: 0, count: 64)
        nt_text_face(handle, &buffer, Int32(buffer.count))
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF16.self)
    }
    private var zoom = 1.0
    private var theme: HtmlOverlayTheme?
    private var keysOff = false
    private var shown = false
    private var generation: Int32 = 0
    /// the shown text's SGR styles, or its code and language, kept to color them again when the theme changes
    private var runs: [TextStyleRun] = []
    private var code: (text: String, language: String)?
    /// highlighted is `code` colored for the theme it was colored for, `highlightingFor` the theme of a pass in flight; highlighting runs off the main thread, as a
    /// whole-file pass takes a second on a long source and the first screen must not wait for it (#862)
    private var highlighted: (theme: HtmlOverlayTheme, runs: [TextHighlight.Run])?
    private var highlighting: Task<Void, Never>?
    private var highlightingFor: HtmlOverlayTheme?
    private var codeStamp = 0
    /// steps is WebView2's zoom ladder within the frame's bounds, which Ctrl+plus, Ctrl+minus and Ctrl+wheel walk on the
    /// WebView2 page, so both renderers zoom alike.
    private static let steps: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    /// faces is text.css's `--mono` as WebView2 resolves it on Windows: its own faces, then Consolas for `ui-monospace`.
    private static let faces = "JetBrainsMono Nerd Font Mono;JetBrains Mono;Consolas"

    /// available is false when this Windows cannot give the page windowless RichEdit, which then opens in WebView2.
    static var available: Bool { nt_text_available() != 0 }

    /// renders is true for a page this renderer draws, as `AGTERM_TEXT_RENDERER` and this Windows allow.
    static func renders(_ overlay: HtmlOverlay) -> Bool {
        let file: String? = switch overlay.source {
        case .text(let path, _), .replica(let path, _): path
        default: nil
        }
        let environment = ProcessInfo.processInfo.environment
        if overlay.source.kind == .markdown {
            let reader = screenReader
            let renderer = TextRenderer.markdown(environment, screenReader: reader)
            log(.debug, "native text page: markdown renderer \(renderer.rawValue)\(reader ? " (a screen reader runs)" : "")")
            return renderer == .native && available
        }
        return TextRenderer.chosen(environment).draws(overlay.source.kind, file: file) && available
    }

    /// screenReader is true while a screen reader runs, by the flag NVDA, JAWS and Narrator raise (SPI_GETSCREENREADER).
    /// Narrator's registry RunningState adds nothing and outlives a Narrator that crashed, even across a sign-in;
    /// UiaClientsAreListening is no sign at all, as any UI Automation client sets it.
    static var screenReader: Bool {
        var flag: WindowsBool = false
        return SystemParametersInfoW(UINT(SPI_GETSCREENREADER), 0, &flag, 0) && flag.boolValue
    }

    /// init answers nil when RichEdit could not start in `host`, for the frame to open the page in WebView2 instead.
    init?(host: HWND?) {
        guard let host else { return nil }
        owner = host
        events.page = self
        let context = Unmanaged.passUnretained(events).toOpaque()
        handle = nt_text_create(UnsafeMutableRawPointer(host), { context, event, a, b in
            guard let context else { return }
            let events = Unmanaged<Events>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { events.page?.event(event, a, b) }
        }, context)
        guard handle != nil else { return nil }
    }

    private func event(_ event: Int32, _ a: Int32, _ b: Int32) {
        switch event {
        // Esc empties a search first, as text.js does, and closes the page only when none is open
        case NT_TEXT_ESCAPE: if controller?.clearSearch() != true { onEscape?() }
        case NT_TEXT_QUERY: onQuery?(query)
        case NT_TEXT_STEP: onStep?(a > 0)
        case NT_TEXT_CLEAR: onClear?()
        case NT_TEXT_WRAP: onWrap?()
        case NT_TEXT_EXPAND: onExpand?()
        case NT_TEXT_HEADINGS: onHeadings?()
        case NT_TEXT_MOVED: onMoved?(Int(a))
        case NT_TEXT_COLUMN: onColumn?()
        case NT_TEXT_PAINTED: if a == generation { onPainted?() }
        case NT_TEXT_STYLED: log(.debug, "native text page colors: all in after \(a) ms")
        case NT_TEXT_LOADED: if a == generation { onLoaded?() }
        case NT_TEXT_FOLLOW: onFollow?()
        case NT_TEXT_LINK:
            // the click is still inside the page's mouse message: what it opens comes after
            let link = Int(a)
            Task { @MainActor [weak self] in self?.onLink?(link) }
        case NT_TEXT_SCROLLED: onScrolled?(a != 0)
        case NT_TEXT_CHAR:
            if !keysOff, let scalar = Unicode.Scalar(UInt32(bitPattern: a)) { onCharacter?(Character(scalar)) }
        case NT_TEXT_FIND: onFind?()
        case NT_TEXT_RELOAD: onReload?()
        case NT_TEXT_ZOOM:
            if b >= 0 { log(.debug, "native text page: zoom key waited \(b) ms") }
            onZoom?(a == 0 ? 1 : a > 0 ? Self.steps.first { $0 > zoom + 0.001 } ?? 3 : Self.steps.last { $0 < zoom - 0.001 } ?? 0.5)
        case NT_TEXT_KEY:
            // read while the key's message is handled, so the modifiers are still the held ones
            if !keysOff, let chord = Keys.chord(virtualKey: a) { onChord?(chord) }
        default: break
        }
    }

    @discardableResult
    func applyTheme(_ theme: HtmlOverlayTheme) -> Bool {
        guard theme != self.theme else { return false }
        self.theme = theme
        showCard()
        restyle()
        if markdown {
            onTheme?()
            return false
        }
        if !runs.isEmpty || code != nil { pushRuns(again: true) }
        return false
    }

    private func restyle() {
        guard let handle else { return }
        let theme = theme ?? HtmlOverlayTheme(background: "#1e1e1e", foreground: "#d4d4d4", dark: true)
        let background = UInt32(theme.background.dropFirst(), radix: 16) ?? 0x1E1E1E
        let foreground = UInt32(theme.foreground.dropFirst(), radix: 16) ?? 0xD4D4D4
        let face = Array(Self.faces.utf16) + [0]
        // text.css's 13px text, `--muted` numbers, `--rule` and its band: the theme's color 11 at 22%
        let amber = theme.palette.count == 16 ? UInt32(theme.palette[11].dropFirst(), radix: 16) : nil
        face.withUnsafeBufferPointer {
            nt_text_style(handle, $0.baseAddress, 9.75 * zoom, background, foreground, Self.mix(foreground, background, 0.55),
                          Self.mix(foreground, background, 0.13), Self.mix(amber ?? 0xD9B45A, background, 0.22), theme.dark ? 1 : 0)
        }
    }

    /// mix is `share` of `foreground` over `background`, as text.css's `--muted` and target band are.
    private static func mix(_ foreground: UInt32, _ background: UInt32, _ share: Double) -> UInt32 {
        var mixed: UInt32 = 0
        for shift in [16, 8, 0] as [UInt32] {
            let front = Double((foreground >> shift) & 0xFF), back = Double((background >> shift) & 0xFF)
            mixed |= UInt32((front * share + back * (1 - share)).rounded()) << shift
        }
        return mixed
    }

    /// show puts `text` (LF between lines) in the page, numbered when `gutter`, with `line` marked and in view.
    func show(_ text: String, gutter: Bool, line: Int?) {
        guard let handle else { return }
        generation &+= 1
        let units = Array(text.utf16)
        units.withUnsafeBufferPointer {
            nt_text_set(handle, $0.baseAddress, Int32($0.count), gutter ? 1 : 0, Int32(clamping: line ?? 0), generation)
        }
        shown = true
    }

    /// showMarkdown shows a markdown page's RTF; the pictures follow in `picture`.
    func showMarkdown(_ rtf: String, decor: [UInt32]) {
        guard let handle else { return }
        markdown = true
        generation &+= 1
        let units = Array(rtf.utf16)
        units.withUnsafeBufferPointer { text in
            decor.withUnsafeBufferPointer { nt_text_markdown(handle, text.baseAddress, Int32(text.count), generation, $0.baseAddress) }
        }
        shown = true
    }

    /// headingStarts is where each heading paragraph starts, as the page found them by MarkdownRTF's marks.
    var headingStarts: [Int] {
        guard let handle else { return [] }
        let count = Int(nt_text_headings(handle, nil, 0))
        var starts = [Int32](repeating: 0, count: count)
        _ = nt_text_headings(handle, &starts, Int32(count))
        return starts.map(Int.init)
    }

    /// firstInView is the offset of the view's first character, as NT_TEXT_MOVED reports it.
    var firstInView: Int { handle.map { Int(nt_text_first_in_view($0)) } ?? 0 }

    /// headingsBar shows the Headings button with `name` and `place`, or none when `name` is empty.
    func headingsBar(name: String, place: String) {
        guard let handle else { return }
        let name = Array(name.utf16) + [0], place = Array(place.utf16) + [0]
        name.withUnsafeBufferPointer { name in place.withUnsafeBufferPointer { nt_text_headings_bar(handle, name.baseAddress, $0.baseAddress) } }
    }

    /// scroll puts the line holding UTF-16 `offset` at the top of the view, as a fragment link does.
    func scroll(to offset: Int) {
        if let handle { nt_text_scroll_to(handle, Int32(clamping: offset)) }
    }

    /// column is the markdown page's text column in CSS pixels at its zoom.
    var column: Double { handle.map { nt_text_column($0) } ?? 0 }

    /// documentText is the shown document as RichEdit holds it, which a markdown page's Find searches.
    var documentText: String {
        guard let handle else { return "" }
        let length = Int(nt_text_document(handle, nil, 0))
        guard length > 0 else { return "" }
        var buffer = [UInt16](repeating: 0, count: length)
        _ = nt_text_document(handle, &buffer, Int32(length))
        return String(decoding: buffer, as: UTF16.self)
    }

    /// picture puts the `ordinal`th picture in, at most `widest` CSS pixels wide; false when it could not be shown.
    @discardableResult
    func picture(_ ordinal: Int, data: Data, widest: Double, alt: String) -> Bool {
        guard let handle else { return false }
        let name = Array(alt.utf16) + [0]
        return data.withUnsafeBytes { bytes in
            name.withUnsafeBufferPointer {
                nt_text_image(handle, Int32(ordinal), bytes.bindMemory(to: UInt8.self).baseAddress, Int32(bytes.count), widest, $0.baseAddress) != 0
            }
        }
    }

    func move(x: Int32, y: Int32, width: Int32, height: Int32) {
        placed = (x, y, width, height)
        if let handle { nt_text_move(handle, x, y, width, height) }
        if let card { nt_page_card_move(card, x, y, width, height) }
    }

    func focus() {
        if let card, nt_page_card_shown(card) != 0 { return nt_page_card_focus(card) }
        if let handle { nt_text_focus(handle) }
    }

    var holdsFocus: Bool {
        if let card, nt_page_card_shown(card) != 0 { return GetFocus() == HWND(card.assumingMemoryBound(to: HWND__.self)) }
        return handle.map { nt_text_focused($0) != 0 } ?? false
    }

    /// fail puts the failure card up over the page with `reason`, or takes it down for nil; the card keeps the keys while
    /// the page had them, as a failed WebView2 page's host does.
    func fail(_ reason: String?) {
        guard reason != failure else { return }
        let had = holdsFocus
        failure = reason
        if reason != nil, card == nil, let owner {
            let context = Unmanaged.passUnretained(events).toOpaque()
            card = nt_page_card_create(UnsafeMutableRawPointer(owner), { context, event in
                guard let context else { return }
                let events = Unmanaged<Events>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated {
                    switch event {
                    case NT_PAGE_CARD_RELOAD: events.page?.onFailureReload?()
                    case NT_PAGE_CARD_ESCAPE: events.page?.onEscape?()
                    default: break
                    }
                }
            }, context)
            if let card { nt_page_card_move(card, placed.x, placed.y, placed.width, placed.height) }
        }
        showCard()
        if had { focus() }
    }

    private func showCard() {
        guard let card else { return }
        guard let failure else { return nt_page_card_show(card, nil, nil, nil, 0, 0) }
        let look = WebOverlayPage.failureCard(failure, theme: currentTheme)
        let title = Array(look.title.utf16) + [0], detail = Array(look.detail.utf16) + [0], button = Array(look.button.utf16) + [0]
        nt_page_card_show(card, title, detail, button, look.foreground, look.background)
    }

    func keysOff(_ off: Bool) { keysOff = off }

    func setOnScreen(_ onScreen: Bool) {}

    func setZoom(_ zoom: Double) {
        guard zoom != self.zoom else { return }
        self.zoom = zoom
        restyle()
        if markdown { return }
        // a new size is a new default format, which RichEdit gives the whole text, colors included
        if !runs.isEmpty || code != nil { pushRuns(again: true, plain: true) }
    }

    func focusSearch() {
        if let handle { nt_text_focus_find(handle) }
    }

    func blurSearch() {
        if let handle { nt_text_blur_find(handle) }
    }

    /// query is the Find field's text.
    var query: String {
        guard let handle else { return "" }
        var buffer = [UInt16](repeating: 0, count: 256)
        var length = Int(nt_text_query(handle, &buffer, Int32(buffer.count)))
        if length >= buffer.count {
            buffer = [UInt16](repeating: 0, count: length + 1)
            length = Int(nt_text_query(handle, &buffer, Int32(buffer.count)))
        }
        return String(decoding: buffer.prefix(length), as: UTF16.self)
    }

    /// setQuery puts a query the model holds in the field without reporting it back.
    func setQuery(_ query: String) {
        guard let handle, query != self.query else { return }
        let units = Array(query.utf16) + [0]
        units.withUnsafeBufferPointer { nt_text_set_query(handle, $0.baseAddress) }
    }

    /// bar draws the Wrap button's state and the search counter as text.js does.
    func bar(wrapped: Bool, query: String, matches: Int, current: Int) {
        guard let handle else { return }
        let counter = query.isEmpty ? "" : matches == 0 ? L10n.t("textPage.noMatches") : L10n.t("textPage.match", ["current": "\(current)", "count": "\(matches)"])
        let units = Array(counter.utf16) + [0]
        units.withUnsafeBufferPointer {
            nt_text_bar(handle, wrapped ? 1 : 0, $0.baseAddress, matches > 0 ? 1 : 0, query.isEmpty ? 0 : 1)
        }
    }

    /// style colors the shown text: its code in `language` as the Mac highlights it when SwiftHighlight has the
    /// language, else from its SGR runs. A log's later text passes all its runs again.
    func style(_ runs: [TextStyleRun], text: String, language: String?) {
        let had = !self.runs.isEmpty || code != nil
        self.runs = runs
        code = language.map { (text, $0) }
        codeStamp &+= 1
        highlighted = nil
        highlighting?.cancel()
        highlighting = nil
        highlightingFor = nil
        if had || !runs.isEmpty || code != nil { pushRuns(again: false) }
    }

    private func pushRuns(again: Bool, plain: Bool = false) {
        guard let handle else { return }
        var starts: [Int32] = [], lengths: [Int32] = [], foregrounds: [UInt32] = [], backgrounds: [UInt32] = [], flags: [Int32] = []
        let palette = theme ?? HtmlOverlayTheme(background: "#1e1e1e", foreground: "#d4d4d4", dark: true)
        if let code, highlighted?.theme != palette {
            // the plain text shows now; the colors follow once the pass ends, unless the text or theme moved on
            if highlightingFor != palette { highlight(code, palette: palette) }
            if !again { return }
        }
        if code != nil, let highlighted = highlighted?.runs {
            for run in highlighted {
                starts.append(Int32(clamping: run.start))
                lengths.append(Int32(clamping: run.length))
                foregrounds.append(run.foreground)
                backgrounds.append(0xFFFF_FFFF)
                flags.append(run.italic ? 2 : 0)
            }
        } else {
            var offset = 0
            for run in runs {
                defer { offset += run.length }
                guard !run.style.isPlain else { continue }
                starts.append(Int32(clamping: offset))
                lengths.append(Int32(clamping: run.length))
                foregrounds.append(run.style.foreground.map(rgb) ?? 0xFFFF_FFFF)
                backgrounds.append(run.style.background.map(rgb) ?? 0xFFFF_FFFF)
                flags.append(run.style.bold ? 1 : 0)
            }
        }
        let held = nt_text_runs(handle, starts, lengths, foregrounds, backgrounds, flags, Int32(starts.count), again ? (plain ? 2 : 1) : 0)
        if code != nil, starts.count > 0 { log(.debug, "native text page colors: \(starts.count) runs, \(held) ms on the UI thread for the screen in view") }
    }

    private func highlight(_ code: (text: String, language: String), palette: HtmlOverlayTheme) {
        highlighting?.cancel()
        highlightingFor = palette
        let stamp = codeStamp, colors = palette.palette, dark = palette.dark
        let foreground = UInt32(palette.foreground.dropFirst(), radix: 16) ?? 0xD4D4D4
        let background = UInt32(palette.background.dropFirst(), radix: 16) ?? 0x1E1E1E
        highlighting = Task { @MainActor [weak self] in
            let (runs, took) = await Task.detached(priority: .userInitiated) { () -> ([TextHighlight.Run]?, Duration) in
                let clock = ContinuousClock()
                var runs: [TextHighlight.Run]?
                let took = clock.measure {
                    runs = TextHighlight.runs(code.text, language: code.language, palette: colors, foreground: foreground,
                                              background: background, dark: dark)
                }
                return (runs, took)
            }.value
            log(.debug, "native text page tokens: \(code.language), \(code.text.utf8.count) bytes, \(runs?.count ?? 0) runs in \(took.components.seconds * 1000 + took.components.attoseconds / 1_000_000_000_000_000) ms")
            guard let self, !Task.isCancelled, stamp == self.codeStamp else { return }
            self.highlighted = (palette, runs ?? [])
            self.highlighting = nil
            self.highlightingFor = nil
            self.pushRuns(again: true)
        }
    }

    /// rgb is an SGR color as text.js draws it: the theme's 16 colors, else xterm's, then xterm's cube and gray ramp.
    private func rgb(_ color: TextColor) -> UInt32 {
        switch color {
        case .rgb(let red, let green, let blue):
            return UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue)
        case .indexed(let index) where index < 16:
            if let palette = theme?.palette, palette.count == 16, let value = UInt32(palette[index].dropFirst(), radix: 16) { return value }
            return Self.xterm[max(index, 0)]
        case .indexed(let index) where index >= 232:
            let gray = UInt32(min(8 + (index - 232) * 10, 255))
            return gray << 16 | gray << 8 | gray
        case .indexed(let index):
            let level = { (value: Int) -> UInt32 in value == 0 ? 0 : UInt32(55 + value * 40) }
            let cube = index - 16
            return level(cube / 36) << 16 | level(cube / 6 % 6) << 8 | level(cube % 6)
        }
    }

    private static let xterm: [UInt32] = [0x000000, 0xCD0000, 0x00CD00, 0xCDCD00, 0x0000EE, 0xCD00CD, 0x00CDCD, 0xE5E5E5,
                                          0x7F7F7F, 0xFF0000, 0x00FF00, 0xFFFF00, 0x5C5CFF, 0xFF00FF, 0x00FFFF, 0xFFFFFF]

    /// logBar draws a log's Follow and its notes, as text.js's log bar does.
    func logBar(following: Bool, report: TextLogReport?) {
        guard let handle else { return }
        var notes: [String] = []
        if report?.clipped == true { notes.append(L10n.t("textPage.clipped")) }
        if report?.waiting == true { notes.append(L10n.t("textPage.waiting")) }
        if report?.unreadable == true { notes.append("unreadable data") }
        let units = Array(notes.joined(separator: " · ").utf16) + [0]
        units.withUnsafeBufferPointer { nt_text_log_bar(handle, following ? 1 : 0, $0.baseAddress, amber) }
    }

    /// update shows a log's new text in place, a paused page keeping its lines past the `shift` the head took.
    func update(_ text: String, shift: LogShift.Shift) {
        guard let handle else { return }
        let units = Array(text.utf16)
        let dropped: Int32 = shift.replaced ? -1 : Int32(clamping: shift.dropped)
        units.withUnsafeBufferPointer { nt_text_update(handle, $0.baseAddress, Int32($0.count), dropped) }
    }

    func toTop() {
        if let handle { nt_text_top_of_text(handle) }
    }

    /// amber is the theme's color 11, text.js's paused Follow and current match.
    private var amber: UInt32 {
        (theme.flatMap { $0.palette.count == 16 ? UInt32($0.palette[11].dropFirst(), radix: 16) : nil }) ?? 0xD9B45A
    }

    /// expandBar shows Expand after Wrap with `caption`, or none for nil.
    func expandBar(_ caption: String?) {
        guard let handle else { return }
        let units = Array((caption ?? "").utf16) + [0]
        units.withUnsafeBufferPointer { nt_text_expand_bar(handle, $0.baseAddress) }
    }

    /// header pins the first line under the bar as an expanded table's header row.
    func header(_ on: Bool) {
        if let handle { nt_text_header(handle, on ? 1 : 0) }
    }

    /// numbers numbers the gutter by the shown line each file line starts at, `starts` as `JSONLines.Formatted` gives it.
    func numbers(_ starts: [Int]) {
        guard let handle, let total = starts.last, total > 0 else { return }
        var numbers = [Int32](repeating: 0, count: total)
        for (index, start) in starts.dropLast().enumerated() where start >= 0 && start < total { numbers[start] = Int32(clamping: index + 1) }
        nt_text_numbers(handle, numbers, Int32(numbers.count))
    }

    /// name gives the page its UI Automation name, "Text page: <file>".
    func name(_ file: String) {
        guard let handle else { return }
        let units = Array(file.utf16) + [0]
        units.withUnsafeBufferPointer { nt_text_name(handle, $0.baseAddress) }
    }

    func setWrap(_ wrapped: Bool) {
        if let handle { nt_text_set_wrap(handle, wrapped ? 1 : 0) }
    }

    /// marks shows the matches, `current` (an index, nil for none) in text.js's current-match colors.
    func marks(_ matches: [Range<Int>], current: Int?) {
        guard let handle else { return }
        let theme = theme ?? HtmlOverlayTheme(background: "#1e1e1e", foreground: "#d4d4d4", dark: true)
        let background = UInt32(theme.background.dropFirst(), radix: 16) ?? 0x1E1E1E
        let amber = (theme.palette.count == 16 ? UInt32(theme.palette[11].dropFirst(), radix: 16) : nil) ?? 0xD9B45A
        let starts = matches.map { Int32(clamping: $0.lowerBound) }, lengths = matches.map { Int32(clamping: $0.count) }
        nt_text_marks(handle, starts, lengths, Int32(starts.count), Int32(current ?? -1), Self.mix(amber, background, 0.35), amber,
                      background)
    }

    func reveal(_ range: Range<Int>) {
        if let handle { nt_text_reveal(handle, Int32(clamping: range.lowerBound), Int32(clamping: range.count)) }
    }

    /// topOffset is the UTF-16 offset of the first character in view.
    var topOffset: Int { handle.map { Int(nt_text_top($0)) } ?? 0 }
    func loadState() -> HtmlLoadState { handle == nil || failure != nil ? .failed : shown ? .loaded : .loading }
    func documentTitle() -> String? { nil }
    func loadError() -> String? { handle == nil ? "the text view could not be created" : failure }
    func address() -> URL? { nil }
    func go(back: Bool) -> Bool { false }
    func reload() {}

    func close() {
        if let card { nt_page_card_destroy(card) }
        card = nil
        onFailureReload = nil
        highlighting?.cancel()
        highlighting = nil
        highlightingFor = nil
        onEscape = nil
        onReload = nil
        onFind = nil
        onChord = nil
        onZoom = nil
        onQuery = nil
        onStep = nil
        onClear = nil
        onWrap = nil
        onExpand = nil
        onPainted = nil
        onLoaded = nil
        onCharacter = nil
        onFollow = nil
        onScrolled = nil
        onTheme = nil
        onLink = nil
        onHeadings = nil
        onMoved = nil
        onColumn = nil
        events.page = nil
        if let handle { nt_text_destroy(handle) }
        handle = nil
    }
}
