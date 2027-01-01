import Foundation
import AgtermWinKit
import NativeShim
import WinSDK
import agtermCore

extension NativeShell {
    static let dividerSlop: Int32 = 4

    /// chromePalette colors menus, the sidebar, cards and palettes from the selected theme, or High Contrast's colors.
    var chromePalette: ChromePalette {
        if let system = TerminalAppearance.systemColors { return ChromePalette.system(system) }
        return ChromePalette.recompute(theme: TerminalAppearance.selected, sidebarTint: settings.sidebarTint, sidebarShift: TerminalAppearance.sidebarShift)
    }

    /// framePalette colors the title bar, the window frame and the sidebar footer from the terminal's theme, which
    /// Always dark terminal and title bar keeps dark.
    var framePalette: ChromePalette {
        if let system = TerminalAppearance.systemColors { return ChromePalette.system(system) }
        return ChromePalette.recompute(theme: NativeTerminal.theme, sidebarTint: settings.sidebarTint, sidebarShift: TerminalAppearance.sidebarShift)
    }

    /// pageStripColors color a page overlay's strip over the terminal it covers, as `framePalette` colors the frame.
    var pageStripColors: PageStrip.Colors {
        let palette = framePalette
        let terminal = TerminalAppearance.systemColors == nil
            ? NativeTerminal.theme?.background ?? ChromePalette.defaultBackground : palette.palBg
        return PageStrip.colors(palette, terminal: terminal)
    }

    /// pageStrip is what `page`'s strip shows, Hide following the title bar's overlays button as on macOS.
    func pageStrip(_ page: HtmlOverlay) -> PageStrip.Content? {
        PageStrip.content(page, hideShown: !settings.interface.hidden.contains(.overlayToggle))
    }

    /// pageTheme is what session `id`'s page wears: the terminal's theme under the overlay's own background, and the
    /// sidebar's color as the sidebar draws it, as a Mac's.
    func pageTheme(_ id: Foundation.UUID, store: AppStore) -> HtmlOverlayTheme {
        PageTheme.theme(NativeTerminal.theme, overlayBackground: store.session(withID: id)?.overlayBackgroundColor,
                        sidebar: chromePalette.sbBg)
    }

    /// rethemePages gives every open page the current theme and shows a themed page's document again, as a Mac's
    /// HtmlOverlayRegistry.refreshThemes does. A review page wears it in place, keeping an open editor and its text.
    private func rethemePages() {
        for session in locals {
            if let frame = session.pageFrame, let review = reviewBridge(session.id) {
                rethemeReview(review, frame: frame, theme: pageTheme(session.id, store: localStore))
                continue
            }
            guard let frame = session.pageFrame, frame.applyTheme(pageTheme(session.id, store: localStore)) else { continue }
            if let text = session.textPage { text.load(fresh: false) } else if let page = session.pageOverlay?.page {
                reshowPage(frame, page, store: localStore)
            }
        }
        for (id, slot) in serverPageOverlays {
            if let review = reviewBridge(id), let store = server(of: id)?.remote.store {
                rethemeReview(review, frame: slot.frame, theme: pageTheme(id, store: store))
                continue
            }
            guard let store = server(of: id)?.remote.store, slot.frame.applyTheme(pageTheme(id, store: store)) else { continue }
            if let text = slot.textPage {
                text.load(fresh: false)
            } else if slot.page.replicaOf != nil {
                _ = reloadServerPage(id)
            } else {
                reshowPage(slot.frame, slot.page, store: store)
            }
        }
    }

    private func rethemeReview(_ review: ReviewWebBridge, frame: PageOverlayFrame, theme: HtmlOverlayTheme) {
        frame.applyTheme(theme)
        review.wear(theme)
    }

    // a served file page reloads in place; a generated document has no address and is built again
    private func reshowPage(_ frame: PageOverlayFrame, _ page: HtmlOverlay, store: AppStore) {
        if frame.address() != nil, case .file = page.source { frame.reload() } else { loadPageSource(frame, page, store: store) }
    }

    func applyChrome() {
        let colors = chromePalette, frame = framePalette
        colors.applyToShim()
        frame.applyToShim(frame: true)
        nt_set_app_dark(colors.isDark ? 1 : 0)
        for top in [window, quick?.window] { if let top { nt_dark_title_bar(UnsafeMutableRawPointer(top), frame.isDark ? 1 : 0) } }
        if let ownSidebar { nt_sidebar_apply_colors(ownSidebar) }
        if let palette { nt_palette_apply_chrome(palette) }
        SettingsWindow.current?.applyChrome()
        noticeWindow?.invalidate()
        rethemePages()
        sidebarPanelChromeChanged()
        placeOverlays()   // the page strips take the new theme
        refreshClientBrushes(colors)
        invalidateTitleBar()
        invalidateSidebarFooter()
        if let window { InvalidateRect(window, nil, false) }
    }

    private func refreshClientBrushes(_ palette: ChromePalette) {
        DeleteObject(darkBrush)
        darkBrush = CreateSolidBrush(ChromePalette.colorref(palette.clientBg))
        DeleteObject(highlightBrush)
        highlightBrush = CreateSolidBrush(ChromePalette.colorref(palette.palSel))
    }

    /// sidebarWidth is the tree column in client pixels at the current DPI.
    var sidebarWidth: Int32 {
        sidebarShown ? scaled(Int32(settings.sidebarWidthPoints.rounded())) : 0
    }

    /// sidebarShown is whether the tree is on screen: a zoom and the dashboard take the window without it.
    var sidebarShown: Bool { sidebarVisible && !zoomed && dashboard == nil }

    /// sidebarVisible is Show or Hide Sidebar, which Settings ▸ Interface ▸ Active window only turns off in every window
    /// but the frontmost while several are open (agtermCore `InactiveWindowSidebar`).
    var sidebarVisible: Bool {
        InactiveWindowSidebar.shows(visible: settings.sidebarVisible, activeOnly: settings.interface.activeWindowOnly,
                                    frontmost: NativeApp.active.map { $0 === self } ?? true, openWindows: NativeApp.shells.count)
    }

    var fullscreen: Bool { beforeFullscreen != nil }

    /// setFullscreen covers the window's monitor with the client alone, as Windows Terminal's F11 does; leaving puts back
    /// the style and placement it had, a maximized window included.
    func setFullscreen(_ on: Bool) {
        guard on != fullscreen, let window else { return }
        if on {
            var placement = WINDOWPLACEMENT()
            placement.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
            var monitor = MONITORINFO()
            monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
            guard GetWindowPlacement(window, &placement),
                  GetMonitorInfoW(MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor) else { return }
            let style = GetWindowLongPtrW(window, GWL_STYLE)
            beforeFullscreen = (style, placement)
            SetWindowLongPtrW(window, GWL_STYLE, style & ~LONG_PTR(WS_CAPTION | WS_THICKFRAME))
            let area = monitor.rcMonitor
            // nil is HWND_TOP, which Swift does not import
            SetWindowPos(window, nil, area.left, area.top, area.right - area.left, area.bottom - area.top,
                         UINT(SWP_NOOWNERZORDER | SWP_FRAMECHANGED))
        } else if let saved = beforeFullscreen {
            beforeFullscreen = nil
            var placement = saved.placement
            SetWindowLongPtrW(window, GWL_STYLE, saved.style)
            SetWindowPlacement(window, &placement)
            SetWindowPos(window, nil, 0, 0, 0, 0, UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED))
        }
        layout()
        invalidateTitleBar()
    }

    /// setSidebarVisible shows or hides the sidebar; a hidden sidebar keeps no keyboard focus, which goes to the terminal.
    func setSidebarVisible(_ visible: Bool) {
        let focused = !visible && ownSidebar.map { nt_sidebar_has_focus($0) != 0 } == true
        settings.sidebarVisible = visible
        saveSettings()
        layout()
        if focused { focus() }
    }

    func setSidebarWidth(points: Double) {
        settings.sidebarWidthPoints = AppStore.clampSidebarWidth(points)
        saveSettings()
        layout()
        invalidateTitleBar()
    }

    var sidebarWidthPoints: Double { settings.sidebarWidthPoints }

    var flaggedLayout: FlaggedViewLayout { settings.general.flaggedLayout }

    func setFlaggedLayout(_ layout: FlaggedViewLayout) {
        guard layout != flaggedLayout else { return }
        settings.general.flaggedViewLayout = layout == .flat ? nil : layout.rawValue
        saveSettings()
        rebuild()
    }

    func onSidebarDivider(x: Int32) -> Bool {
        guard sidebarShown else { return false }
        let edge = sidebarWidth
        let slop = scaled(Self.dividerSlop)
        return x >= edge - slop && x <= edge + slop
    }

    func sidebarResizeDrag(x: Int32) {
        let points = Double(x) * 96 / Double(dpi)
        setSidebarWidth(points: points)
    }
}
