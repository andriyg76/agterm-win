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
        let points = Double(sidebarWidth) * 96 / Double(max(dpi, 1)) - Double(GetSystemMetricsForDpi(SM_CXVSCROLL, 96))
        let metrics = SidebarLayout.Metrics(fontSize: ownFontSize, density: settings.interface.density, width: max(points, 40),
                                            icons: !(hidden.contains(.workspaceIcons) && hidden.contains(.sessionIcons)),
                                            chevrons: !hidden.contains(.workspaceChevrons))
        let anchor = ownLayout?.anchor(at: nt_sidebar_offset(ownSidebar))
        let layout = SidebarLayout(roots.map { node($0.item) }, metrics: metrics, measure: NativeSidebarMeasure.shared)
        ownLayout = layout
        let offset = layout.offset(for: anchor, fallback: nt_sidebar_offset(ownSidebar), viewport: nt_sidebar_viewport(ownSidebar))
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
            if entry.id == selected { flags |= Int32(NT_SIDEBAR_SELECTED) }
            if marks.contains(entry.id) { flags |= Int32(NT_SIDEBAR_MARKED) }
            if content?.ended == true { flags |= Int32(NT_SIDEBAR_ENDED) }
            if entry.expanded { flags |= Int32(NT_SIDEBAR_EXPANDED) }
            if content?.blink == true { flags |= Int32(NT_SIDEBAR_BLINK) }
            keep.append(Array(entry.title.utf16) + [0])
            keep.append(content?.info?.text ?? [0])
            keep.append(content?.glyph.map { Array($0.utf16) + [0] } ?? [0])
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
            value.run_count = Int32((content?.info?.runs.count ?? 0) / 4)
            value.icon_code = content?.icon ?? 0
            value.icon_style = content?.iconStyle ?? 0
            value.glyph_rgb = content?.rgb ?? 0
            value.tint_light = content?.tintLight ?? 0
            value.tint_dark = content?.tintDark ?? 0
            value.tint_parts = content?.tintParts ?? 0
            value.progress_state = content?.progressState ?? 0
            value.progress_percent = Int32(content?.progress?.progress.percent ?? -1)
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
            entries[index].title = UnsafePointer(pointers[index * 3])
            entries[index].info_text = UnsafePointer(pointers[index * 3 + 1])
            entries[index].glyph_text = UnsafePointer(pointers[index * 3 + 2])
            entries[index].runs = runPointers[index].map { UnsafePointer($0) }
        }
        nt_sidebar_set(ownSidebar, entries, Int32(entries.count), layout.contentHeight, metrics.fontSize, max(9, metrics.fontSize - 1.5), offset)
    }

    /// ownSidebarClick does what a click on the drawn sidebar asks: a chevron folds, a session is selected.
    func ownSidebarClick(_ point: NtSidebarPoint) {
        guard let layout = ownLayout, let hit = layout.hit(x: point.x, y: point.y) else { return }
        let entry = layout.entries[hit.index]
        guard let tag = ownTag(entry.id) else { return }
        if hit.part == .chevron || (point.kind == 2 && entry.hasChildren) || (point.kind == 1 && entry.isWorkspace && entry.hasChildren) {
            folded(tag, expanded: !entry.expanded)
            return
        }
        if point.kind == 1, tag > 0 { userSelected(tag) }
    }

    private func ownTag(_ id: Foundation.UUID) -> Int64? {
        guard let rows = renderedRows, let index = rows.firstIndex(where: { $0.shape.id == id }), rowTags.indices.contains(index) else { return nil }
        return rowTags[index]
    }
}
