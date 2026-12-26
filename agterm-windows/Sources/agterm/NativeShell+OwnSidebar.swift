import AgtermWinKit
import agtermCore
import Foundation
import NativeShim
import WinSDK

/// NativeSidebarMeasure measures sidebar text through DirectWrite, each text and size once.
@MainActor
final class NativeSidebarMeasure: @MainActor SidebarMeasure {
    static let shared = NativeSidebarMeasure()
    private var widths: [String: Double] = [:]
    private var heights: [Double: Double] = [:]

    func lineHeight(size: Double) -> Double {
        if let known = heights[size] { return known }
        var width = 0.0, height = 0.0
        nt_sidebar_measure(Array("Ag".utf16) + [0], size, nil, 0, &width, &height)
        heights[size] = height
        return height
    }

    func width(_ text: SidebarLayout.Text, size: Double) -> Double {
        let key: String
        let chars: [UInt16]
        var runs: [UInt32] = []
        switch text {
        case .name(let name), .glyph(let name):
            chars = Array(name.utf16) + [0]
            key = "n\(size)|\(name)"
        case .info(let line):
            chars = line.text
            runs = line.runs
            key = "i\(size)|\(line.runs)|\(String(decoding: line.text, as: UTF16.self))"
        }
        if let known = widths[key] { return known }
        if widths.count > 4096 { widths = [:] }
        var width = 0.0, height = 0.0
        runs.withUnsafeBufferPointer { nt_sidebar_measure(chars, size, $0.baseAddress, Int32(runs.count / 4), &width, &height) }
        widths[key] = width
        return width
    }
}

extension NativeShell {
    /// pushOwnSidebar lays out the rows the last rebuild computed and hands them to the drawn sidebar, keeping the entry at
    /// the top of the view where it was.
    func pushOwnSidebar() {
        guard let ownSidebar, let source = ownSource else { return }
        let (roots, rows) = source
        let drawn = Dictionary(rows.map { ($0.shape.id, $0.content) }, uniquingKeysWith: { first, _ in first })
        func node(_ item: SessionSidebar.Item) -> SidebarLayout.Node {
            let content = drawn[item.id]
            return SidebarLayout.Node(id: item.id, title: content?.title ?? item.title, isWorkspace: item.isWorkspace, expanded: item.expanded,
                                      info: content?.info, glyph: content?.glyph, icon: (content?.icon ?? 0) != 0,
                                      progress: content?.progress != nil, children: item.children.map(node))
        }
        let hidden = settings.interface.hidden
        // rows take the whole width while they fit, and leave the scroll bar its strip only while it shows (#829)
        let points = Double(sidebarWidth) * 96 / Double(max(dpi, 1))
        func laidOut(width: Double) -> SidebarLayout {
            let metrics = SidebarLayout.Metrics(fontSize: ownFontSize, density: previewDensity ?? settings.interface.density, width: max(width, 40),
                                                icons: !(hidden.contains(.workspaceIcons) && hidden.contains(.sessionIcons)),
                                                chevrons: !hidden.contains(.workspaceChevrons), addSession: !hidden.contains(.workspaceAddSession))
            return SidebarLayout(roots.map { node($0.item) }, metrics: metrics, measure: NativeSidebarMeasure.shared)
        }
        let anchor = ownLayout?.anchor(at: nt_sidebar_offset(ownSidebar))
        let viewport = nt_sidebar_viewport(ownSidebar)
        var layout = laidOut(width: points)
        if layout.contentHeight > viewport { layout = laidOut(width: points - Double(GetSystemMetricsForDpi(SM_CXVSCROLL, 96))) }
        ownLayout = layout
        var offset = layout.offset(for: anchor, fallback: nt_sidebar_offset(ownSidebar), viewport: viewport)
        // the keyboard's entry is a workspace only until a session is selected some other way
        if let cursor = ownCursor, cursor == selected || !layout.entries.contains(where: { $0.id == cursor && $0.isWorkspace }) || selected != ownShownSelection {
            ownCursor = nil
        }
        // a selection made anywhere, a key, a command or the control API, scrolls into view
        // ...except one `session select --no-reveal` chose, as a Mac's sidebar leaves it. The flag waits for the selection
        // itself: closing a dashboard or a zoom first lays the sidebar out while the old session is still selected.
        if selected != ownShownSelection {
            ownReveal = selected == ownNoReveal ? nil : selected
            ownNoReveal = nil
        }
        ownShownSelection = selected
        var revealed = false
        if let reveal = ownReveal, let index = layout.entries.firstIndex(where: { $0.id == reveal }) {
            offset = layout.offset(revealing: index, from: offset, viewport: viewport)
            revealed = true
        }
        ownReveal = nil
        let caret = ownCaretID
        let marks = Set(sidebarMarksForOwnSidebar)
        // every string and run table stays alive until nt_sidebar_set has copied it
        var keep: [[UInt16]] = []
        var keepRuns: [[UInt32]] = []
        var entries: [NtSidebarEntry] = []
        // swiftlint:disable:next large_tuple
        func rect(_ value: SidebarLayout.Rect?) -> (Double, Double, Double, Double) {  // a C double[4] imports as a 4-tuple
            guard let value else { return (0, 0, 0, 0) }
            return (value.x, value.y, value.width, value.height)
        }
        for entry in layout.entries {
            let content = drawn[entry.id]
            var flags: Int32 = 0
            if entry.id == caret { flags |= Int32(NT_SIDEBAR_SELECTED) }
            if marks.contains(entry.id) { flags |= Int32(NT_SIDEBAR_MARKED) }
            if content?.ended == true { flags |= Int32(NT_SIDEBAR_ENDED) }
            if entry.expanded { flags |= Int32(NT_SIDEBAR_EXPANDED) }
            if content?.blink == true { flags |= Int32(NT_SIDEBAR_BLINK) }
            if entry.tipped { flags |= Int32(NT_SIDEBAR_TIPPED) }
            if entry.hasChildren { flags |= Int32(NT_SIDEBAR_PARENT) }
            keep.append(Array(entry.title.utf16) + [0])
            keep.append(content?.info?.text ?? [0])
            keep.append(content?.glyph.map { Array($0.utf16) + [0] } ?? [0])
            keep.append(content?.tip.map { Array($0.utf16) + [0] } ?? [0])
            keepRuns.append(content?.info?.runs ?? [])
            var value = NtSidebarEntry()
            value.flags = flags
            value.frame = rect(entry.frame)
            value.chevron = rect(entry.chevron)
            value.icon = rect(entry.icon)
            value.name = rect(entry.name)
            value.info = rect(entry.info)
            value.glyph = rect(entry.glyph)
            value.progress = rect(entry.progress)
            value.add = rect(entry.add)
            value.run_count = Int32((content?.info?.runs.count ?? 0) / 4)
            value.icon_code = content?.icon ?? 0
            value.icon_style = content?.iconStyle ?? 0
            value.glyph_rgb = content?.rgb ?? 0
            value.tint_light = content?.tintLight ?? 0
            value.tint_dark = content?.tintDark ?? 0
            value.tint_parts = content?.tintParts ?? 0
            value.progress_state = content?.progressState ?? 0
            value.progress_percent = Int32(content?.progress?.progress.percent ?? -1)
            value.tag = ownTag(entry.id) ?? 0
            value.depth = Int32(entry.depth)
            // Settings ▸ Appearance ▸ Workspace name weight, a Mac's; a session's name keeps the regular weight
            value.name_weight = entry.isWorkspace ? TerminalAppearance.workspaceWeight.fontWeight : 0
            entries.append(value)
        }
        var pointers: [UnsafeMutablePointer<UInt16>] = []
        var runPointers: [UnsafeMutablePointer<UInt32>?] = []
        for text in keep {
            let copy = UnsafeMutablePointer<UInt16>.allocate(capacity: text.count)
            copy.initialize(from: text, count: text.count)
            pointers.append(copy)
        }
        for runs in keepRuns {
            guard !runs.isEmpty else { runPointers.append(nil); continue }
            let copy = UnsafeMutablePointer<UInt32>.allocate(capacity: runs.count)
            copy.initialize(from: runs, count: runs.count)
            runPointers.append(copy)
        }
        defer {
            pointers.forEach { $0.deallocate() }
            runPointers.forEach { $0?.deallocate() }
        }
        for index in entries.indices {
            entries[index].title = UnsafePointer(pointers[index * 4])
            entries[index].info_text = UnsafePointer(pointers[index * 4 + 1])
            entries[index].glyph_text = UnsafePointer(pointers[index * 4 + 2])
            entries[index].tip_text = UnsafePointer(pointers[index * 4 + 3])
            entries[index].runs = runPointers[index].map { UnsafePointer($0) }
        }
        nt_sidebar_set(ownSidebar, entries, Int32(entries.count), layout.contentHeight, ownFontSize, max(9, ownFontSize - 1.5), offset)
        if revealed { nt_sidebar_scroll_to(ownSidebar, offset, 0) }
    }

    /// ownSidebarClick does what a click on the drawn sidebar asks (`SidebarLayout.click`): a workspace's "+" adds a session
    /// there; a chevron, a workspace's icon and a double click fold, a click on a workspace row folds it too under Settings ▸
    /// General ▸ Click a workspace row to expand or collapse, as on a Mac, and a session is selected.
    func ownSidebarClick(_ point: NtSidebarPoint) {
        guard let layout = ownLayout, let hit = layout.hit(x: point.x, y: point.y) else { return }
        let entry = layout.entries[hit.index]
        guard let tag = ownTag(entry.id) else { return }
        if hit.part == .add, point.kind == 1, launchInWorkspace(tag) { return }
        // another click on the same row, a double click's second press above all, drops the fold its first press left waiting;
        // a click on another row leaves it
        ownRowFold[entry.id, default: 0] += 1
        lastRowClick = ProcessInfo.processInfo.systemUptime
        switch SidebarLayout.click(hit.part, double: point.kind == 2, isWorkspace: entry.isWorkspace, hasChildren: entry.hasChildren,
                                   rowClickExpands: settings.general.rowClickExpands) {
        case .fold: ownFold(tag, expanded: !entry.expanded)
        case .foldLater:
            ownMoveCaret(to: hit.index)
            foldRowLater(entry.id)
        case .caret: ownMoveCaret(to: hit.index)
        case .select:
            // Ctrl toggles a session's mark and Shift marks a run of them, for a drag of several, as on the TreeView
            if point.keys != 0 { return markRow(tag, mode: point.keys & 1 != 0 ? 1 : 2) }
            userSelected(tag)
        }
    }

    /// foldRowLater folds workspace `id` once Windows' double-click time has passed, as a Mac's row click waits out its
    /// double-click interval, unless another click came first or the setting went off meanwhile.
    private func foldRowLater(_ id: Foundation.UUID) {
        let fold = ownRowFold[id]
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(GetDoubleClickTime()))) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.ownRowFold[id] == fold, self.settings.general.rowClickExpands,
                      let entry = self.ownLayout?.entries.first(where: { $0.id == id }), entry.hasChildren, let tag = self.ownTag(id) else { return }
                self.ownFold(tag, expanded: !entry.expanded)
            }
        }
    }

    func ownTag(_ id: Foundation.UUID) -> Int64? {
        guard let rows = renderedRows, let index = rows.firstIndex(where: { $0.shape.id == id }), rowTags.indices.contains(index) else { return nil }
        return rowTags[index]
    }

    var ownCaretID: Foundation.UUID? { ownCursor ?? selected }

    /// ownFold folds a workspace or a session's companions and shows it at once, not on the store's next pass.
    private func ownFold(_ tag: Int64, expanded: Bool) {
        folded(tag, expanded: expanded)
        // after folded's own hop, which changes the store
        DispatchQueue.main.async { [weak self] in self?.setNeedsRebuild() }
    }

    var ownCaretIndex: Int? {
        guard let caret = ownCaretID else { return nil }
        return ownLayout?.entries.firstIndex { $0.id == caret }
    }

    /// toggleOwnSidebarFocus is F6: into the drawn sidebar, and from it back to the terminal. False without one, so F6
    /// reaches the terminal.
    func toggleOwnSidebarFocus() -> Bool {
        guard let ownSidebar, IsWindowVisible(ownSidebar.assumingMemoryBound(to: HWND__.self)) else { return false }
        if nt_sidebar_has_focus(ownSidebar) != 0 {
            focus()
        } else {
            nt_sidebar_focus(ownSidebar)
            ownReveal = ownCaretID
            pushOwnSidebar()
        }
        return true
    }

    /// ownSidebarKey moves the keyboard's entry as a TreeView's keys do; reaching a session selects it and keeps the
    /// keyboard here. Enter goes to the terminal, or folds a workspace; Escape goes back to the terminal.
    func ownSidebarKey(_ key: Int32) {
        guard let layout = ownLayout, let ownSidebar else { return }
        let caret = ownCaretIndex
        switch key {
        case VK_RETURN:
            if let caret, layout.entries[caret].isWorkspace, let tag = ownTag(layout.entries[caret].id) {
                ownFold(tag, expanded: !layout.entries[caret].expanded)
            } else {
                focus()
            }
            return
        case VK_F2:
            // Explorer's rename key; the keymap binds none on Windows
            startRename(ownCaretID)
            return
        case VK_ESCAPE:
            showMarks([])
            focus()
            return
        default: break
        }
        let keys: [Int32: SidebarLayout.Key] = [VK_UP: .up, VK_DOWN: .down, VK_HOME: .home, VK_END: .end, VK_PRIOR: .pageUp,
                                                 VK_NEXT: .pageDown, VK_LEFT: .left, VK_RIGHT: .right]
        guard let move = keys[key] else { return }
        switch layout.move(from: caret, move, viewport: nt_sidebar_viewport(ownSidebar)) {
        case .caret(let index): ownMoveCaret(to: index)
        case .fold(let index, let expanded):
            if let tag = ownTag(layout.entries[index].id) { ownFold(tag, expanded: expanded) }
        case .none: break
        }
    }

    /// ownSidebarCharacter is type-ahead: letters typed within a second find the next entry whose name starts with them,
    /// and one letter typed again steps through the entries it starts.
    func ownSidebarCharacter(_ unit: UInt16) {
        guard unit >= 0x20, unit != 0x7F, let scalar = Unicode.Scalar(unit), let layout = ownLayout else { return }
        let now = GetTickCount64()
        if now - ownTypedAt > 1000 { ownTyped = "" }
        ownTypedAt = now
        let letter = String(Character(scalar))
        ownTyped += letter
        let caret = ownCaretIndex
        // a longer prefix may still fit the entry the keyboard is on
        var found = layout.match(ownTyped, after: ownTyped.count > 1 ? caret.map { $0 - 1 } : caret)
        if found == nil, Set(ownTyped.lowercased()).count == 1 {
            found = layout.match(letter, after: caret)
        }
        if let found { ownMoveCaret(to: found) }
    }

    func ownMoveCaret(to index: Int) {
        guard let layout = ownLayout, layout.entries.indices.contains(index) else { return }
        let entry = layout.entries[index]
        ownReveal = entry.id
        if let tag = ownTag(entry.id), tag > 0, Int(tag) <= tagged.count {
            ownCursor = nil
            showMarks([])
            select(tagged[Int(tag) - 1], records: true)
        } else {
            ownCursor = entry.id
        }
        pushOwnSidebar()
    }

    /// ownSidebarDrag answers the drawn sidebar's NT_SIDEBAR_DRAG from the drop planner, and says where to show it.
    func ownSidebarDrag(_ query: inout NtSidebarDrag) -> LRESULT {
        guard let layout = ownLayout else { return 0 }
        switch query.phase {
        case 0:
            ownDragSource = layout.index(atY: query.y).flatMap { ownTag(layout.entries[$0].id) }.flatMap { dragRow($0) == nil ? nil : $0 }
            return ownDragSource == nil ? 0 : 1
        case 1, 2:
            guard let source = ownDragSource, let (index, zone) = layout.drop(atY: query.y), let target = ownTag(layout.entries[index].id),
                  let answer = dropAnswer(from: source, to: target, zone: zone == .before ? 0 : zone == .on ? 1 : 2) else { return 0 }
            if query.phase == 2 {
                ownDragSource = nil
                runDrop(answer.steps)
                return 1
            }
            let entry = layout.entries[index]
            query.line_x = (entry.icon ?? entry.name).x
            switch answer.shown {
            case 2: query.ring = Int32(index)
            case 1: query.line_y = entry.frame.y
            case 3: query.line_y = entry.frame.maxY
            default:
                // after the whole open group: past every entry nested under this one
                let last = layout.entries[(index + 1)...].firstIndex { $0.depth <= entry.depth }.map { $0 - 1 } ?? layout.entries.count - 1
                query.line_y = layout.entries[last].frame.maxY
            }
            return 1
        default:
            ownDragSource = nil
            return 0
        }
    }
}
