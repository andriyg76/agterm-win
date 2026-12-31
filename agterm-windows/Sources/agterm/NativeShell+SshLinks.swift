import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// `ssh://` links (#909): a link Windows hands agterm or a Ctrl+click in a pane opens a new session running ssh where
/// Settings ▸ SSH says. With Windows' OpenSSH, a missing client is offered for install, and a stopped Windows SSH agent
/// or an agent with no key is offered a fix, each offer until the user says not to ask again; a PC without the agent's
/// service gets no offer.
extension NativeShell {
    func openSshLink(_ link: SshLink) {
        let runner = settings.general.sshRunner
        guard runner == .windows else { return startSsh(link, runner: runner) }
        guard let ssh = SshProbe.windowsSsh() else { return offerSshClient(link) }
        guard settings.general.offersSshAgent else { return startSsh(link, runner: .windows, ssh: ssh) }
        Task { @MainActor [weak self] in
            let agent = await Task.detached(priority: .userInitiated) { SshProbe.agent(ssh: ssh) }.value
            self?.offerSshAgent(agent, link: link, ssh: ssh)
        }
    }

    /// startSsh opens the session; `addKeys` keeps the key this login unlocks in the agent.
    private func startSsh(_ link: SshLink, runner: SshRunner, ssh: String = "ssh.exe", addKeys: Bool = false) {
        guard let command = runner.paneCommand(for: link, ssh: ssh, addKeys: addKeys, remotes: RemoteCommands.current) else {
            log(.warn, "ssh links: no command for \(runner.label): gone from remotes.conf, or its invocation has a %")
            return present(.notice("Settings > SSH runs ssh on \(runner.label), which remotes.conf no longer defines, "
                                   + "or whose command has a % that cmd.exe would expand."))
        }
        log("ssh links: opening \(link.title) in \(runner.label)")
        newLocal(command: command, name: link.title)
    }

    private func offerSshClient(_ link: SshLink) {
        present(SshLinkDialogs.noClient(link)) { [weak self] answer in
            guard let self else { return }
            switch answer.buttonID {
            case "install":
                Task { @MainActor [weak self] in
                    let installed = await SshProbe.runElevated(SshTools.installClient)
                    guard let self else { return }
                    if installed, SshProbe.windowsSsh() != nil { return openSshLink(link) }
                    present(.notice("The OpenSSH Client was not installed. Settings > Apps > Optional features adds it too, "
                        + "or Settings > SSH in agterm runs ssh in WSL or Docker."))
                }
            case "settings": showSettings(tab: .ssh)
            default: break
            }
        }
    }

    private func offerSshAgent(_ agent: SshProbe.Agent, link: SshLink, ssh: String) {
        let stopAsking: (AppDialog.Answer) -> Void = { [weak self] answer in
            guard answer.checked, let self else { return }
            settings.general.sshAgentOffers = false
            saveSettings()
        }
        switch agent {
        case .ready, .notInstalled:
            // no agent to turn on: the service is not on this PC
            startSsh(link, runner: .windows, ssh: ssh)
        case .stopped:
            present(SshLinkDialogs.noAgent()) { [weak self] answer in
                stopAsking(answer)
                guard let self else { return }
                guard answer.buttonID == "enable" else { return startSsh(link, runner: .windows, ssh: ssh) }
                Task { @MainActor [weak self] in
                    let enabled = await SshProbe.runElevated(SshTools.enableAgent)
                    log(.outcome(enabled), "ssh links: SSH agent \(enabled ? "turned on" : "not turned on")")
                    // a key unlocked at this login stays in the agent just turned on
                    self?.startSsh(link, runner: .windows, ssh: ssh, addKeys: enabled)
                }
            }
        case .empty(let hasKey):
            present(SshLinkDialogs.noKeys(hasKey: hasKey)) { [weak self] answer in
                stopAsking(answer)
                guard let self else { return }
                switch answer.buttonID {
                case "add":
                    startSsh(link, runner: .windows, ssh: ssh, addKeys: true)
                case "create":
                    startSsh(link, runner: .windows, ssh: ssh)
                    // after the login's session, so the key's own session, which asks for a passphrase, is the one in front
                    newLocal(command: SshTools.createKeyCommand(keyPath: SshProbe.keyDirectory + "\\id_ed25519"), name: L10n.t("shell.newSshKey"))
                default:
                    startSsh(link, runner: .windows, ssh: ssh)
                }
            }
        }
    }
}

/// SshProbe finds Windows' ssh, the SSH agent's state and the user's keys, and runs the elevated fixes.
enum SshProbe {
    /// Agent is the SSH agent as a link finds it.
    enum Agent: Equatable, Sendable {
        case ready
        /// stopped is no agent on the pipe, Windows' service disabled or stopped.
        case stopped
        /// notInstalled is no agent on the pipe and no ssh-agent service on this PC (only Git's ssh, say), nothing to turn on.
        case notInstalled
        /// empty is an agent holding no key; `hasKey` is whether `.ssh` has one to add.
        case empty(hasKey: Bool)
    }

    static var keyDirectory: String {
        (ProcessInfo.processInfo.environment["USERPROFILE"] ?? NSHomeDirectory()).replacingOccurrences(of: "/", with: "\\") + "\\.ssh"
    }

    /// windowsSsh is the ssh.exe a new session runs: the one on PATH, else Windows' optional OpenSSH Client.
    static func windowsSsh() -> String? {
        var buffer = [UInt16](repeating: 0, count: Int(MAX_PATH) * 2)
        if SearchPathW(nil, Array("ssh.exe".utf16) + [0], nil, DWORD(buffer.count), &buffer, nil) > 0 {
            return String(decodingCString: buffer, as: UTF16.self)
        }
        let root = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let inbox = root + #"\System32\OpenSSH\ssh.exe"#
        return FileManager.default.fileExists(atPath: inbox) ? inbox : nil
    }

    /// agent reads the agent's state: its pipe, whoever serves it (Windows' service, KeePassXC, Bitwarden…), then
    /// `ssh-add -l` beside `ssh` (exit 1 is an agent with no identity); with no pipe, whether Windows' service is there
    /// at all to turn on.
    static func agent(ssh: String?) -> Agent {
        if TestHooks.enabled(.sshAgent), let stand = ProcessInfo.processInfo.environment["AGTERM_WIN_TEST_SSH_AGENT"] {
            switch stand {
            case "missing": return .notInstalled
            case "stopped": return .stopped
            default: return .ready
            }
        }
        let pipe = Array(SshTools.agentPipe.utf16) + [0]
        // a busy pipe exists too; only a missing one means no agent
        if !WaitNamedPipeW(pipe, 1), GetLastError() == DWORD(ERROR_FILE_NOT_FOUND) { return hasAgentService ? .stopped : .notInstalled }
        guard let ssh else { return .ready }
        let sshAdd = (ssh as NSString).deletingLastPathComponent + "\\ssh-add.exe"
        guard FileManager.default.fileExists(atPath: sshAdd),
              let probe = try? HiddenProcess(commandLine: "\"\(sshAdd)\" -l", captureErrors: false) else { return .ready }
        guard probe.waitUntilExit(timeout: 5) else {
            probe.terminate()
            return .ready
        }
        switch probe.terminationStatus {
        case 1: return .empty(hasKey: SshTools.keyNames.contains { FileManager.default.fileExists(atPath: keyDirectory + "\\" + $0) })
        case 2: return hasAgentService ? .stopped : .notInstalled
        default: return .ready
        }
    }

    /// hasAgentService is whether Windows' ssh-agent service exists, stopped or disabled as it may be; the service
    /// manager answers that without administrator rights. Unsure (the manager refuses) counts as there.
    static var hasAgentService: Bool {
        guard let manager = OpenSCManagerW(nil, nil, DWORD(SC_MANAGER_CONNECT)) else { return true }
        defer { CloseServiceHandle(manager) }
        guard let service = OpenServiceW(manager, Array("ssh-agent".utf16) + [0], DWORD(SERVICE_QUERY_STATUS)) else {
            return GetLastError() != DWORD(ERROR_SERVICE_DOES_NOT_EXIST)
        }
        CloseServiceHandle(service)
        return true
    }

    /// runElevated runs a PowerShell `script` as administrator, in a window of its own so its progress shows, and answers
    /// whether it ran and exited 0; false when the user declines the UAC prompt.
    static func runElevated(_ script: String) async -> Bool {
        await Task.detached(priority: .userInitiated) { () -> Bool in
            // a failure stays on screen until Enter, so the window does not close on the reason
            let body = "$ErrorActionPreference = 'Stop'; try { \(script); exit 0 } catch { Write-Host $_; Read-Host 'Press Enter to close'; exit 1 }"
            let parameters = "-NoProfile -ExecutionPolicy Bypass -Command \"\(body)\""
            var verb = Array("runas".utf16) + [0], file = Array("powershell.exe".utf16) + [0], arguments = Array(parameters.utf16) + [0]
            return verb.withUnsafeMutableBufferPointer { verb in
                file.withUnsafeMutableBufferPointer { file in
                    arguments.withUnsafeMutableBufferPointer { arguments in
                        var info = SHELLEXECUTEINFOW()
                        info.cbSize = DWORD(MemoryLayout<SHELLEXECUTEINFOW>.size)
                        info.fMask = ULONG(SEE_MASK_NOCLOSEPROCESS)
                        info.lpVerb = UnsafePointer(verb.baseAddress)
                        info.lpFile = UnsafePointer(file.baseAddress)
                        info.lpParameters = UnsafePointer(arguments.baseAddress)
                        info.nShow = SW_SHOWNORMAL
                        guard ShellExecuteExW(&info), let process = info.hProcess else {
                            log(.warn, "ssh links: elevated command not started (\(GetLastError()))")
                            return false
                        }
                        defer { CloseHandle(process) }
                        WaitForSingleObject(process, INFINITE)
                        var code: DWORD = 1
                        GetExitCodeProcess(process, &code)
                        return code == 0
                    }
                }
            }
        }.value
    }
}
