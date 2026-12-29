import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// DashboardCard is one card as the window paints it: its grid cell, its chip and what covers its pane.
struct DashboardCard {
    let member: DashboardMember
    let cell: NativeDashboard.Cell
    let chip: NativeOverlay.Rect
    let label: String
    let colors: NativeDashboard.Chip
    let cover: DashboardCover?
}

/// The dashboard as upstream's DashboardView: the window body with the sidebar hidden and the title bar stripped, each
/// pane's terminal in a rounded card whose chip carries its session's agent status.
extension NativeShell {
    static let dashboardPulseTimer: UINT_PTR = 0xA6E9
    static let dashboardClickTimer: UINT_PTR = 0xA6EA

    /// dashboardStores are the trees the grid takes sessions from: the local window's and any server's catalog.
    var dashboardStores: [AppStore] { [localStore] + servers.map(\.remote.store) }

    /// dashboardSessions are the sessions with a terminal here to be a cell: every local one, and every server session
    /// the deck holds terminals for (#277), as a Mac's remote window mounts each of its rows (#722).
    var dashboardSessions: [Foundation.UUID] {
        locals.map(\.id) + servers.flatMap { $0.remote.store.workspaces.flatMap(\.sessions).map(\.id) }.filter { serverDeck[$0] != nil }
    }

    func dashboardHasSplit(_ id: Foundation.UUID) -> Bool { dashboardRow(id)?.split != nil }

    /// dashboardRow is what session `id`'s card draws from: its row, its name, and its split while that has a terminal.
    private func dashboardRow(_ id: Foundation.UUID) -> (stored: Session, name: String, split: NativeSplit?)? {
        if let session = local(id) { return (session.stored, session.name, session.splitTerminal == nil ? nil : session.split) }
        guard serverDeck[id] != nil, let row = serverRow(id)?.row else { return nil }
        return (row, name(of: id) ?? row.displayName, serverSplit(of: id))
    }

    /// dashboardMRU is the MRU grid's terminal sessions in the navigation scope (the flagged view, the workspace filter),
    /// most recent first and then the rest in sidebar order.
    var dashboardMRU: [Foundation.UUID] {
        let ids = Set(dashboardSessions)
        return NativeDashboard.mruSessions(recent: recentSessions, stores: dashboardStores, fill: true).filter(ids.contains)
    }

    /// toggleDashboard opens the grid on `dashboardMRU`, the cell font scaled to it, or closes it; with none in scope it
    /// does nothing.
    func toggleDashboard() {
        if dashboard != nil {
            closeDashboard()
            return
        }
        let members = NativeDashboard.members(for: dashboardMRU.map { .init(session: $0, pane: nil) }, hasSplit: dashboardHasSplit).members
        guard !members.isEmpty else { return }
        openDashboard(members, fontMode: .auto)
    }

    func openDashboard(_ members: [DashboardMember], fontMode: DashboardFontMode) {
        zoom.clear()
        if dashboard != nil { closeDashboard(refocus: false) }
        quick?.hide()
        let inView = selected.flatMap { id in dashboardRow(id).map { DashboardMember(session: id, surface: $0.split?.focused == true ? .split : .primary) } }
        let size = fontMode.appliedFontSize(memberCount: members.count, base: Double(terminalPoints))
        dashboard = NativeControl.Dashboard(members: members, highlighted: inView.flatMap { members.contains($0) ? $0 : nil } ?? members.first,
                                            fontMode: fontMode, fontSize: size)
        if let size { members.compactMap(memberTerminal).forEach { $0.setFontSize(Float(size)) } }
        log("native shell: dashboard of \(members.count) pane(s)")
        // the sidebar and the bar's controls give way to the grid
        layout()
        titleChanged()
        focus()
    }

    func closeDashboard() { closeDashboard(refocus: true) }

    func closeDashboard(refocus: Bool) {
        guard let open = dashboard else { return }
        dashboard = nil
        dashboardCards = []
        dashboardPendingClick = nil
        if let window {
            KillTimer(window, Self.dashboardClickTimer)
            KillTimer(window, Self.dashboardPulseTimer)
        }
        dashboardPulsing = false
        if open.fontSize != nil { open.members.compactMap(memberTerminal).forEach { $0.setFontSize(terminalPoints) } }
        layout()
        titleChanged()
        InvalidateRect(window, nil, false)
        if refocus { focus() }
    }

    /// dashboardSessionsChanged drops the cells whose pane is gone, and closes a grid left with none.
    func dashboardSessionsChanged() {
        guard let open = dashboard else { return }
        let survivors = open.members.filter { memberTerminal($0) != nil }
        guard survivors != open.members else { return }
        closeDashboard(refocus: false)
        if !survivors.isEmpty { openDashboard(survivors, fontMode: open.fontMode) }
    }

    /// dashboardSplitPromoted keeps the split pane's card once it becomes the session's primary pane, as a Mac's
    /// `promoteSplitMember` does (upstream 0.50), so the prune that follows does not drop it.
    func dashboardSplitPromoted(_ session: Foundation.UUID) {
        guard var open = dashboard else { return }
        let promoted = DashboardMember(session: session, surface: .split)
        let destination = DashboardMember(session: session, surface: .primary)
        guard let index = open.members.firstIndex(of: promoted) else { return }
        if open.members.contains(destination) { open.members.remove(at: index) } else { open.members[index] = destination }
        if open.highlighted == promoted { open.highlighted = destination }
        dashboard = open
    }

    private func memberTerminal(_ member: DashboardMember) -> NativeTerminal? {
        let pane: NativePane = member.surface == .split ? .split : .primary
        if let session = local(member.session) { return session.pane(pane) }
        return serverPane(pane, of: member.session)
    }

    func placeDashboard(_ dashboard: NativeControl.Dashboard, in area: Rect) {
        refreshDashboardCards(dashboard, in: area)
        let shown = Set(dashboardCards.filter { $0.cover == nil }.compactMap { memberTerminal($0.member).map(ObjectIdentifier.init) })
        for terminal in terminalsShown where !shown.contains(ObjectIdentifier(terminal)) { placePane(terminal, nil, shown: false) }
        for card in dashboardCards where card.cover == nil {
            guard let terminal = memberTerminal(card.member) else { continue }
            placePane(terminal, card.cell.terminal, shown: true)
        }
    }

    /// refreshDashboardCards lays the cards out again with each session's name, status and cover, and repaints them.
    private func refreshDashboardCards(_ dashboard: NativeControl.Dashboard, in area: Rect) {
        let metrics = NativeDashboard.Metrics(dpi: dpi)
        let cells = NativeDashboard.cells(in: area, count: dashboard.members.count, metrics: metrics)
        let colors = dashboardColors
        let paintDpi = dpi
        let width = { (text: String) in nt_dashboard_text_width(paintDpi, Array(text.utf16) + [0]) }
        dashboardCards = zip(dashboard.members, cells).compactMap { member, cell in
            guard let session = dashboardRow(member.session) else { return nil }
            let name = NativeDashboard.label(name: session.name, member: member, split: session.split?.axis)
            let label = NativeDashboard.middleTruncated(name, limit: NativeDashboard.labelLimit(of: cell, metrics: metrics), width: width)
            let indicator = session.stored.agentIndicator
            let chip = NativeDashboard.chip(indicator: indicator, statusRGB: settings.agentStatus.glyph(indicator)?.rgb,
                                            highlighted: member == dashboard.highlighted, idleFill: colors.idle.fill, idleText: colors.idle.text)
            return DashboardCard(member: member, cell: cell, chip: NativeDashboard.chip(of: cell, textWidth: width(label), metrics: metrics),
                                 label: label, colors: chip, cover: session.stored.dashboardCover(for: member.surface == .split ? .right : .left))
        }
        syncDashboardPulse()
        InvalidateRect(window, nil, false)
    }

    /// dashboardStatusChanged repaints the chips after a session's name, status or overlay changed.
    func dashboardStatusChanged() {
        guard let dashboard else { return }
        refreshDashboardCards(dashboard, in: sessionArea)
    }

    /// dashboardColors are the backdrop's terminal background, the ring's chrome text, the border and an idle chip's.
    private var dashboardColors: (background: UInt32, foreground: UInt32, border: UInt32, idle: (fill: UInt32, text: UInt32)) {
        let palette = framePalette
        let theme = TerminalAppearance.systemColors == nil ? NativeTerminal.theme : nil
        // a card's strip under its terminal reads as the terminal's own: unthemed, that is the shim's 0x1E1E1E
        let background = theme?.background ?? (TerminalAppearance.systemColors == nil ? 0x1E1E1E : palette.palBg)
        let foreground = palette.chromeText
        return (background, foreground, NativeDashboard.border(background: background, chromeText: foreground),
                NativeDashboard.idleColors(theme: theme, background: background, chromeText: foreground))
    }

    /// withDashboardPaint lends the open dashboard's cards to the title bar's paint, nil while it is closed.
    func withDashboardPaint(_ body: (UnsafePointer<nt_dashboard>?) -> Void) {
        guard dashboard != nil else { return body(nil) }
        let colors = dashboardColors
        let animated = nt_animations_enabled() != 0
        let wash = animated ? NativeDashboard.washLevel(milliseconds: GetTickCount64()) : 0
        var strings: [UnsafeMutablePointer<UInt16>] = []
        defer { strings.forEach { $0.deallocate() } }
        func wide(_ text: String?) -> UnsafePointer<UInt16>? {
            guard let text else { return nil }
            let units = Array(text.utf16) + [0]
            let pointer = UnsafeMutablePointer<UInt16>.allocate(capacity: units.count)
            pointer.initialize(from: units, count: units.count)
            strings.append(pointer)
            return UnsafePointer(pointer)
        }
        let cards = dashboardCards.map { card in
            let frame = card.cell.frame
            let (kind, source, title): (Int32, String?, String?) = switch card.cover {
            case .page(let identity, let title): (1, identity, title)
            case .program(let command): (2, command, nil)
            case nil: (0, nil, nil)
            }
            return nt_dashboard_card(left: frame.x, top: frame.y, right: frame.x + frame.width, bottom: frame.y + frame.height,
                                     highlighted: card.member == dashboard?.highlighted ? 1 : 0,
                                     chip_left: card.chip.x, chip_top: card.chip.y, chip_right: card.chip.x + card.chip.width,
                                     chip_bottom: card.chip.y + card.chip.height, chip_fill: card.colors.fill(wash: wash),
                                     chip_text: card.colors.text, chip_label: wide(card.label),
                                     cover: kind,
                                     cover_source: wide(source), cover_title: wide(title))
        }
        let metrics = NativeDashboard.Metrics(dpi: dpi)
        cards.withUnsafeBufferPointer { buffer in
            var paint = nt_dashboard(background: colors.background, foreground: colors.foreground, border: colors.border,
                                     radius: metrics.radius, ring: metrics.ring, cards: buffer.baseAddress, count: Int32(buffer.count))
            withUnsafePointer(to: &paint) { body($0) }
        }
    }

    /// syncDashboardPulse runs the wash's frame timer only while a chip blinks and Windows animates.
    private func syncDashboardPulse() {
        guard let window else { return }
        let wanted = dashboard != nil && nt_animations_enabled() != 0 && dashboardCards.contains { $0.colors.wash != nil }
        guard wanted != dashboardPulsing else { return }
        dashboardPulsing = wanted
        if wanted { SetTimer(window, Self.dashboardPulseTimer, 33, nil) } else { KillTimer(window, Self.dashboardPulseTimer) }
    }

    /// dashboardPulseTick repaints the blinking chips alone.
    func dashboardPulseTick() {
        guard dashboard != nil else { return syncDashboardPulse() }
        if nt_animations_enabled() == 0 { return syncDashboardPulse() }
        for card in dashboardCards where card.colors.wash != nil {
            var rect = RECT(left: card.chip.x, top: card.chip.y, right: card.chip.x + card.chip.width, bottom: card.chip.y + card.chip.height)
            InvalidateRect(window, &rect, false)
        }
    }

    /// dashboardClick rings the clicked card, then enters it after upstream's short delay unless the highlight moved.
    func dashboardClick(x: Int32, y: Int32) {
        guard var open = dashboard, let index = NativeDashboard.cell(at: x, y, in: dashboardCards.map(\.cell)) else { return }
        let member = dashboardCards[index].member
        open.highlighted = member
        dashboard = open
        dashboardPendingClick = member
        dashboardStatusChanged()
        SetTimer(window, Self.dashboardClickTimer, NativeDashboard.clickDelay, nil)
    }

    func dashboardClickTick() {
        KillTimer(window, Self.dashboardClickTimer)
        guard let member = dashboardPendingClick else { return }
        dashboardPendingClick = nil
        if dashboard?.highlighted == member { jump(to: member) }
    }

    /// dashboardKey answers a key while the grid has the keyboard: arrows move the highlight, Enter jumps, Esc closes,
    /// and the keymap's chords run their commands, a held one repeating only as `WindowsKeymap.press(_:repeating:)` lets it.
    func dashboardKey(_ key: Int32, repeating: Bool = false) -> Bool {
        guard var open = dashboard else { return false }
        let direction: DashboardLayout.Direction? = switch key {
        case VK_LEFT: .left
        case VK_RIGHT: .right
        case VK_UP: .up
        case VK_DOWN: .down
        default: nil
        }
        if let direction, let highlighted = open.highlighted, let from = open.members.firstIndex(of: highlighted) {
            let (columns, _) = DashboardLayout.grid(count: open.members.count)
            open.highlighted = open.members[DashboardLayout.move(from: from, direction: direction, cols: columns, count: open.members.count)]
            dashboard = open
            dashboardStatusChanged()
            return true
        }
        switch key {
        case VK_RETURN:
            if let highlighted = open.highlighted { jump(to: highlighted) }
            return true
        case VK_ESCAPE:
            closeDashboard()
            return true
        default:
            guard let chord = Keys.chord(virtualKey: key) else { return false }
            if let command = WindowsKeymap.fixedWindowCommand(for: chord) {
                if !repeating { windowCommand(command) }
                return true
            }
            switch Keys.keymap.press(chord, repeating: repeating) {
            case .command(let command):
                windowCommand(command)
                return true
            case .custom(let command):
                runCustomCommand(command, sessionless: true)
                return true
            case .consumed: return true
            case .pass: return false
            }
        }
    }

    /// jump closes the grid into `member`'s session with that pane focused.
    private func jump(to member: DashboardMember) {
        closeDashboard(refocus: false)
        select(member.session, records: true)
        if let row = dashboardRow(member.session)?.stored, row.hasSplit {
            row.splitFocused = member.surface == .split
            panesChanged(member.session)
        }
        focus()
    }
}
