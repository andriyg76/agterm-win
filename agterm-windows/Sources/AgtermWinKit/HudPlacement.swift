import agtermCore

/// HudPlacement is where a HUD panel sits in its session's area, as macOS's `OverlayPanelStyle.panelFrame` places it.
public enum HudPlacement {
    /// metrics are the HUD's own cell grid in pixels over `area`: the session terminal's cells scaled by the spec's font size.
    public static func metrics(cellWidth: Double, cellHeight: Double, padding: Double, area: NativeOverlay.Rect,
                               terminalPoints: Double, spec: HudSpec) -> PaneMetrics {
        let scale = (spec.fontSize ?? terminalPoints) / max(terminalPoints, 1)
        return PaneMetrics(cellWidth: cellWidth * scale, cellHeight: cellHeight * scale, paneWidth: Double(area.width),
                           paneHeight: Double(area.height), paddingWidth: padding, paddingHeight: padding)
    }

    /// rect is the panel inside `area`: its width a share of the area, its height the measured rows, moved off center
    /// toward the anchor, which keeps `HudPosition.edgeMarginPercent` of the area clear unless the panel is sticky.
    public static func rect(for spec: HudSpec, size: HudPanelSize, in area: NativeOverlay.Rect) -> NativeOverlay.Rect {
        let areaWidth = Double(area.width), areaHeight = Double(area.height)
        let width = areaWidth * Double(size.widthPercent) / 100
        let height = size.heightPoints ?? areaHeight * Double(size.heightPercent) / 100
        let margin = spec.sticky ? 0 : Double(HudPosition.edgeMarginPercent) / 100
        func offset(_ extent: Double, _ panel: Double, _ band: HudPosition.Band) -> Double {
            let free = max(0, extent * ((1 - panel / max(extent, 1)) / 2 - margin))
            switch band {
            case .leading: return -free
            case .middle: return 0
            case .trailing: return free
            }
        }
        let centerX = Double(area.x) + areaWidth / 2 + offset(areaWidth, width, spec.position.horizontalBand)
        let centerY = Double(area.y) + areaHeight / 2 + offset(areaHeight, height, spec.position.verticalBand)
        return NativeOverlay.Rect(x: Int32((centerX - width / 2).rounded()), y: Int32((centerY - height / 2).rounded()),
                                  width: Int32(width.rounded()), height: Int32(height.rounded()))
    }
}
