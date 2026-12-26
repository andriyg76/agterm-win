import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

extension NativeShell {
    func continueOnboarding() {
        guard let progress = NativeApp.settings.onboarding,
              let step = OnboardingStep.next(progress, hooksOn: OnboardingStep.shouldInstallHooks(
                  progress: progress.last, choice: NativeApp.settings.installAgentHooks)) else { return }
        if Self.onboardingSteps.isEmpty {
            Self.onboardingSteps = OnboardingStep.remaining(progress, hooksOn: OnboardingStep.shouldInstallHooks(
                progress: progress.last, choice: NativeApp.settings.installAgentHooks))
        }
        switch step {
        case .look: showLookStep()
        case .places: showPlacesStep()
        case .agents: showWelcome()
        case .system: showSystemStep()
        }
    }

    /// footnote is "Step 2 of 4", counted over the steps this launch's onboarding began with.
    private func footnote(_ step: OnboardingStep) -> String? {
        let steps = Self.onboardingSteps
        guard steps.count > 1, let index = steps.firstIndex(of: step) else { return nil }
        return "Step \(index + 1) of \(steps.count)"
    }

    /// onboardingSteps are the steps left when this launch first continued the onboarding.
    private static var onboardingSteps: [OnboardingStep] = []

    /// settle records `step` answered, or passed over with nothing to ask, before anything it chose runs.
    func settle(_ step: OnboardingStep) {
        NativeApp.settings.onboarding = (NativeApp.settings.onboarding ?? OnboardingProgress(last: 0)).settling(step)
        NativeApp.saveSettings()
    }

    /// showSystemStep offers agterm as Windows' default terminal and as the ssh:// links' handler, with the same
    /// registrations Settings ▸ SSH and Settings ▸ System make, so either is undone there. Nothing is ticked in advance; Not now changes
    /// nothing and still marks the step done.
    private func showSystemStep() {
        let isolated = Keys.isolatedState != nil
        let terminal = DefaultTerminal.state
        let links = SshLinkHandler.state
        let offerTerminal = terminal != .agterm && terminal.canChoose
        let offerLinks = links == .off
        var buttons: [ControlAskButton] = []
        if offerTerminal && offerLinks { buttons.append(ControlAskButton(id: "both", label: "Use agterm for both")) }
        if offerTerminal { buttons.append(ControlAskButton(id: "terminal", label: offerLinks ? "Default terminal only" : "Use as default terminal")) }
        if offerLinks { buttons.append(ControlAskButton(id: "links", label: offerTerminal ? "ssh:// links only" : "Open ssh:// links")) }
        // nothing left to offer (both on, or neither possible here): the step is done without a screen
        guard !buttons.isEmpty else {
            settle(.system)
            continueOnboarding()
            return
        }
        buttons.append(ControlAskButton(id: "skip", label: "Not now"))
        var notes = ["You can change them later in Settings → SSH (ssh:// links) and Settings → System (default terminal)."]
        if offerLinks { notes.insert("Windows may ask once which app opens ssh:// links; pick agterm there.", at: 0) }
        if offerTerminal { notes.insert("Programs started as administrator keep their own console window.", at: 0) }
        var dialog = AppDialog(title: "agterm and Windows",
            message: """
            agterm can open console programs started outside a terminal (a .bat file, cmd from Run) as sessions, \
            and open ssh:// links in a new session running ssh.

            Default terminal: \(SettingsWindow.defaultTerminalText(terminal))
            ssh:// links: \(SettingsWindow.sshLinkStateText(links))

            \(notes.joined(separator: "\n"))
            """, buttons: buttons, defaultID: nil, cancelID: "skip")
        dialog.hasDefault = false
        dialog.footnote = footnote(.system)
        present(dialog) { [weak self] answer in
            guard let self, let choice = answer.buttonID else { return }
            settle(.system)
            var results: [String] = []
            if isolated, choice != "skip" {
                results.append("Nothing is registered in isolated instances.")
            } else if offerTerminal, choice == "both" || choice == "terminal", !DefaultTerminal.register() {
                results.append("agterm could not become the default terminal: \(SettingsWindow.defaultTerminalText(DefaultTerminal.state))")
            }
            if !isolated, offerLinks, choice == "both" || choice == "links" {
                if !SshLinkHandler.register() {
                    results.append("agterm could not register for ssh:// links: \(SettingsWindow.sshLinkStateText(SshLinkHandler.state))")
                } else if case .registered = SshLinkHandler.state {
                    results.append(SettingsWindow.sshLinkStateText(SshLinkHandler.state))
                }
            }
            finishWelcome(results.joined(separator: "\n\n"))
        }
    }

    private func showWelcome() {
        // the look step opens a new profile's onboarding now, so the agents step keeps its own title
        let firstRun = NativeApp.settings.onboarding.map { $0.isNew && !$0.isSettled(.look) } == true
        var dialog = AppDialog(title: firstRun ? FirstRunWelcome.title : "Agent hooks and skill",
            message: """
            Status hooks update agent settings and shell profiles so the sidebar can show agent activity. \
            Codex runs new hooks only once you approve them: type /hooks in Codex.

            The skill copies instructions into agent skills folders so agents can control agterm with agtermctl. Your own same-named skill is preserved.

            You can install either later in Settings → Agent Status.
            """, buttons: [
                ControlAskButton(id: "both", label: "Install both"),
                ControlAskButton(id: "hooks", label: "Hooks only"),
                ControlAskButton(id: "skill", label: "Skill only"),
                ControlAskButton(id: "skip", label: "Skip"),
            ], defaultID: "both", cancelID: "skip")
        dialog.footnote = footnote(.agents)
        present(dialog) { [weak self] answer in
            guard let choice = answer.buttonID else { return }
            let hooks = choice == "both" || choice == "hooks"
            let skill = choice == "both" || choice == "skill"
            // Commit the choice and progress together before running either installer.
            let canInstallHooks = hooks && Keys.isolatedState == nil
            NativeApp.settings.installAgentHooks = canInstallHooks
            self?.settle(.agents)
            let outcome = skill ? installAgentSkill() : nil
            let message = outcome.map { $0.title + "\n" + $0.text } ?? ""
            if canInstallHooks {
                installAgentHooks(version: NativeApp.version) { [weak self] result in
                    self?.finishWelcome(message.isEmpty ? result : result + "\n\n" + message)
                }
            } else if hooks {
                self?.finishWelcome("Agent hooks are unavailable in isolated instances." + (skill ? "\n\n" + message : ""))
            } else {
                self?.finishWelcome(message)
            }
        }
    }

    private func finishWelcome(_ message: String) {
        if message.isEmpty {
            continueOnboarding()
        } else {
            present(.notice(message)) { [weak self] answer in
                if answer.buttonID != nil { self?.continueOnboarding() }
            }
        }
    }

    // MARK: look

    /// showLookStep offers four of Settings ▸ Appearance's choices and the dialog style to a new profile. Each change shows
    /// in every window as Settings' preview does, so `settings` keeps its values, and any save meanwhile writes them, until
    /// Next keeps the look. Skip, the close box or a window closing under it puts the kept look back.
    private func showLookStep() {
        let kept = OnboardingLook(appearance: settings.appearance, points: settings.fontPoints, density: settings.interface.density,
                                  dialog: settings.interface.dialog)
        for shell in NativeApp.shells { shell.showLookSample(true) }
        presentLook(kept: kept, look: kept, themeRow: nil, focus: nil)
    }

    /// presentLook shows the look step with `look`'s values. Another dialog style draws the step again in that style, with
    /// the keyboard on the same row and the window behind still showing the look.
    private func presentLook(kept: OnboardingLook, look start: OnboardingLook, themeRow startRow: String?, focus: String?) {
        let themes = TerminalAppearance.themes.catalog.names
        var look = start
        var dialog = AppDialog(title: "Make it look right",
                               message: "The window behind shows each change.\nFonts, cursor and colors are in Settings → Appearance.",
                               buttons: [ControlAskButton(id: "skip", label: "Skip"), ControlAskButton(id: "next", label: "Next")],
                               defaultID: "next", cancelID: "skip")
        dialog.rows = look.rows(themes: themes)
        dialog.placement = .aside
        dialog.footnote = footnote(.look)
        dialog.focusRow = focus
        // under Follow Windows the window shows the theme row last changed, even the one Windows' mode does not use now
        var themeRow = startRow
        var restyled = false
        var live: LiveDialog?
        live = presentLive(dialog, changed: { row in
            look = look.setting(row, themes: themes)
            if row.id == "dialogs" {
                NativeShell.trialDialogStyle = look.dialog
                restyled = true
                // the card is still in the control's notification: it closes once that returns
                DispatchQueue.main.async { live?.dismiss() }
                return nil
            }
            if row.id == "mode" { themeRow = nil } else if row.id == "theme" || row.id == "darkTheme" { themeRow = row.id }
            for shell in NativeApp.shells { shell.previewLook(look.shown(after: themeRow)) }
            return row.id == "mode" ? look.rows(themes: themes) : nil
        }) { [weak self] answer in
            guard let self else { return }
            if restyled, answer.buttonID == nil {
                presentLook(kept: kept, look: look, themeRow: themeRow, focus: "dialogs")
                return
            }
            NativeShell.trialDialogStyle = nil
            if answer.buttonID == "next" {
                NativeApp.settings.appearance = look.appearance
                if look.points != kept.points { NativeApp.settings.fontPoints = look.points }
                NativeApp.settings.interface.density = look.density
                NativeApp.settings.interface.dialog = look.dialog
            }
            if answer.buttonID != nil { settle(.look) }
            for shell in NativeApp.shells {
                shell.previewDensity = nil
                shell.settingsApplied()
                shell.showLookSample(false)
            }
            if answer.buttonID != nil { continueOnboarding() }
        }
    }

    // MARK: places

    /// showPlacesStep offers agterm-server where the user works, to a new profile or one with no server yet; one with a
    /// server passes it over for good. What it lists is found off the UI thread; nothing is ticked in advance, and a host
    /// is contacted only once ticked and set up.
    private func showPlacesStep(extraHosts: [String] = [], ticked: Set<String> = []) {
        let progress = NativeApp.settings.onboarding ?? OnboardingProgress(last: 0)
        let conf = RemoteCommands.current.conf ?? RemotesConf()
        guard progress.isNew || !OnboardingPlaces.hasServer(knownServers: NativeApp.book.servers + NativeApp.book.closedServers, conf: conf) else {
            settle(.places)
            continueOnboarding()
            return
        }
        DispatchQueue.global().async {
            let found = OnboardingDiscovery.find(conf: conf)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    self?.presentPlaces(found, conf: conf, extraHosts: extraHosts, ticked: ticked)
                }
            }
        }
    }

    private func presentPlaces(_ found: OnboardingDiscovery.Found, conf: RemotesConf, extraHosts: [String], ticked: Set<String>) {
        let hosts = found.sshHosts + extraHosts.filter { !found.sshHosts.contains($0) }
        let places = OnboardingPlaces.places(distributions: found.distributions, running: found.running, serverVersions: found.serverVersions,
                                             docker: found.docker, sshHosts: hosts, conf: conf)
        var dialog = AppDialog(title: "Where do you work?", message: """
            agterm runs sessions on this PC and in the places you tick here, and installs agterm-server where a ticked place \
            lacks it. With agterm-server, sessions keep running when you close agterm, and you can come back to them from \
            another PC.

            Change this later in Session → Remote.
            """, buttons: [ControlAskButton(id: "add", label: "Add another ssh server…"), ControlAskButton(id: "skip", label: "Skip"),
                           ControlAskButton(id: "setup", label: "Set up and continue")], defaultID: "setup", cancelID: "skip")
        func rows(_ places: [OnboardingPlaces.Place], values: [String: Int]) -> [AppDialog.Row] {
            places.map { place in
                AppDialog.Row(id: place.id, kind: .check, label: place.label, detail: place.detail,
                              value: place.kind == .windows ? 1 : values[place.id] ?? (ticked.contains(place.id) ? 1 : 0), enabled: place.enabled)
            }
        }
        dialog.rows = rows(places, values: [:])
        dialog.footnote = footnote(.places)
        // Docker's containers fill in once it answers, so the step never waits on it
        var shown = places
        let live = presentLive(dialog) { [weak self] answer in
            guard let self, let choice = answer.buttonID else { return }
            let picked = shown.filter { $0.enabled && answer.rows[$0.id] == 1 }
            switch choice {
            case "add":
                askForSshHost { host in
                    self.showPlacesStep(extraHosts: extraHosts + (host.map { [$0] } ?? []), ticked: Set(picked.map(\.id) + (host.map { ["ssh:\($0)"] } ?? [])))
                }
            case "setup" where !picked.isEmpty:
                settle(.places)
                setUp(picked)
                continueOnboarding()
            default:
                settle(.places)
                continueOnboarding()
            }
        }
        guard found.docker == .looking else { return }
        DispatchQueue.global().async {
            let docker = OnboardingDiscovery.docker()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    shown = OnboardingPlaces.places(distributions: found.distributions, running: found.running,
                                                    serverVersions: found.serverVersions, docker: docker, sshHosts: hosts, conf: conf)
                    live.resetRows { rows(shown, values: $0) }
                }
            }
        }
    }

    /// askForSshHost asks for one more ssh destination, as `user@host` or a config name; nil when cancelled or blank.
    private func askForSshHost(_ then: @escaping (String?) -> Void) {
        present(.prompt(caption: "Add an ssh server", label: "ssh destination (user@host or a name from your ssh config)", initial: "")) { answer in
            let host = answer.buttonID == "ok" ? answer.text?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            then(host.flatMap { $0.isEmpty || $0.contains(where: \.isWhitespace) ? nil : $0 })
        }
    }

    /// setUp installs agterm-server on each picked place one after another, off the UI thread, while the onboarding goes
    /// on: a record is added to remotes.conf first where none names the place, and one place failing never stops the
    /// rest. One notice then says how each went.
    private func setUp(_ places: [OnboardingPlaces.Place]) {
        guard Keys.isolatedState == nil else {
            present(.notice("Nothing is installed in isolated instances."))
            return
        }
        let configDirectory = Keys.configDirectory
        let ctl = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()
            .appendingPathComponent("agtermctl.exe").path
        log("onboarding: setting up \(places.map(\.id))")
        DispatchQueue.global().async {
            let lines = places.map { OnboardingSetUp.install($0, configDirectory: configDirectory, agtermctl: ctl) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    for shell in NativeApp.shells { shell.rebuild() }
                    self?.present(.notice("agterm-server setup\n\n" + lines.joined(separator: "\n")))
                }
            }
        }
    }
}
