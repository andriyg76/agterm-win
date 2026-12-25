import Foundation
import agtermCore

/// NativeSettings is what the native window keeps between launches, in its state directory.
public struct NativeSettings: Codable, Equatable, Sendable {
    public struct Frame: Codable, Equatable, Sendable {
        public var left, top, right, bottom: Int32

        public init(left: Int32, top: Int32, right: Int32, bottom: Int32) {
            self.left = left
            self.top = top
            self.right = right
            self.bottom = bottom
        }

        /// fitted is this rectangle moved, and shrunk when it is larger, to lie inside `area` (a monitor's work area).
        public func fitted(in area: Frame) -> Frame {
            let width = min(right - left, area.right - area.left), height = min(bottom - top, area.bottom - area.top)
            let x = min(max(left, area.left), area.right - width), y = min(max(top, area.top), area.bottom - height)
            return Frame(left: x, top: y, right: x + width, bottom: y + height)
        }
    }

    /// LocalSession is a local session to start again at the next launch: the name it falls back to, the user's own
    /// name, what it ran, and the folder it was last in, where it starts again.
    public struct LocalSession: Codable, Equatable, Sendable {
        public var title: String
        public var customName: String?
        public var commandLine: String
        public var directory: String?
        /// split is the session's second pane, started again in its folder; nil without one.
        public var split: Split?

        public init(title: String, customName: String? = nil, commandLine: String, directory: String? = nil, split: Split? = nil) {
            self.title = title
            self.customName = customName
            self.commandLine = commandLine
            self.directory = directory
            self.split = split
        }
    }

    /// Split is a saved split: its layout, and the folder its pane was last in.
    public struct Split: Codable, Equatable, Sendable {
        public var axis: SplitAxis
        public var ratio: Double
        public var shown: Bool
        public var focused: Bool
        public var directory: String?

        public init(_ split: NativeSplit, directory: String?) {
            axis = split.axis
            ratio = split.ratio
            shown = split.shown
            focused = split.focused
            self.directory = directory
        }

        public var layout: NativeSplit { NativeSplit(axis: axis, ratio: ratio, shown: shown, focused: focused) }
    }

    public var fontPoints: Float = NativeMenu.defaultPoints
    public var appearance = Appearance()
    public var notifications = NotificationSettings()
    public var general = GeneralSettings()
    public var interface = InterfaceSettings()
    public var lastOnboardingStep: Int?
    /// onboardingDone are onboarding steps settled out of ID order, above `lastOnboardingStep` (agtermCore
    /// `OnboardingProgress`); 0.49 builds drop the key.
    public var onboardingDone: [Int]?

    /// onboarding is the saved onboarding progress, nil before the launch that first records it.
    public var onboarding: OnboardingProgress? {
        get { lastOnboardingStep.map { OnboardingProgress(last: $0, done: onboardingDone) } }
        set {
            lastOnboardingStep = newValue?.last
            onboardingDone = newValue?.savedDone
        }
    }
    /// nil preserves updates for existing hook installations predating the welcome.
    public var installAgentHooks: Bool?
    public var agentStatus = AgentStatusSettings()
    public var keyMapping = KeyMappingSettings()
    /// frame is the first window's restored (not maximized) rectangle in screen pixels.
    public var frame: Frame?
    public var maximized = false
    /// placements are every other window's, by window id.
    public var placements: [String: Placement] = [:]
    /// fullscreen is the launch window quitting in full screen, which the next launch enters again over `frame` and `maximized`.
    public var fullscreen = false
    /// localSessions and selectedLocal are what a build before workspaces saved, read once into the local window's tree
    /// (`LocalWindow.load`) and never written.
    public var localSessions: [LocalSession] = []
    /// defaultProfile names the launch profile New Session's shortcut starts; nil is the first.
    public var defaultProfile: String?
    /// remoteDefaultProfiles is New Session's default on each remote with launch profiles, by remote name; a remote
    /// without one starts the profile its server reports as default.
    public var remoteDefaultProfiles: [String: String] = [:]
    public var selectedLocal: Int?
    /// serverLaunch is the choice made for each WSL distribution's agterm-server, by distribution name.
    public var serverLaunch: [String: ServerLaunch] = [:]
    /// sidebarWidthPoints is the stored divider position, the read side of `sidebar.width`.
    public var sidebarWidthPoints: Double = SidebarWidthLimits.defaultPoints
    public var sidebarVisible = true
    public var sidebarTint: Int = 0
    public var noticeBarPosition: NoticeBar.Position = .top
    /// blockedStatusSound is the `StatusSound` name a session going blocked plays with no sound of its own; nil is none.
    public var blockedStatusSound: String?
    public var updates = UpdateSettings()
    /// phoneIdleMinutes is Settings ▸ Phones' inactivity timer, a Mac's `AppSettings.macIdleMinutes`: how long without
    /// keyboard or mouse input this PC counts as away for the phone; nil for none.
    public var phoneIdleMinutes: Int?
    /// pairingSshd is Settings ▸ Phones' Non-standard ssh server, the sshd Add Phone pairs through in place of OpenSSH
    /// Server's (#625, a Mac's `AppSettings.pairingSshd`); nil for the system one.
    public var pairingSshd: PairingSshd?
    /// phonesUseTheme is Settings ▸ Phones' Use this terminal's theme on phones, a Mac's `AppSettings.phonesUseTheme`;
    /// nil is off, where a phone follows its own light or dark mode.
    public var phonesUseTheme: Bool?

    /// effectivePhoneIdleMinutes is the timer, nil for none, which a value outside `MacActivity.idleChoices` resolves to.
    public var effectivePhoneIdleMinutes: Int? {
        guard let phoneIdleMinutes, MacActivity.idleChoices.contains(phoneIdleMinutes) else { return nil }
        return phoneIdleMinutes
    }

    public init() {}

    /// Placement is a window's restored rectangle and whether it was maximized.
    public struct Placement: Codable, Equatable, Sendable {
        public var frame: Frame
        public var maximized: Bool
        public var fullscreen: Bool

        public init(frame: Frame, maximized: Bool, fullscreen: Bool = false) {
            self.frame = frame
            self.maximized = maximized
            self.fullscreen = fullscreen
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            frame = try container.decode(Frame.self, forKey: .frame)
            maximized = try container.decode(Bool.self, forKey: .maximized)
            fullscreen = try container.decodeIfPresent(Bool.self, forKey: .fullscreen) ?? false
        }
    }

    /// placement is where window `id` last was, nil before it ever closed.
    public func placement(_ id: UUID) -> Placement? {
        guard id == LocalWindow.id else { return placements[id.uuidString] }
        return frame.map { Placement(frame: $0, maximized: maximized, fullscreen: fullscreen) }
    }

    public mutating func setPlacement(_ placement: Placement, for id: UUID) {
        guard id == LocalWindow.id else {
            placements[id.uuidString] = placement
            return
        }
        frame = placement.frame
        maximized = placement.maximized
        fullscreen = placement.fullscreen
    }

    /// load reads `url`, falling back to the defaults for a missing or unreadable file, and for a font size out of range.
    public static func load(from url: URL) -> NativeSettings { loadChecked(from: url).settings }

    /// loadChecked is `load` with whether the file gave its restore mode: false for a file that exists but cannot be
    /// read or decoded, or that names a mode this build does not know, whose stand-in default must end no Live shell
    /// (umputun/agterm#1211). A missing file is a first launch, whose default is deliberate.
    public static func loadChecked(from url: URL) -> (settings: NativeSettings, restoreModeKnown: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (NativeSettings(), true) }
        guard let data = try? Data(contentsOf: url), var settings = try? JSONDecoder().decode(NativeSettings.self, from: data) else {
            return (NativeSettings(), false)
        }
        // `RestoreMode` decodes an unknown value to `none`, so only the raw string tells the two apart
        let rawMode = (try? JSONDecoder().decode(RawRestoreMode.self, from: data))?.general?.restoreMode
        let known = rawMode.map { RestoreMode(rawValue: $0) != nil } ?? true
        if !NativeMenu.pointRange.contains(settings.fontPoints) { settings.fontPoints = NativeMenu.defaultPoints }
        if let frame = settings.frame, frame.right <= frame.left || frame.bottom <= frame.top { settings.frame = nil }
        settings.localSessions.removeAll { $0.commandLine.isEmpty }
        if let index = settings.selectedLocal, !settings.localSessions.indices.contains(index) { settings.selectedLocal = nil }
        settings.sidebarWidthPoints = SidebarWidthLimits.clamp(settings.sidebarWidthPoints)
        return (settings, known)
    }

    private struct RawRestoreMode: Decodable {
        struct General: Decodable { let restoreMode: String? }
        let general: General?
    }

    /// backUp copies `url` to `<name>.bak`, or `<name>.bak.N` past one already there, so the recovery from a file
    /// `loadChecked` could not read keeps the original before the first save replaces it (#832).
    public static func backUp(_ url: URL) throws -> URL {
        let manager = FileManager.default
        var copy = URL(fileURLWithPath: url.path + ".bak"), next = 2
        while manager.fileExists(atPath: copy.path) {
            copy = URL(fileURLWithPath: url.path + ".bak.\(next)")
            next += 1
        }
        try manager.copyItem(at: url, to: copy)
        return copy
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).writeAtomically(to: url)
    }

    // decodes a file from an older build, which lacks later fields, with their defaults
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fontPoints = try container.decodeIfPresent(Float.self, forKey: .fontPoints) ?? NativeMenu.defaultPoints
        appearance = try container.decodeIfPresent(Appearance.self, forKey: .appearance) ?? Appearance()
        notifications = try container.decodeIfPresent(NotificationSettings.self, forKey: .notifications) ?? NotificationSettings()
        general = try container.decodeIfPresent(GeneralSettings.self, forKey: .general) ?? GeneralSettings()
        interface = try container.decodeIfPresent(InterfaceSettings.self, forKey: .interface) ?? InterfaceSettings()
        lastOnboardingStep = try container.decodeIfPresent(Int.self, forKey: .lastOnboardingStep)
        onboardingDone = try container.decodeIfPresent([Int].self, forKey: .onboardingDone)
        installAgentHooks = try container.decodeIfPresent(Bool.self, forKey: .installAgentHooks)
        agentStatus = try container.decodeIfPresent(AgentStatusSettings.self, forKey: .agentStatus) ?? AgentStatusSettings()
        keyMapping = try container.decodeIfPresent(KeyMappingSettings.self, forKey: .keyMapping) ?? KeyMappingSettings()
        frame = try container.decodeIfPresent(Frame.self, forKey: .frame)
        maximized = try container.decodeIfPresent(Bool.self, forKey: .maximized) ?? false
        placements = try container.decodeIfPresent([String: Placement].self, forKey: .placements) ?? [:]
        fullscreen = try container.decodeIfPresent(Bool.self, forKey: .fullscreen) ?? false
        localSessions = try container.decodeIfPresent([LocalSession].self, forKey: .localSessions) ?? []
        selectedLocal = try container.decodeIfPresent(Int.self, forKey: .selectedLocal)
        defaultProfile = try container.decodeIfPresent(String.self, forKey: .defaultProfile)
        remoteDefaultProfiles = try container.decodeIfPresent([String: String].self, forKey: .remoteDefaultProfiles) ?? [:]
        serverLaunch = try container.decodeIfPresent([String: ServerLaunch].self, forKey: .serverLaunch) ?? [:]
        sidebarWidthPoints = try container.decodeIfPresent(Double.self, forKey: .sidebarWidthPoints) ?? SidebarWidthLimits.defaultPoints
        sidebarVisible = try container.decodeIfPresent(Bool.self, forKey: .sidebarVisible) ?? true
        sidebarTint = try container.decodeIfPresent(Int.self, forKey: .sidebarTint) ?? 0
        noticeBarPosition = (try? container.decodeIfPresent(NoticeBar.Position.self, forKey: .noticeBarPosition)) ?? .top
        blockedStatusSound = try container.decodeIfPresent(String.self, forKey: .blockedStatusSound)
        updates = try container.decodeIfPresent(UpdateSettings.self, forKey: .updates) ?? UpdateSettings()
        sidebarWidthPoints = SidebarWidthLimits.clamp(sidebarWidthPoints)
        phoneIdleMinutes = try container.decodeIfPresent(Int.self, forKey: .phoneIdleMinutes)
        pairingSshd = try? container.decodeIfPresent(PairingSshd.self, forKey: .pairingSshd)
        phonesUseTheme = (try? container.decodeIfPresent(Bool.self, forKey: .phonesUseTheme)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(fontPoints, forKey: .fontPoints)
        try container.encode(appearance, forKey: .appearance)
        try container.encode(notifications, forKey: .notifications)
        try container.encode(general, forKey: .general)
        try container.encode(interface, forKey: .interface)
        try container.encodeIfPresent(lastOnboardingStep, forKey: .lastOnboardingStep)
        try container.encodeIfPresent(onboardingDone, forKey: .onboardingDone)
        try container.encodeIfPresent(installAgentHooks, forKey: .installAgentHooks)
        try container.encode(agentStatus, forKey: .agentStatus)
        try container.encode(keyMapping, forKey: .keyMapping)
        try container.encodeIfPresent(frame, forKey: .frame)
        try container.encode(maximized, forKey: .maximized)
        if !placements.isEmpty { try container.encode(placements, forKey: .placements) }
        try container.encode(fullscreen, forKey: .fullscreen)
        try container.encodeIfPresent(defaultProfile, forKey: .defaultProfile)
        if !remoteDefaultProfiles.isEmpty { try container.encode(remoteDefaultProfiles, forKey: .remoteDefaultProfiles) }
        try container.encode(serverLaunch, forKey: .serverLaunch)
        try container.encode(sidebarWidthPoints, forKey: .sidebarWidthPoints)
        try container.encode(sidebarVisible, forKey: .sidebarVisible)
        try container.encode(sidebarTint, forKey: .sidebarTint)
        try container.encode(noticeBarPosition, forKey: .noticeBarPosition)
        try container.encodeIfPresent(blockedStatusSound, forKey: .blockedStatusSound)
        try container.encode(updates, forKey: .updates)
        try container.encodeIfPresent(phoneIdleMinutes, forKey: .phoneIdleMinutes)
        try container.encodeIfPresent(pairingSshd, forKey: .pairingSshd)
        try container.encodeIfPresent(phonesUseTheme, forKey: .phonesUseTheme)
    }

    private enum CodingKeys: String, CodingKey {
        case fontPoints, appearance, notifications, general, interface, agentStatus, lastOnboardingStep, onboardingDone, installAgentHooks, keyMapping, frame, maximized, fullscreen, placements,
             localSessions, selectedLocal, defaultProfile, remoteDefaultProfiles,
             serverLaunch, sidebarWidthPoints, sidebarVisible, sidebarTint, noticeBarPosition, blockedStatusSound, updates,
             phoneIdleMinutes, pairingSshd, phonesUseTheme
    }
}
