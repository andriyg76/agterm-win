import AgtermWinKit
import Foundation
import NativeShim
import WinSDK

/// Settings ▸ SSH: `ssh://` links (#909), agterm as their handler, where their ssh runs, the OpenSSH Client and the
/// Windows SSH agent, with links to the guide; and Settings ▸ System: how agterm fits into Windows, agterm as its default
/// terminal (#908). Windows-only tabs; macOS has no equivalent.
extension SettingsWindow {
    /// sshRunners are the Run ssh in rows: Windows, each WSL distribution, each remote of remotes.conf, then a Docker
    /// container named in the field, last.
    var sshRunners: [SshRunner] {
        [.windows] + original.wslDistributions.map(SshRunner.wsl) + original.sshRemotes.map(SshRunner.remote) + [.docker("")]
    }

    func addSsh() {
        let general = original.general
        addCaption("ssh:// links", 28, 48, 464)
        let packaged = SshLinkHandler.state == .packaged
        let links = add("BUTTON", "Open ssh:// links in agterm", Self.toggle, 28, 72, 464, 22, id: Control.sshLinks.rawValue)
        check(links, packaged || original.sshLinks)
        if packaged { EnableWindow(links, false) }
        add("STATIC", Self.sshLinkStateText(SshLinkHandler.state), Int32(SS_NOPREFIX), 28, 98, 340, 36, id: Control.sshLinkState.rawValue)
        add("BUTTON", "Default Apps…", Self.push, 380, 100, 112, 26, id: Control.sshDefaultApps.rawValue)

        add("STATIC", "Run ssh in", 0, 28, 144, 240, 18)
        let runner = general.sshRunner
        let selected: Int = switch runner {
        case .windows: 0
        case .wsl, .remote: sshRunners.firstIndex(of: runner) ?? 0
        case .docker: sshRunners.count - 1
        }
        let combo = add("COMBOBOX", "", Self.dropList, 28, 164, 240, 200, id: Control.sshRunIn.rawValue)
        fill(combo, sshRunners.map { if case .docker = $0 { "Docker container" } else { $0.label } }, selected: selected)
        let container: String = if case .docker(let name) = runner { name } else { "" }
        let field = add("EDIT", container, Int32(ES_AUTOHSCROLL) | Self.tabStop, 280, 164, 212, 24, id: Control.sshContainer.rawValue,
                        exStyle: Int32(WS_EX_CLIENTEDGE))
        // the container field shows only for Docker, the one runner that needs a name typed
        ShowWindow(field, selected == sshRunners.count - 1 ? SW_SHOW : SW_HIDE)
        add("STATIC", "", Int32(SS_NOPREFIX), 28, 198, 340, 36, id: Control.sshClientState.rawValue)
        add("BUTTON", "Install OpenSSH…", Self.push, 380, 200, 112, 26, id: Control.sshInstallClient.rawValue)
        add("BUTTON", "How to install ssh", Self.push, 380, 230, 112, 26, id: Control.sshInstallGuide.rawValue)

        addCaption("Windows SSH agent", 28, 272, 464)
        check(add("BUTTON", "Offer to turn it on and add my key when a link opens", Self.toggle, 28, 296, 464, 22,
                  id: Control.sshAgentOffers.rawValue), general.offersSshAgent)
        add("STATIC", "", Int32(SS_NOPREFIX), 28, 322, 340, 36, id: Control.sshAgentState.rawValue)
        add("BUTTON", "Turn On Agent…", Self.push, 380, 324, 112, 26, id: Control.sshEnableAgent.rawValue)
        add("BUTTON", "Which agent?", Self.push, 380, 354, 112, 26, id: Control.sshAgentGuide.rawValue)
        // true in every state, also when Windows' own agent is not installed
        add("STATIC", "1Password, Bitwarden, KeePassXC, Pageant or Gpg4win can be the SSH agent instead.", Int32(SS_NOPREFIX),
            28, 366, 340, 54)
        refreshSshState()
    }

    func addSystem() {
        addCaption("Default terminal", 28, 48, 464)
        let state = DefaultTerminal.state
        let terminal = add("BUTTON", "Open console programs in agterm (Windows' default terminal)", Self.toggle, 28, 72, 464, 22,
                           id: Control.defaultTerminal.rawValue)
        check(terminal, original.defaultTerminal)
        if !state.canChoose { EnableWindow(terminal, false) }
        add("STATIC", Self.defaultTerminalText(state), Int32(SS_NOPREFIX), 28, 98, 312, 52, id: Control.defaultTerminalState.rawValue)
        // wider than the other buttons, so its label keeps a margin; the right edge lines up with theirs
        add("BUTTON", "Windows Settings…", Self.push, 352, 100, 140, 26, id: Control.defaultTerminalSettings.rawValue)

        addCaption("Web pages opened by agents and scripts", 28, 166, 464)
        let pages = add("COMBOBOX", "", Self.dropList, 28, 190, 312, 200, id: Control.webPages.rawValue)
        fill(pages, Self.webPageChoices, selected: original.general.webPagesShared == true ? 1 : 0)
        add("BUTTON", "Clear Saved Data", Self.push, 352, 189, 140, 26, id: Control.webPagesClear.rawValue)
        add("STATIC", Self.webPagesText(shared: original.general.webPagesShared == true), Int32(SS_NOPREFIX), 28, 220, 464, 18,
            id: Control.webPagesState.rawValue)

        addCaption("Agents in local WSL sessions", 28, 262, 464)
        check(add("BUTTON", "Report their status to this agterm", Self.toggle, 28, 286, 464, 22, id: Control.wslAgentTarget.rawValue),
              original.general.wslAgentTarget == true)
        add("STATIC", "Slows each agent tool call by about 0.15 to 0.3 s. When off, agents report to agterm-server in WSL, if it is "
            + "installed. Applies to new sessions and panes.", Int32(SS_NOPREFIX), 28, 312, 464, 54)
    }

    static let webPageChoices = ["Separate for each page, nothing kept (default)", "Shared data for all pages (faster)"]
    static func webPagesText(shared: Bool) -> String {
        shared ? "All pages share one browser with your saved sign-ins and site data." : "Links you click always use your saved sign-ins."
    }
    /// clearWebData empties the saved sign-ins (`browser.clear`); nil or the refusal to show.
    static var clearWebData: (@MainActor () async -> String?)?

    static func defaultTerminalText(_ state: DefaultTerminal.State) -> String {
        switch state {
        case .agterm: "A console program started outside a terminal opens as a session in agterm."
        case .windows: "Console programs open in Windows' console window."
        case .other: "Console programs open in another terminal, such as Windows Terminal."
        case .missing: "This copy has no OpenConsole.exe beside agterm.exe, which the default terminal needs."
        case .packaged: "The Store copy cannot be the default terminal yet; use the installer or the portable copy."
        case .unsupported: "Windows 10 opens console programs in its own window; Windows 11 can open them in agterm."
        }
    }

    /// showSshContainer shows Run ssh in's container field only while SSH is up with Docker container picked.
    func showSshContainer() {
        guard let field = item(.sshContainer), let combo = item(.sshRunIn) else { return }
        ShowWindow(field, IsWindowVisible(combo) && row(.sshRunIn) == sshRunners.count - 1 ? SW_SHOW : SW_HIDE)
    }

    static func sshLinkStateText(_ state: SshLinkHandler.State) -> String {
        switch state {
        case .agterm: "Windows opens ssh:// links in agterm."
        case .registered(let other): "Windows opens ssh:// links with \(other). Choose agterm in Default Apps."
        case .off: "Windows does not open ssh:// links in agterm."
        case .packaged: "The agterm package registers ssh:// links; choose agterm for them in Default Apps."
        }
    }

    /// refreshSshState reads the OpenSSH Client and the agent again, after an install or a turn-on.
    func refreshSshState() {
        Task { @MainActor [weak self] in
            let (ssh, agent) = await Task.detached(priority: .userInitiated) { () -> (String?, SshProbe.Agent?) in
                let ssh = SshProbe.windowsSsh()
                // the agent apart from the client: another program may serve its pipe without Windows' OpenSSH
                return (ssh, SshProbe.agent(ssh: ssh))
            }.value
            self?.showSshState(ssh: ssh, agent: agent)
        }
    }

    private func showSshState(ssh: String?, agent: SshProbe.Agent?) {
        let client = ssh.map { "OpenSSH Client: \($0)" } ?? "Windows' OpenSSH Client is not installed."
        SetWindowTextW(item(.sshClientState), Array(client.utf16) + [0])
        EnableWindow(item(.sshInstallClient), ssh == nil ? true : false)
        let text = switch agent {
        case nil, .notInstalled?: "The Windows SSH agent is not installed; it comes with the OpenSSH Client."
        case .stopped?: "The Windows SSH agent is turned off."
        case .empty(let hasKey)?: hasKey ? "An SSH agent is running and holds no key yet." : "An SSH agent is running; you have no key yet."
        case .ready?: "An SSH agent is running."
        }
        SetWindowTextW(item(.sshAgentState), Array(text.utf16) + [0])
        EnableWindow(item(.sshEnableAgent), agent == .stopped ? true : false)
        // nothing to offer without an agent; the switch keeps its saved value (systemGeneral) until one is there
        let present = agent != nil && agent != .notInstalled
        if !present { check(item(.sshAgentOffers), original.general.offersSshAgent) }
        EnableWindow(item(.sshAgentOffers), present ? true : false)
    }

    /// systemGeneral puts the section's choices into `general`.
    func systemGeneral(_ general: inout GeneralSettings) {
        let runRow = row(.sshRunIn)
        var runner = sshRunners.indices.contains(runRow) ? sshRunners[runRow] : .windows
        if case .docker = runner {
            let name = text(.sshContainer).trimmingCharacters(in: .whitespaces)
            runner = SshRunner.isName(name) ? .docker(name) : .windows
        }
        general.sshRunIn = runner.stored
        // a disabled switch (no agent on this PC) keeps what was saved
        let offers = IsWindowEnabled(item(.sshAgentOffers)) ? checked(.sshAgentOffers) : original.general.offersSshAgent
        general.sshAgentOffers = offers ? nil : false
        general.webPagesShared = row(.webPages) == 1 ? true : nil
        general.wslAgentTarget = checked(.wslAgentTarget) ? true : nil
    }

    /// systemCommand answers SSH's and System's controls; false for another section's.
    func systemCommand(_ id: Int32, notification: Int32) -> Bool {
        switch id {
        case Control.sshRunIn.rawValue where notification == CBN_SELCHANGE:
            showSshContainer()
        case Control.sshDefaultApps.rawValue where notification == BN_CLICKED:
            SshLinkHandler.openDefaultApps()
        case Control.sshInstallClient.rawValue where notification == BN_CLICKED:
            runSshFix(SshTools.installClient)
        case Control.sshEnableAgent.rawValue where notification == BN_CLICKED:
            runSshFix(SshTools.enableAgent)
        case Control.defaultTerminalSettings.rawValue where notification == BN_CLICKED:
            DefaultTerminal.openWindowsSettings()
        case Control.sshInstallGuide.rawValue where notification == BN_CLICKED:
            NativeTerminal.openInBrowser(SshTools.guide + "#install")
        case Control.sshAgentGuide.rawValue where notification == BN_CLICKED:
            NativeTerminal.openInBrowser(SshTools.guide + "#agents")
        case Control.webPages.rawValue where notification == CBN_SELCHANGE:
            SetWindowTextW(item(.webPagesState), Array(Self.webPagesText(shared: row(.webPages) == 1).utf16) + [0])
        case Control.webPagesClear.rawValue where notification == BN_CLICKED:
            clearWebData()
        default: return false
        }
        return true
    }

    private func clearWebData() {
        guard let clear = Self.clearWebData else { return }
        EnableWindow(item(.webPagesClear), false)
        Task { @MainActor [weak self] in
            let refusal = await clear()
            guard let self else { return }
            EnableWindow(item(.webPagesClear), true)
            let text = refusal.map { "Not cleared: \($0)." } ?? "Saved sign-ins and site data cleared."
            SetWindowTextW(item(.webPagesState), Array(text.utf16) + [0])
        }
    }

    private func runSshFix(_ script: String) {
        Task { @MainActor [weak self] in
            _ = await SshProbe.runElevated(script)
            self?.refreshSshState()
        }
    }
}
