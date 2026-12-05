import agtermCore

/// WindowFrames is `window.resize`/`window.move` and `window.list`'s `geometry` over Win32 pixel rectangles: points are
/// DIPs on the window's monitor, `x`/`y` its top-left from that monitor's top-left, as a Mac measures from its screen's.
/// The clamps are agtermCore's `WindowGeometry`, the Mac's own.
public enum WindowFrames {
    public struct Rect: Equatable, Sendable {
        public var left, top, right, bottom: Int

        public init(left: Int, top: Int, right: Int, bottom: Int) {
            self.left = left
            self.top = top
            self.right = right
            self.bottom = bottom
        }

        var width: Int { right - left }
        var height: Int { bottom - top }
    }

    /// Monitor is a display in `window.move --display` order: its whole rectangle, the work area outside the taskbar,
    /// and its DPI over 96.
    public struct Monitor: Equatable, Sendable {
        public let frame: Rect
        public let work: Rect
        public let scale: Double

        public init(frame: Rect, work: Rect, scale: Double) {
            self.frame = frame
            self.work = work
            self.scale = scale
        }
    }

    /// display is the monitor `window` overlaps most, nil when it is on none.
    public static func display(of window: Rect, among monitors: [Monitor]) -> Int? {
        WindowGeometry.bestDisplayIndex(for: geometryRect(window), among: monitors.map { geometryRect($0.frame) })
    }

    public static func frame(_ window: Rect, display: Int, monitor: Monitor) -> ControlWindowFrame {
        ControlWindowFrame(x: points(window.left - monitor.frame.left, monitor), y: points(window.top - monitor.frame.top, monitor),
                           width: points(window.width, monitor), height: points(window.height, monitor), display: display)
    }

    /// resized keeps the top-left and clamps the size into the minimum and the monitor's work area, as a Mac clamps
    /// into its screen's visible frame.
    public static func resized(_ window: Rect, width: Int, height: Int, minimum: WindowGeometry.Size, monitor: Monitor) -> Rect {
        let work = WindowGeometry.Size(width: Double(monitor.work.width) / monitor.scale, height: Double(monitor.work.height) / monitor.scale)
        let size = WindowGeometry.clampSize(WindowGeometry.Size(width: Double(width), height: Double(height)), min: minimum, max: work)
        return Rect(left: window.left, top: window.top, right: window.left + pixels(size.width, monitor),
                    bottom: window.top + pixels(size.height, monitor))
    }

    /// moved puts the top-left at `x`, `y` points from the monitor's top-left, keeping a grabbable strip on it.
    public static func moved(_ window: Rect, x: Int, y: Int, monitor: Monitor) -> Rect {
        let size = WindowGeometry.Size(width: Double(window.width) / monitor.scale, height: Double(window.height) / monitor.scale)
        let display = WindowGeometry.Rect(origin: .init(x: 0, y: 0), size: .init(width: Double(monitor.frame.width) / monitor.scale,
                                                                                  height: Double(monitor.frame.height) / monitor.scale))
        let origin = WindowGeometry.clampOrigin(.init(x: Double(x), y: Double(y)), windowSize: size, displayFrame: display)
        let left = monitor.frame.left + pixels(origin.x, monitor), top = monitor.frame.top + pixels(origin.y, monitor)
        return Rect(left: left, top: top, right: left + window.width, bottom: top + window.height)
    }

    private static func points(_ pixels: Int, _ monitor: Monitor) -> Int { Int((Double(pixels) / monitor.scale).rounded()) }

    private static func pixels(_ points: Double, _ monitor: Monitor) -> Int { Int((points * monitor.scale).rounded()) }

    private static func geometryRect(_ rect: Rect) -> WindowGeometry.Rect {
        WindowGeometry.Rect(origin: .init(x: Double(rect.left), y: Double(rect.top)),
                            size: .init(width: Double(rect.width), height: Double(rect.height)))
    }
}
