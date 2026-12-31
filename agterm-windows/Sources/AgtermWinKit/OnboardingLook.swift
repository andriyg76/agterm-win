import Foundation
import agtermCore

/// OnboardingLook is the onboarding's "Make it look right" step: four of Settings ▸ Appearance's choices and Settings ▸
/// Interface's dialog style as dialog rows. The window shows each change as a preview, the way Settings' own does, and the
/// step itself is drawn in the style tried, so `settings` keeps its values until Next.
public struct OnboardingLook: Equatable, Sendable {
    public enum Mode: Int, CaseIterable, Sendable { case followWindows, alwaysDark, oneTheme }

    public enum Size: Int, CaseIterable, Sendable {
        case smaller, normal, larger

        public var points: Float {
            switch self {
            case .smaller: NativeMenu.defaultPoints - 1
            case .normal: NativeMenu.defaultPoints
            case .larger: NativeMenu.defaultPoints + 2
            }
        }
    }

    public var appearance: Appearance
    public var points: Float
    public var density: SidebarDensity
    public var dialog: DialogStyle

    public init(appearance: Appearance, points: Float, density: SidebarDensity, dialog: DialogStyle = .classic) {
        self.appearance = appearance
        self.points = points
        self.density = density
        self.dialog = dialog
    }

    /// mode is One theme while the appearance follows neither Windows nor dark, as a new profile's does.
    public var mode: Mode {
        appearance.alwaysDark ? .alwaysDark : appearance.followsSystem ? .followWindows : .oneTheme
    }

    public var size: Size? { Size.allCases.first { $0.points == points } }

    public static var modeLabels: [String] { [L10n.t("onboarding.look.followWindows"), L10n.t("onboarding.look.alwaysDark"), L10n.t("onboarding.look.oneTheme")] }
    public static var sizeLabels: [String] { [L10n.t("onboarding.look.smaller"), L10n.t("onboarding.look.normalSize"), L10n.t("onboarding.look.larger")] }
    public static var densityLabels: [String] { [L10n.t("onboarding.look.compact"), L10n.t("onboarding.look.normalSidebar")] }
    public static var dialogLabels: [String] { [L10n.t("onboarding.look.classic"), L10n.t("onboarding.look.terminal")] }
    public static var defaultTheme: String { L10n.t("onboarding.look.defaultTheme") }

    /// rows are the step's rows for this look; `themes` are the theme catalog's names, after the built-in colors. Follow
    /// Windows shows a Light theme and a Dark theme row; the other modes show one Theme row, the one they use, and keep the
    /// second row's place hidden, so switching the mode never resizes the dialog.
    public func rows(themes: [String]) -> [AppDialog.Row] {
        let options = [Self.defaultTheme] + themes
        func index(_ name: String?) -> Int { name.flatMap { themes.firstIndex(of: $0) }.map { $0 + 1 } ?? 0 }
        let follows = mode == .followWindows
        return [
            AppDialog.Row(id: "mode", kind: .segments, label: L10n.t("onboarding.look.mode"), options: Self.modeLabels, value: mode.rawValue),
            AppDialog.Row(id: "theme", kind: .list, label: follows ? L10n.t("onboarding.look.lightTheme") : L10n.t("onboarding.look.theme"), options: options,
                          value: index(mode == .alwaysDark ? appearance.darkTheme : appearance.theme)),
            AppDialog.Row(id: "darkTheme", kind: .list, label: L10n.t("onboarding.look.darkTheme"), options: options, value: index(appearance.darkTheme),
                          hidden: !follows),
            AppDialog.Row(id: "size", kind: .segments, label: L10n.t("onboarding.look.textSize"), options: Self.sizeLabels, value: size?.rawValue ?? -1),
            AppDialog.Row(id: "sidebar", kind: .segments, label: L10n.t("onboarding.look.sidebar"), options: Self.densityLabels,
                          value: density == .compact ? 0 : 1),
            AppDialog.Row(id: "dialogs", kind: .segments, label: L10n.t("onboarding.look.dialogs"), options: Self.dialogLabels, value: dialog == .terminal ? 1 : 0),
        ]
    }

    /// setting is this look with `row` at its new value. The Theme row is the light theme, or the dark one under Always dark;
    /// switching the mode keeps both.
    public func setting(_ row: AppDialog.Row, themes: [String]) -> Self {
        var next = self
        switch row.id {
        case "mode":
            guard let mode = Mode(rawValue: row.value) else { break }
            next.appearance.followsSystem = mode == .followWindows
            next.appearance.alwaysDark = mode == .alwaysDark
        case "theme":
            let name = row.value > 0 && row.value <= themes.count ? themes[row.value - 1] : nil
            if mode == .alwaysDark { next.appearance.darkTheme = name } else { next.appearance.theme = name }
        case "darkTheme":
            next.appearance.darkTheme = row.value > 0 && row.value <= themes.count ? themes[row.value - 1] : nil
        case "size":
            if let size = Size(rawValue: row.value) { next.points = size.points }
        case "sidebar":
            next.density = row.value == 0 ? .compact : .standard
        case "dialogs":
            next.dialog = row.value == 1 ? .terminal : .classic
        default: break
        }
        return next
    }

    /// shown is what the window shows while `row` was the last one changed: under Follow Windows, the theme just picked
    /// even when Windows' mode would show the other one.
    public func shown(after row: String?) -> Self {
        guard mode == .followWindows, let row, row == "theme" || row == "darkTheme" else { return self }
        var shown = self
        shown.appearance.followsSystem = false
        shown.appearance.alwaysDark = row == "darkTheme"
        return shown
    }
}
