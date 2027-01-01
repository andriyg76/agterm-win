#if os(Windows)
import AgtermLaunchProfiles
import AgtermServerKit
import ArgumentParser
import Foundation
import WinSDK
import agtermCore

struct Install: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Move this unpacked agterm-server into %USERPROFILE%\\.local and start it at logon (what install.sh does on Linux).",
        discussion: """
        Run from %USERPROFILE%\\.local\\lib\\agterm-server.new, where `agtermctl server install` unpacks the release zip. \
        Stops the running server, moves the files into .local\\lib\\agterm-server and agtermctl.exe into .local\\bin, \
        registers the logon task agterm-server-USER@DOMAIN and runs it (a detached process when no task comes up), waits for the \
        server to answer and installs the agent hooks. The notification-area icon starts at logon (the Run value \
        agterm-server-tray) and now, in a signed-in session: --icon and --no-icon say whether, and with neither an update \
        keeps the last choice. --no-autostart takes agterm-server's logon start away, and a first install leaves it stopped, for a PC \
        where agterm-win serves the sessions; --autostart puts it back, and with neither an update keeps the last choice. \
        An update runs afterwards what ran before it: the server and the icon start again if they were running, also with \
        start at sign-in off, and stay stopped if they were not, also if it fails halfway; it leaves the Path as it is. \
        Exits 0 when installed, 3 when installed but the agent hooks are incomplete, 4 when installed but the server did not \
        start (agterm-win serves this state, or it did not answer), 1 on failure. \
        With AGTERM_SERVER_HOME set, that folder takes %USERPROFILE%'s place for a test's server, which gets no logon \
        task, Run value, icon or agent hooks. --here sets up the copy it runs from where it is (Program Files for all users, \
        or a package manager's folder) for this user: everything above but the move, and this user's commands then use it.
        """)

    @Flag(name: .long, inversion: .prefixedNo, help: "Start the notification-area icon at logon, and now at a first install; with neither, as before.")
    var icon: Bool?
    @Flag(name: .long, inversion: .prefixedNo, help: "Start agterm-server at logon, and now at a first install; with neither, as before (#610).")
    var autostart: Bool?
    @Flag(name: .long, help: "Set up this copy where it is for this user, as All users and Scoop install it (#610).")
    var here = false
}

struct Start: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Start the installed agterm-server: its logon task, else a detached process (install.sh --start on Linux).",
        discussion: "Exits 0 when the server answers, already running or started, and 1 when it does not.")
}

struct AutostartCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "autostart",
        abstract: "Turn the installed agterm-server's start at sign-in on or off.",
        discussion: """
        --on registers this account's logon task agterm-server-USER@DOMAIN for the installed server (the Run value \
        agterm-server for a user who may not register one), as install does; --off removes them and keeps the icon's Run \
        value. The tray icon's "Start when I sign in" runs it. Exits 0 when done, 1 on failure or in a test home.
        """)

    @Flag(name: .long, help: "Start agterm-server when this user signs in.")
    var on = false
    @Flag(name: .long, help: "Stop starting agterm-server when this user signs in.")
    var off = false

    func validate() throws {
        guard on != off else { throw ValidationError("give --on or --off") }
    }
}

struct Uninstall: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Remove agterm-server for this user: its icon, its logon starts and its program files.",
        discussion: """
        Stops the tray icon and agterm-server (which saves first), deletes this account's logon task agterm-server-USER@DOMAIN \
        and the Run values agterm-server and agterm-server-tray, and removes %USERPROFILE%\\.local\\lib\\agterm-server and the \
        files install put into .local\\bin. Run from that folder it moves its own exe and libraries to %TEMP% first, and they go once it has exited. --here \
        keeps the program files, for a copy that Program Files or a package manager owns, and still removes this user's \
        copies in .local\\bin. Either way .local\\bin leaves the user's Path when install put it there. The state directory, the sessions' \
        programs, the phones (authorized_keys) and the agent hooks, which agterm-win shares, stay. Exits 0 when everything is \
        removed, 3 when something busy stays (it goes with the next sign-in or by hand), 1 on failure.
        """)

    @Flag(name: .long, help: "Keep the program files; remove this user's logon starts and copies in .local\\bin.")
    var here = false
}

/// windowsHookInstall installs agterm-win's PowerShell adapters and the agterm skill with this server's agtermctl baked
/// in. They are the hooks agterm-win installs, in the same folder: whichever installed last serves both, since a pane's
/// own environment names the socket its status goes to.
func windowsHookInstall(resources: String, tool: String) -> (lines: [String], complete: Bool) {
    let environment = ProcessInfo.processInfo.environment
    let home = FileManager.default.homeDirectoryForCurrentUser
    let codexHome = environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    let copilotHome = environment["COPILOT_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    let source = URL(fileURLWithPath: resources)
    let exists = { (path: String) in FileManager.default.fileExists(atPath: path) }
    let shells = AgentHooksSetup.Shells(documents: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
                                        gitBash: LaunchProfiles.gitBash(environment: environment, fileExists: exists) != nil,
                                        powerShell7: LaunchProfiles.powerShell7(environment: environment, fileExists: exists) != nil,
                                        windowsPowerShellRunsProfiles: AgentHooksSetup.runsProfiles(
                                            executionPolicy: AgentHooksSetup.windowsPowerShellPolicy()))
    let hooks = AgentHooksSetup.install(home: home, codexHome: codexHome, copilotHome: copilotHome,
                                        source: source.appendingPathComponent("agent-status"), version: ServerVersion.current, tool: tool,
                                        shells: shells)
    var lines = hooks.lines
    var complete = hooks.installed
    do {
        let skill = try SkillInstall.install(source: source.appendingPathComponent("skill/\(SkillInstall.skillName)"), home: home,
                                             codexHome: codexHome)
        lines += skill.installed.map { "agterm skill installed for \($0.agent) at \($0.skillDirectory)." }
        lines += skill.skipped.map { "agterm skill not installed for \($0.agent): \($0.reason)." }
        complete = complete && skill.skipped.isEmpty
    } catch {
        lines.append("agterm skill: \(error)")
        complete = false
    }
    return (lines, complete)
}

/// WindowsInstaller runs `Install`; each step says what it does, since `server install` passes its lines to the user.
enum WindowsInstaller {
    private static let systemRoot = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
    private static let system32 = systemRoot + #"\System32\"#
    private static let answerWait: TimeInterval = 15
    /// stopWait bounds how long a server asked to stop has to save and exit before it is ended.
    private static let stopWait: TimeInterval = 10

    static func run(executableDirectory: String, icon: Bool? = nil, autostart startsAtLogon: Bool? = nil, here: Bool = false) -> Int32 {
        let source = ServerWindowsInstall.windowsPath(executableDirectory)
        let environment = ProcessInfo.processInfo.environment
        guard let profile = ServerWindowsInstall.home(environment) else { return fail("USERPROFILE is not set") }
        let layout = here ? ServerWindowsInstall.Layout(profile: profile, program: source) : ServerWindowsInstall.Layout(profile: profile)
        let test = ServerWindowsInstall.testHome(environment) != nil
        let recorded = test ? nil : recordedProgram()
        guard here || ServerWindowsInstall.isUnpacked(source, layout: layout) else {
            return fail("run install from \(layout.lib).new, where `agtermctl server install` unpacks the zip; this is \(source)")
        }
        if !here, let recorded {
            return fail("agterm-server is set up for you from \(recorded); remove that install first, or run its own install --here")
        }
        let stamp = String(Int(Date().timeIntervalSince1970))
        let retiring = hasLegacyState(layout)
        if retiring {
            say("agterm-server now serves agterm-win's state, \(layout.state): the sessions of \(layout.legacyState) end with this upgrade")
        }
        // --here: any copy recorded for this user, even one gone since, as a package manager's update leaves a new folder
        let installedBefore = here ? (test ? false : recordedProgramValue() != nil) : FileManager.default.fileExists(atPath: layout.server)
        let tray = layout.lib + "\\" + ServerWindowsInstall.trayExecutable
        // --here moves nothing, so "had the icon" is whether this copy was set up for this user before; the Run value decides
        let hadIcon = here ? installedBefore : FileManager.default.fileExists(atPath: tray)
        let reg = system32 + "reg.exe"
        let showsIcon = !test && FileManager.default.fileExists(atPath: source + "\\" + ServerWindowsInstall.trayExecutable)
            && ServerWindowsInstall.showsIcon(asked: icon, hadIcon: hadIcon,
                                              runValue: execute(reg, ["query", ServerWindowsInstall.runKey, "/v", ServerWindowsInstall.trayRunValueName]).status == 0)
        let agtermWin = ServerWindowsInstall.agtermWinCopies(environment).contains { FileManager.default.fileExists(atPath: $0) }
        let starts = test || ServerWindowsInstall.startsAtLogon(asked: startsAtLogon, installedBefore: installedBefore,
                                                                 hasLogonStart: hasLogonStart(), agtermWin: agtermWin)
        // what runs now runs again after the install, and nothing else (28 Dec), even if the install fails halfway
        // a package manager's update runs --here from the new version's folder, while the server and icon may still run from
        // the folder recorded before it (Scoop with ignore_running_processes): those count as running, and are stopped too
        let previous = here && !test ? recordedProgramValue().map { ServerWindowsInstall.Layout(profile: profile, program: $0) } : nil
        let older = previous.flatMap { $0.lib.lowercased() == layout.lib.lowercased() ? nil : $0 }
        let layouts = [layout] + (older.map { [$0] } ?? [])
        let iconRan = layouts.contains { !processes(image: $0.lib + "\\" + ServerWindowsInstall.trayExecutable).isEmpty }
        let serverRan = layouts.contains { !processes(image: $0.server).isEmpty }
        let logonStartBefore = !test && hasLogonStart()
        for each in layouts { stopIcon(each.lib + "\\" + ServerWindowsInstall.trayExecutable) }
        say("stopping the running agterm-server")
        if let older { stopServer(older, task: false) }
        stopServer(layout, task: !test)
        do {
            // --here: the program stays where All users or a package manager put it, and only this user's copies are made
            if !here {
                try FileManager.default.createDirectory(atPath: layout.lib, withIntermediateDirectories: true)
                try place(source, at: layout.lib, stamp: stamp)
                try? FileManager.default.removeItem(atPath: source)
                // the ssh shim's name before #630, no longer shipped: a copy left from an older install would keep an sshd
                // DefaultShell that names it running an outdated shim, so it goes as a busy exe does
                let formerShim = layout.lib + "\\agterm-ssh.exe"
                if FileManager.default.fileExists(atPath: formerShim) {
                    if (try? FileManager.default.removeItem(atPath: formerShim)) == nil {
                        try? FileManager.default.moveItem(atPath: formerShim, toPath: ServerWindowsInstall.retiredName(formerShim, stamp: stamp))
                    }
                }
            }
            try FileManager.default.createDirectory(atPath: layout.bin, withIntermediateDirectories: true)
            for name in ServerWindowsInstall.binFiles {
                try put(layout.bin + "\\" + name, stamp: stamp) { try FileManager.default.copyItem(atPath: layout.lib + "\\" + name, toPath: $0) }
            }
        } catch {
            say("could not move agterm-server into \(layout.lib): \(error)")
            // the server and icon that ran come back from whatever program is in place
            if serverRan, FileManager.default.fileExists(atPath: layout.server) {
                _ = start(layout, task: logonStartBefore, test: test)
            }
            if iconRan, !test, FileManager.default.fileExists(atPath: tray), interactiveDesktop(),
               let started = spawnDetached(line: "\"\(tray)\"", log: layout.state + #"\agterm-server-tray.out"#) {
                CloseHandle(started.process)
            }
            return fail("could not move agterm-server into \(layout.lib): \(error)")
        }
        if !here { removeRetired(in: layout.lib) }
        removeRetired(in: layout.bin)
        removeStaleAside()
        if here {
            if !test { recordProgram(layout.lib) }
            say("set up agterm-server from \(layout.lib) for you, and agtermctl.exe in \(layout.bin)")
        } else {
            say("installed agterm-server into \(layout.lib) and agtermctl.exe into \(layout.bin)")
        }
        if !test { putOnPath(layout.bin, adding: ServerWindowsInstall.addsToPath(installedBefore: installedBefore), environment: environment) }
        if retiring { retireLegacyState(layout) }
        // before anything can end the install: a logon start left naming an older exe brings that server back (#759)
        let autostart: Autostart = test ? .none : starts ? registerAutostart(layout) : removeServerAutostart()
        // installed but not started goes on with the icon and the hooks, and exits 4: a package manager's test machine may start no server
        var notStarted: String?
        if test || ServerWindowsInstall.startsServerNow(installedBefore: installedBefore, ranBefore: serverRan, startsAtLogon: starts) {
            if heldByAgtermWin(layout) {
                notStarted = agtermWinServes(layout)
            } else if start(layout, task: autostart == .task, test: test) {
                say("agterm-server answers on \(socketPath(layout))")
            } else {
                notStarted = "agterm-server did not answer on \(socketPath(layout)) within \(Int(answerWait)) s"
            }
            if let notStarted { say("install-server: \(notStarted)") }
        } else if starts {
            say("agterm-server is installed and stays stopped, as it was before this update; it starts at the next sign-in, "
                + "or start it with \(layout.server) start")
        } else {
            say("agterm-server is installed and stopped, and does not start at sign-in"
                + (agtermWin && startsAtLogon == nil ? ", since agterm-win serves your sessions here" : "")
                + "; start it with \(layout.server) start, or turn on Start when I sign in in its icon")
        }
        if !test {
            placeIcon(layout, shows: showsIcon, startNow: ServerWindowsInstall.startsIconNow(shows: showsIcon, hadIcon: hadIcon, ranBefore: iconRan))
        }
        // setting it needs an administrator, which this install is not, so it reports what a phone or Mac would meet (#758)
        if let problem = SshdShell.current(agtermSh: layout.lib + #"\agterm-sh.exe"#) { say(problem.text) }
        if autostart == .stale { return fail("a logon start install cannot change is still there; see above") }
        if test {
            say("AGTERM_SERVER_HOME is a test home: the agent hooks and skill stay the user's server's")
            return notStarted == nil ? 0 : 4
        }
        let hooks = windowsHookInstall(resources: layout.lib + #"\resources"#, tool: layout.agtermctl)
        hooks.lines.forEach(say)
        if !hooks.complete { say("the agent hooks are incomplete; run \(layout.server) install-hooks") }
        // the last line is what the setup's finish page shows
        if let notStarted {
            say("install-server: \(notStarted)" + (hooks.complete ? "" : "; the agent hooks are incomplete too"))
            return 4
        }
        return hooks.complete ? 0 : 3
    }

    // MARK: shared state (#637)

    /// heldByAgtermWin is whether the state directory is locked with no agterm-server running: agterm-win serves it, and a
    /// server started now would exit on that lock.
    private static func heldByAgtermWin(_ layout: ServerWindowsInstall.Layout) -> Bool {
        guard processes(image: layout.server).isEmpty else { return false }
        if case .heldByAnother = StateDirectoryLock.acquire(directory: URL(fileURLWithPath: layout.state, isDirectory: true)) { return true }
        return false
    }

    private static func agtermWinServes(_ layout: ServerWindowsInstall.Layout) -> String {
        "agterm-win serves \(layout.state); quit it, then run agtermctl server start"
    }

    private static func hasLegacyState(_ layout: ServerWindowsInstall.Layout) -> Bool {
        FileManager.default.fileExists(atPath: layout.legacyState + #"\workspaces.json"#)
            && !FileManager.default.fileExists(atPath: layout.legacyState + #"\retired"#)
    }

    /// retireLegacyState ends the daemons a server before #637 left under its own state directory, which nothing would
    /// reach again, and marks the folder so a later install leaves it alone; the folder stays on disk.
    private static func retireLegacyState(_ layout: ServerWindowsInstall.Layout) {
        let runner = ProcessZmxRunner(zmxPath: layout.lib + #"\zmx.exe"#,
                                      socketDirectory: ZmxSupport.socketDirectory(forStateDirectory: layout.legacyState),
                                      baseEnvironment: ProcessInfo.processInfo.environment)
        let names = ((try? runner.list()) ?? []).map(\.name)
        for name in names { _ = runner.kill(name) }
        FileManager.default.createFile(atPath: layout.legacyState + #"\retired"#, contents: nil)
        say("ended \(names.count) session(s) of \(layout.legacyState), which stays on disk")
    }

    // MARK: the icon (#948)

    /// stopIcon closes the running tray icon, which takes its icon off the taskbar, so its exe can be replaced; one that
    /// does not close in 3 s is ended.
    private static func stopIcon(_ tray: String) {
        guard !processes(image: tray).isEmpty else { return }
        say("closing the agterm-server icon")
        // only this folder's icon: a test home's install leaves the user's own icon alone
        let className = Array("agterm-server-tray".utf16) + [0]
        var window = FindWindowExW(nil, nil, className, nil)
        while let found = window {
            var pid: DWORD = 0
            GetWindowThreadProcessId(found, &pid)
            if let path = imagePath(pid), ServerWindowsInstall.runsImage(path, tray) { PostMessageW(found, UINT(WM_CLOSE), 0, 0) }
            window = FindWindowExW(nil, found, className, nil)
        }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, !processes(image: tray).isEmpty { Thread.sleep(forTimeInterval: 0.1) }
        terminate(processes(image: tray))
    }

    /// placeIcon registers or removes the icon's logon start and, when it shows, starts it in this session if the
    /// session has a desktop to show it on: an install over ssh leaves it to the next sign-in.
    private static func placeIcon(_ layout: ServerWindowsInstall.Layout, shows: Bool, startNow: Bool) {
        let reg = system32 + "reg.exe", tray = layout.lib + "\\" + ServerWindowsInstall.trayExecutable
        guard shows else {
            if execute(reg, ["query", ServerWindowsInstall.runKey, "/v", ServerWindowsInstall.trayRunValueName]).status == 0,
               execute(reg, ServerWindowsInstall.deleteTrayRunValueArguments).status == 0 {
                say("removed the icon's logon start")
            }
            if FileManager.default.fileExists(atPath: tray) { say("no notification-area icon") }
            return
        }
        if execute(reg, ServerWindowsInstall.addTrayRunValueArguments(layout)).status == 0 {
            say("the notification-area icon starts at logon from \(ServerWindowsInstall.runKey)")
        }
        guard startNow else {
            say("the icon was not running, so it shows from the next sign-in")
            return
        }
        guard interactiveDesktop() else {
            say("this session has no desktop; the icon shows from the next sign-in")
            return
        }
        if let started = spawnDetached(line: "\"\(tray)\"", log: layout.state + #"\agterm-server-tray.out"#) {
            CloseHandle(started.process)
            say("started the notification-area icon")
        }
    }

    /// interactiveDesktop is whether this process's window station is the visible one a signed-in user sees, which an
    /// ssh session's is not.
    private static func interactiveDesktop() -> Bool {
        guard let station = GetProcessWindowStation() else { return false }
        var flags = USEROBJECTFLAGS()
        var needed: DWORD = 0
        guard GetUserObjectInformationW(HANDLE(station), Int32(UOI_FLAGS), &flags, DWORD(MemoryLayout<USEROBJECTFLAGS>.size), &needed) else {
            return false
        }
        return flags.dwFlags & DWORD(WSF_VISIBLE) != 0
    }

    // MARK: stop

    /// stopServer asks the running server to stop, which saves first, and waits for it; then it ends the task's run and every
    /// process still running the installed server's image, as it did for a server predating `server.stop`. The zmx daemons
    /// it started are separate processes and keep their sessions, as they do across `systemctl restart` on Linux.
    private static func stopServer(_ layout: ServerWindowsInstall.Layout, task: Bool) {
        if !processes(image: layout.server).isEmpty, ServerStopRequest.send(socketPath: socketPath(layout)) {
            let deadline = Date().addingTimeInterval(stopWait)
            while Date() < deadline, !processes(image: layout.server).isEmpty { Thread.sleep(forTimeInterval: 0.2) }
            if processes(image: layout.server).isEmpty { say("agterm-server saved and stopped") }
        }
        if task { _ = execute(system32 + "schtasks.exe", ["/End", "/TN", ServerWindowsInstall.taskName(account: account.name)]) }
        for pid in processes(image: layout.server) {
            guard let process = OpenProcess(DWORD(PROCESS_TERMINATE) | DWORD(SYNCHRONIZE), false, pid) else { continue }
            TerminateProcess(process, 1)
            WaitForSingleObject(process, 5000)
            CloseHandle(process)
        }
    }

    private static func processes(image: String) -> [DWORD] {
        let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0)
        guard snapshot != INVALID_HANDLE_VALUE else { return [] }
        defer { CloseHandle(snapshot) }
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        var found: [DWORD] = []
        var more = Process32FirstW(snapshot, &entry)
        while more {
            let pid = entry.th32ProcessID
            if pid != GetCurrentProcessId(), let path = imagePath(pid), ServerWindowsInstall.runsImage(path, image), ownedByThisUser(pid) {
                found.append(pid)
            }
            more = Process32NextW(snapshot, &entry)
        }
        return found
    }

    /// ownedByThisUser is whether `pid` runs as this account: every user of an All users copy runs the same exes, and only
    /// this user's server and icon are this install's to stop (an elevated one could open the others' too).
    private static func ownedByThisUser(_ pid: DWORD) -> Bool {
        guard let mine = thisUser else { return true }
        guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, pid) else { return false }
        defer { CloseHandle(process) }
        return userSid(process) == mine
    }

    private static let thisUser: [UInt8]? = userSid(GetCurrentProcess())

    /// userSid is the SID of the account `process` runs as, as bytes.
    private static func userSid(_ process: HANDLE?) -> [UInt8]? {
        var token: HANDLE?
        guard OpenProcessToken(process, DWORD(TOKEN_QUERY), &token), let token else { return nil }
        defer { CloseHandle(token) }
        var size: DWORD = 0
        _ = GetTokenInformation(token, TokenUser, nil, 0, &size)
        guard size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(size))
        let read = buffer.withUnsafeMutableBytes { GetTokenInformation(token, TokenUser, $0.baseAddress, size, &size) }
        guard read else { return nil }
        return buffer.withUnsafeBytes { raw -> [UInt8]? in
            guard let sid = raw.loadUnaligned(as: TOKEN_USER.self).User.Sid, IsValidSid(sid) else { return nil }
            return Array(UnsafeRawBufferPointer(start: sid, count: Int(GetLengthSid(sid))))
        }
    }

    private static func imagePath(_ pid: DWORD) -> String? {
        guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, pid) else { return nil }
        defer { CloseHandle(process) }
        var buffer = [WCHAR](repeating: 0, count: 32768)
        var size = DWORD(buffer.count)
        guard QueryFullProcessImageNameW(process, 0, &buffer, &size) else { return nil }
        return String(decoding: buffer[..<Int(size)], as: UTF16.self)
    }

    // MARK: files

    /// place moves `source`'s contents into `target`, file by file, so a busy file is set aside instead of failing.
    private static func place(_ source: String, at target: String, stamp: String) throws {
        let manager = FileManager.default
        for name in try manager.contentsOfDirectory(atPath: source) {
            let from = source + "\\" + name, to = target + "\\" + name
            var isDirectory: ObjCBool = false
            if manager.fileExists(atPath: from, isDirectory: &isDirectory), isDirectory.boolValue {
                try manager.createDirectory(atPath: to, withIntermediateDirectories: true)
                try place(from, at: to, stamp: stamp)
            } else {
                try put(to, stamp: stamp) { try manager.moveItem(atPath: from, toPath: $0) }
            }
        }
    }

    /// put clears `path` (removing it, or renaming it when it is in use, as a running exe is) and writes it with `write`.
    private static func put(_ path: String, stamp: String, write: (String) throws -> Void) throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: path) {
            do {
                try manager.removeItem(atPath: path)
            } catch {
                try manager.moveItem(atPath: path, toPath: ServerWindowsInstall.retiredName(path, stamp: stamp))
            }
        }
        // a file just unpacked can still be open in an antivirus scan, which refuses the move with a sharing violation
        var pause = 0.05
        while true {
            do { return try write(path) } catch CocoaError.fileWriteNoPermission where pause < 2 {
                Thread.sleep(forTimeInterval: pause)
                pause *= 2
            }
        }
    }

    private static func removeRetired(in directory: String) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [] where ServerWindowsInstall.isRetired(name) {
            try? FileManager.default.removeItem(atPath: directory + "\\" + name)
        }
    }

    /// sweepRetired removes what an install set aside, now and every `interval`: a zmx daemon an upgrade left running
    /// holds its old exe until its session ends, long after that install finished.
    static func sweepRetired(every interval: TimeInterval) -> DispatchSourceTimer? {
        guard let profile = ServerWindowsInstall.home(ProcessInfo.processInfo.environment) else { return nil }
        let layout = ServerWindowsInstall.Layout(profile: profile)
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now(), repeating: interval)
        timer.setEventHandler {
            removeRetired(in: layout.lib)
            removeRetired(in: layout.bin)
        }
        timer.resume()
        return timer
    }

    // MARK: a copy installed elsewhere (#610)

    /// userLayout is the layout this user's commands work with: the copy `install --here` recorded, else `.local\lib`.
    static func userLayout(profile: String) -> ServerWindowsInstall.Layout {
        // a test's home is never the user's, whatever copy the user has
        let test = ServerWindowsInstall.testHome(ProcessInfo.processInfo.environment) != nil
        return ServerWindowsInstall.Layout(profile: profile, program: test ? nil : recordedProgram())
    }

    /// recordedProgram is the folder `install --here` recorded for this user, while it still holds the server.
    private static func recordedProgram() -> String? {
        ServerWindowsInstall.program(recorded: recordedProgramValue(), exists: { FileManager.default.fileExists(atPath: $0) })
    }

    /// recordedProgramValue is the folder `install --here` recorded, whether or not it is still there.
    private static func recordedProgramValue() -> String? {
        let query = execute(system32 + "reg.exe", ["query", ServerWindowsInstall.pathMarkerKey, "/v", ServerWindowsInstall.programValue])
        guard query.status == 0 else { return nil }
        return ServerWindowsInstall.registryString(query.output, name: ServerWindowsInstall.programValue)
    }

    private static func recordProgram(_ folder: String) {
        _ = execute(system32 + "reg.exe", ["add", ServerWindowsInstall.pathMarkerKey, "/v", ServerWindowsInstall.programValue,
                                           "/t", "REG_SZ", "/d", folder, "/f"])
    }

    private static func forgetProgram() {
        _ = execute(system32 + "reg.exe", ["delete", ServerWindowsInstall.pathMarkerKey, "/v", ServerWindowsInstall.programValue, "/f"])
    }

    // MARK: agtermctl on Path (#610)

    /// putOnPath adds `bin` to the user's Path, so an ssh login and a new shell find agtermctl, unless agterm-win is installed
    /// for this user: its agtermctl, from the same release, keeps the Path (the owner's rule of 2026-12-21). It then names an
    /// agtermctl that comes first in Path anyway.
    private static func putOnPath(_ bin: String, adding: Bool, environment: [String: String]) {
        if !adding {
            if !UserPath.entries().contains(where: { ServerWindowsInstall.windowsPath($0).caseInsensitiveCompare(bin) == .orderedSame }) {
                say("\(bin) is not on your Path, and an update leaves your Path as it is; add it yourself to run agtermctl by name")
            }
        } else if let agtermWin = ServerWindowsInstall.agtermWinCopies(environment).first(where: { FileManager.default.fileExists(atPath: $0) }) {
            say("agterm-win is installed for you, so its agtermctl (\(agtermWin)) stays the one on your Path; this server's is \(bin)\\agtermctl.exe")
            return
        } else {
            addToPath(bin)
        }
        if let other = ServerWindowsInstall.shadowing(entries: UserPath.entries(), bin: bin,
                                                      exists: { GetFileAttributesW(Array($0.utf16) + [0]) != DWORD.max }) {
            say("\(other) comes first in Path, so an ssh login and a new shell run it, not \(bin)'s agtermctl; "
                + "if that install is older, remove it or move \(bin) ahead of it")
        }
    }

    private static func addToPath(_ bin: String) {
        switch UserPath.add(bin) {
        case .changed:
            _ = execute(system32 + "reg.exe", ["add", ServerWindowsInstall.pathMarkerKey, "/v", ServerWindowsInstall.pathMarkerValue,
                                               "/t", "REG_SZ", "/d", bin, "/f"])
            say("added \(bin) to your Path: an ssh login and a new shell find agtermctl")
        case .unchanged: break
        case .failed(let reason): say("could not add \(bin) to your Path (\(reason)); add it yourself to run agtermctl by name")
        }
    }

    /// takeOffPath removes `bin` from the user's Path only when install added it, as its marker says.
    private static func takeOffPath(_ bin: String) {
        let reg = system32 + "reg.exe"
        guard execute(reg, ["query", ServerWindowsInstall.pathMarkerKey, "/v", ServerWindowsInstall.pathMarkerValue]).status == 0 else { return }
        switch UserPath.remove(bin) {
        case .failed(let reason):
            say("could not remove \(bin) from your Path (\(reason)); remove it yourself")
            return
        case .changed: say("removed \(bin) from your Path")
        case .unchanged: break
        }
        _ = execute(reg, ["delete", ServerWindowsInstall.pathMarkerKey, "/v", ServerWindowsInstall.pathMarkerValue, "/f"])
    }

    // MARK: uninstall

    /// uninstall runs `Uninstall`: each step says what it does, for the installer's page and its log.
    static func uninstall(_ command: Uninstall, executableDirectory: String) -> Int32 {
        let environment = ProcessInfo.processInfo.environment
        guard let profile = ServerWindowsInstall.home(environment) else { return fail("USERPROFILE is not set") }
        let layout = userLayout(profile: profile)
        let test = ServerWindowsInstall.testHome(environment) != nil
        // a copy for all users or a package manager's is theirs to remove: this user's part goes, its files stay (#610)
        let shared = layout != ServerWindowsInstall.Layout(profile: profile)
        let here = command.here || shared
        stopIcon(layout.lib + "\\" + ServerWindowsInstall.trayExecutable)
        if !processes(image: layout.server).isEmpty { say("stopping agterm-server") }
        stopServer(layout, task: !test)
        if !test {
            removeAutostart()
            takeOffPath(layout.bin)
            forgetProgram()
        }
        var busy: [String] = []
        // what cannot be deleted while it runs is renamed into this folder, and a cmd removes it once it has exited
        let aside = (NSTemporaryDirectory() as NSString).appendingPathComponent("agterm-server-uninstall-\(GetCurrentProcessId())")
        removeStaleAside(keeping: aside)
        // .local\bin's files are this user's copies wherever the program lives, so --here removes them too (#610)
        if here {
            say(shared ? "kept the program files in \(layout.lib), which their installer removes" : "kept the program files (--here)")
        } else {
            // a running exe and the dlls it loaded, this process's own among them, move aside out of the folder
            busy += removeFolder(layout.lib, aside: aside)
        }
        // agtermctl and its runtime in bin are held by whatever runs them (a phone's login, a script polling the
        // server): they move aside the same way
        for name in ServerWindowsInstall.binFiles {
            let path = layout.bin + "\\" + name
            guard FileManager.default.fileExists(atPath: path) else { continue }
            if (try? FileManager.default.removeItem(atPath: path)) == nil, !moveAside(path, into: aside) { busy.append(path) }
        }
        if FileManager.default.fileExists(atPath: aside) { removeAsideLater(aside) }
        if busy.isEmpty {
            say(here ? "removed agterm-server's files in \(layout.bin)" : "removed \(layout.lib) and agterm-server's files in \(layout.bin)")
        }
        say("kept the state directory \(layout.state): the sessions' programs keep running, and a new install takes them back")
        say("kept the phones in \(HostIdentity.current().defaultKeysFile.path)")
        say("kept the agent hooks and the agterm skill, which agterm-win shares; with no agtermctl they do nothing")
        guard busy.isEmpty else {
            busy.forEach { say("in use, left in place: \($0)") }
            say("remove what is left after the next sign-in")
            return 3
        }
        say("agterm-server is removed")
        return 0
    }

    /// removeStaleAside removes what an earlier uninstall moved aside and could not delete in its 30 s, because a
    /// program it ran (a phone's agterm-sh login, say) still held a file; what is still held stays for the next one.
    static func removeStaleAside(keeping current: String? = nil) {
        let temp = NSTemporaryDirectory()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: temp)) ?? [] where name.hasPrefix("agterm-server-uninstall-") {
            let path = (temp as NSString).appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard path != current, FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            _ = removeFolder(path)
        }
    }

    /// removeAsideLater deletes what the uninstall moved aside once it has exited: a hidden cmd waits a few seconds, then
    /// removes the folder.
    private static func removeAsideLater(_ folder: String) {
        // cmd starts in this process's directory, which may be the folder itself, so it leaves it before removing it; a
        // file this process or a server it stopped still holds for a moment makes one rmdir fail, so it tries for 30 s
        let line = "\"\(system32)cmd.exe\" /d /c cd /d \"\(system32)\" & for /l %i in (1,1,15) do "
            + "@if exist \"\(folder)\" (ping -n 3 127.0.0.1 >nul & rmdir /s /q \"\(folder)\")"
        let log = (NSTemporaryDirectory() as NSString).appendingPathComponent("agterm-server-uninstall.log")
        if let detached = spawnDetached(line: line, log: log) { CloseHandle(detached.process) }
    }

    /// autostart runs `AutostartCommand`: the logon start on or off for the installed server, the icon's own Run value kept.
    static func autostart(on: Bool) -> Int32 {
        let environment = ProcessInfo.processInfo.environment
        guard let profile = ServerWindowsInstall.home(environment) else { return fail("USERPROFILE is not set") }
        guard ServerWindowsInstall.testHome(environment) == nil else {
            return fail("AGTERM_SERVER_HOME is a test home: it has no logon start")
        }
        let layout = userLayout(profile: profile)
        guard on else {
            removeAutostart(icon: false)
            say("agterm-server no longer starts when you sign in")
            return 0
        }
        guard FileManager.default.fileExists(atPath: layout.server) else { return fail("agterm-server is not installed in \(layout.lib)") }
        switch registerAutostart(layout) {
        case .task, .runValue:
            say("agterm-server starts when you sign in")
            return 0
        case .stale:
            return fail("an older logon task stays, which would start an older agterm-server")
        case .none:
            return fail("could not register a logon task or a Run value")
        }
    }

    /// hasLogonStart is whether this account's server starts at logon now: its own task, the shared one an install before
    /// #759 left when it runs as this account (an update then moves it to this account's own), or the Run value.
    private static func hasLogonStart() -> Bool {
        let me = account
        for name in [ServerWindowsInstall.taskName(account: me.name), ServerWindowsInstall.sharedTaskName] {
            let task = execute(system32 + "schtasks.exe", ["/Query", "/TN", name, "/XML"])
            if task.status == 0, ServerWindowsInstall.taskRunsAs(account: me.name, sid: me.sid, xml: task.output) { return true }
        }
        return execute(system32 + "reg.exe", ["query", ServerWindowsInstall.runKey, "/v", ServerWindowsInstall.runValueName]).status == 0
    }

    /// removeServerAutostart takes away the server's own logon starts, its task and its Run value, for `--no-autostart`;
    /// the icon's Run value is `--icon`'s.
    private static func removeServerAutostart() -> Autostart {
        let schtasks = system32 + "schtasks.exe", me = account
        for name in [ServerWindowsInstall.taskName(account: me.name), ServerWindowsInstall.sharedTaskName] {
            let existing = execute(schtasks, ["/Query", "/TN", name, "/XML"])
            guard existing.status == 0, ServerWindowsInstall.taskRunsAs(account: me.name, sid: me.sid, xml: existing.output) else { continue }
            guard execute(schtasks, ["/Delete", "/F", "/TN", name]).status == 0 else {
                say(staleTask(name))
                return .stale
            }
            say("removed the logon task \(name)")
        }
        let reg = system32 + "reg.exe"
        if execute(reg, ["query", ServerWindowsInstall.runKey, "/v", ServerWindowsInstall.runValueName]).status == 0 {
            guard execute(reg, ServerWindowsInstall.deleteRunValueArguments).status == 0 else {
                say("could not remove the Run value \(ServerWindowsInstall.runValueName), which still starts agterm-server at sign-in")
                return .stale
            }
            say("removed the Run value \(ServerWindowsInstall.runValueName)")
        }
        return .none
    }

    /// removeAutostart deletes this account's logon task, the shared one an install before #759 left when it runs as this
    /// account, the Run value agterm-server and, with `icon`, the icon's; another account's task is theirs.
    private static func removeAutostart(icon: Bool = true) {
        let schtasks = system32 + "schtasks.exe", reg = system32 + "reg.exe", me = account
        for name in [ServerWindowsInstall.taskName(account: me.name), ServerWindowsInstall.sharedTaskName] {
            let existing = execute(schtasks, ["/Query", "/TN", name, "/XML"])
            guard existing.status == 0, ServerWindowsInstall.taskRunsAs(account: me.name, sid: me.sid, xml: existing.output) else { continue }
            if execute(schtasks, ["/Delete", "/F", "/TN", name]).status == 0 {
                say("removed the logon task \(name)")
            } else {
                say(staleTask(name))
            }
        }
        let values = [(ServerWindowsInstall.runValueName, ServerWindowsInstall.deleteRunValueArguments)]
            + (icon ? [(ServerWindowsInstall.trayRunValueName, ServerWindowsInstall.deleteTrayRunValueArguments)] : [])
        for (name, arguments) in values
        where execute(reg, ["query", ServerWindowsInstall.runKey, "/v", name]).status == 0 {
            if execute(reg, arguments).status == 0 { say("removed the Run value \(name)") }
        }
    }

    /// removeFolder deletes `folder` file by file, moving a file it cannot delete into `aside` when it can be renamed there
    /// (a running exe or a loaded dll can), and returns what stays; an empty folder left behind goes too.
    private static func removeFolder(_ folder: String, aside: String? = nil) -> [String] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder) else { return [] }
        var busy: [String] = []
        for name in (try? manager.contentsOfDirectory(atPath: folder)) ?? [] {
            let path = folder + "\\" + name
            var isDirectory: ObjCBool = false
            if manager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                busy += removeFolder(path, aside: aside)
            } else if (try? manager.removeItem(atPath: path)) == nil, !moveAside(path, into: aside) {
                busy.append(path)
            }
        }
        if busy.isEmpty { try? manager.removeItem(atPath: folder) }
        return busy
    }

    /// moveAside renames `path` into `folder` under a name of its own; a rename only, never a copy, so it fails across
    /// volumes rather than leave the file in both places.
    private static func moveAside(_ path: String, into folder: String?) -> Bool {
        guard let folder else { return false }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let target = folder + "\\" + UUID().uuidString + "-" + (path as NSString).lastPathComponent
        return MoveFileExW(Array(path.utf16) + [0], Array(target.utf16) + [0], 0)
    }

    private static func terminate(_ pids: [DWORD]) {
        for pid in pids {
            guard let process = OpenProcess(DWORD(PROCESS_TERMINATE) | DWORD(SYNCHRONIZE), false, pid) else { continue }
            TerminateProcess(process, 1)
            WaitForSingleObject(process, 5000)
            CloseHandle(process)
        }
    }

    // MARK: start

    /// startInstalled starts the server `install` put in place, for `agtermctl server start`.
    static func startInstalled() -> Int32 {
        let environment = ProcessInfo.processInfo.environment
        guard let profile = ServerWindowsInstall.home(environment) else { return fail("USERPROFILE is not set") }
        let layout = userLayout(profile: profile)
        guard FileManager.default.fileExists(atPath: layout.server) else { return fail("agterm-server is not installed in \(layout.lib)") }
        if !processes(image: layout.server).isEmpty, execute(layout.agtermctl, ["version", "--socket", socketPath(layout)]).status == 0 {
            say("agterm-server already answers on \(socketPath(layout))")
            return 0
        }
        if heldByAgtermWin(layout) { return fail(agtermWinServes(layout)) }
        if ServerWindowsInstall.testHome(environment) == nil,
           execute(system32 + "schtasks.exe", ["/Run", "/TN", ServerWindowsInstall.taskName(account: account.name)]).status == 0, answers(layout) {
            say("agterm-server answers on \(socketPath(layout))")
            return 0
        }
        guard let detached = spawnDetached(layout) else { return fail("could not start agterm-server: error \(GetLastError())") }
        defer { CloseHandle(detached.process) }
        if !detached.brokeAway { say("this session's job refuses breakaway; agterm-server lives as long as the session") }
        guard answers(layout, process: detached.process) else {
            return fail("agterm-server did not answer on \(socketPath(layout)) within \(Int(answerWait)) s")
        }
        say("agterm-server answers on \(socketPath(layout))")
        return 0
    }

    enum Autostart { case none, task, runValue, stale }

    /// account is this user's `DOMAIN\user` and SID.
    private static var account: (name: String, sid: String) {
        let found = ServerWindowsInstall.account(whoami: execute(system32 + "whoami.exe", ["/user", "/fo", "csv", "/nh"]).output)
        let environment = ProcessInfo.processInfo.environment
        return found.name.isEmpty ? ("\(environment["USERDOMAIN"] ?? "")\\\(environment["USERNAME"] ?? "")", "") : found
    }

    private static func staleTask(_ name: String) -> String {
        "the logon task \(name) an older install registered still starts an older agterm-server at logon; "
            + "remove it as an administrator (schtasks /Delete /TN \"\(name)\" /F)"
    }

    /// registerAutostart points the logon start at the installed server: this account's logon task, else, for a user who
    /// may not register one, the Run value. A task left naming an older install's exe (this account's own one this install
    /// could not replace, or the shared one an install before #759 registered) is deleted when it runs as this account;
    /// `stale` is one that stays, which would start the older server.
    private static func registerAutostart(_ layout: ServerWindowsInstall.Layout) -> Autostart {
        let schtasks = system32 + "schtasks.exe", reg = system32 + "reg.exe", me = account
        let own = ServerWindowsInstall.taskName(account: me.name)
        let created = execute(schtasks, ServerWindowsInstall.createTaskArguments(layout, account: me.name, systemRoot: systemRoot))
        var autostart = Autostart.none
        var older = [ServerWindowsInstall.sharedTaskName]
        if created.status == 0 {
            say("registered the logon task \(own)")
            _ = execute(reg, ServerWindowsInstall.deleteRunValueArguments)
            autostart = .task
        } else {
            older.append(own)
            let reason = created.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if execute(reg, ServerWindowsInstall.addRunValueArguments(layout, systemRoot: systemRoot)).status == 0 {
                say("no logon task (\(reason)); agterm-server starts at logon from \(ServerWindowsInstall.runKey)")
                autostart = .runValue
            } else {
                say("no logon task (\(reason)) and no Run value")
            }
        }
        // another account's task is theirs until their own install replaces it
        for name in older {
            let existing = execute(schtasks, ["/Query", "/TN", name, "/XML"])
            guard existing.status == 0, ServerWindowsInstall.taskRunsAs(account: me.name, sid: me.sid, xml: existing.output) else { continue }
            if execute(schtasks, ["/Delete", "/F", "/TN", name]).status == 0 {
                say("removed the logon task \(name) an older install registered")
                continue
            }
            // said now as well, since agterm-win holding the state folder ends the install before its last word
            say(staleTask(name))
            autostart = .stale
        }
        return autostart
    }

    /// start runs the logon task, or a detached server when there is no task (no Task Scheduler, as in a container) or it
    /// brings up nothing.
    private static func start(_ layout: ServerWindowsInstall.Layout, task: Bool, test: Bool) -> Bool {
        if test {
            say("AGTERM_SERVER_HOME is a test home: no logon task or Run value; starting agterm-server detached")
        } else if task {
            _ = execute(system32 + "schtasks.exe", ["/Run", "/TN", ServerWindowsInstall.taskName(account: account.name)])
            if answers(layout) { return true }
            say("the task did not start agterm-server; starting it detached")
        } else {
            say("starting agterm-server detached")
        }
        guard let detached = spawnDetached(layout) else {
            say("could not start agterm-server: error \(GetLastError())")
            return false
        }
        defer { CloseHandle(detached.process) }
        if !detached.brokeAway { say("this session's job refuses breakaway; agterm-server lives as long as the session") }
        return answers(layout, process: detached.process)
    }

    private static func socketPath(_ layout: ServerWindowsInstall.Layout) -> String {
        ControlResolve.socketPath(stateDir: layout.state, appSupport: layout.state)
    }

    private static func answers(_ layout: ServerWindowsInstall.Layout, process: HANDLE? = nil) -> Bool {
        let deadline = Date().addingTimeInterval(answerWait)
        while Date() < deadline {
            if execute(layout.agtermctl, ["version", "--socket", socketPath(layout)]).status == 0 { return true }
            if let process, WaitForSingleObject(process, 0) == WAIT_OBJECT_0 {
                var code: DWORD = 0
                GetExitCodeProcess(process, &code)
                say("agterm-server exited with code 0x\(String(code, radix: 16)); see \(layout.state)\\agterm-server.log")
                return false
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    /// spawnDetached starts the server out of the caller's job, which an ssh session ends with it, and without a
    /// console; a job that refuses breakaway still gets the server, which then lives as long as that job. The server
    /// gets NUL and its log as standard handles, and inherits nothing else: Foundation traps without them, and an
    /// inherited ssh pipe would hold the session open.
    private static func spawnDetached(_ layout: ServerWindowsInstall.Layout) -> (process: HANDLE, brokeAway: Bool)? {
        try? FileManager.default.createDirectory(atPath: layout.state, withIntermediateDirectories: true)
        let line = ([layout.server] + ServerWindowsInstall.serveArguments(layout)).map { "\"\($0)\"" }.joined(separator: " ")
        return spawnDetached(line: line, log: layout.state + #"\agterm-server.log"#)
    }

    /// spawnDetached runs `line` as the server is started: out of the caller's job, with NUL in and `log` out.
    static func spawnDetached(line: String, log: String) -> (process: HANDLE, brokeAway: Bool)? {
        guard let input = openInheritable("NUL", access: DWORD(GENERIC_READ), disposition: DWORD(OPEN_EXISTING)) else { return nil }
        defer { CloseHandle(input) }
        guard let output = openInheritable(log, access: DWORD(FILE_APPEND_DATA), disposition: DWORD(OPEN_ALWAYS)) else { return nil }
        defer { CloseHandle(output) }
        var size: SIZE_T = 0
        _ = InitializeProcThreadAttributeList(nil, 1, 0, &size)
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { storage.deallocate() }
        let attributes = LPPROC_THREAD_ATTRIBUTE_LIST(storage)
        guard InitializeProcThreadAttributeList(attributes, 1, 0, &size) else { return nil }
        defer { DeleteProcThreadAttributeList(attributes) }
        var handles: [HANDLE?] = [input, output]
        let flags = DWORD(DETACHED_PROCESS) | DWORD(CREATE_NEW_PROCESS_GROUP) | DWORD(EXTENDED_STARTUPINFO_PRESENT)
        return handles.withUnsafeMutableBufferPointer { list -> (process: HANDLE, brokeAway: Bool)? in
            // PROC_THREAD_ATTRIBUTE_HANDLE_LIST, a macro the importer does not bring over
            guard UpdateProcThreadAttribute(attributes, 0, DWORD_PTR(0x20002), list.baseAddress,
                                            SIZE_T(list.count * MemoryLayout<HANDLE?>.size), nil, nil) else { return nil }
            for extra in [DWORD(CREATE_BREAKAWAY_FROM_JOB), 0] {
                var startup = STARTUPINFOEXW()
                startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
                startup.StartupInfo.dwFlags = DWORD(STARTF_USESTDHANDLES)
                startup.StartupInfo.hStdInput = input
                startup.StartupInfo.hStdOutput = output
                startup.StartupInfo.hStdError = output
                startup.lpAttributeList = attributes
                var info = PROCESS_INFORMATION()
                var command = Array(line.utf16) + [0]
                let started = withUnsafeMutablePointer(to: &startup) {
                    $0.withMemoryRebound(to: STARTUPINFOW.self, capacity: 1) {
                        CreateProcessW(nil, &command, nil, nil, true, flags | extra, nil, nil, $0, &info)
                    }
                }
                if started, let process = info.hProcess {
                    CloseHandle(info.hThread)
                    return (process, extra != 0)
                }
            }
            return nil
        }
    }

    private static func openInheritable(_ path: String, access: DWORD, disposition: DWORD) -> HANDLE? {
        var security = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: nil,
                                           bInheritHandle: true)
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), &security, disposition, DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        return handle
    }

    // MARK: helpers

    private static func execute(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, RemoteCommands.outputText(data))
    }

    private static func say(_ line: String) {
        print(line)
        fflush(stdout)
    }

    private static func fail(_ reason: String) -> Int32 {
        say("install-server: \(reason)")
        return 1
    }
}
/// UserPath edits `HKCU\\Environment\\Path` as agterm-win's installer does for its own folder: the value keeps its type
/// (REG_EXPAND_SZ unless it was a plain string) and its `%VAR%` entries, and running programs hear of the change.
enum UserPath {
    enum Change: Equatable { case changed, unchanged, failed(String) }

    // computed: HKEY is a pointer, which Swift 6 does not allow in a stored static
    private static var current: HKEY? { HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001))) }  // HKEY_CURRENT_USER
    private static var machine: HKEY? { HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0002))) }  // HKEY_LOCAL_MACHINE

    /// add appends `folder` when it is missing.
    static func add(_ folder: String) -> Change { edit { ServerWindowsInstall.userPath($0, adding: folder) } }

    /// remove drops every spelling of `folder`.
    static func remove(_ folder: String) -> Change { edit { ServerWindowsInstall.userPath($0, removing: folder) } }

    /// entries is the Path a new process gets: the machine's, then this user's, each entry's `%VAR%` expanded.
    static func entries() -> [String] {
        [(machine, #"SYSTEM\CurrentControlSet\Control\Session Manager\Environment"#), (current, "Environment")].flatMap { root, key -> [String] in
            read(root, key, expand: true)?.value.split(separator: ";").map(String.init) ?? []
        }
    }

    private static func edit(_ change: (String) -> String?) -> Change {
        let found = read(current, "Environment", expand: false)
        guard let updated = change(found?.value ?? "") else { return .unchanged }
        let type = found?.type == DWORD(REG_SZ) ? DWORD(REG_SZ) : DWORD(REG_EXPAND_SZ)
        let value = Array(updated.utf16) + [0]
        let status = value.withUnsafeBytes {
            RegSetKeyValueW(current, Array("Environment".utf16) + [0], Array("Path".utf16) + [0], type, $0.baseAddress, DWORD($0.count))
        }
        guard status == 0 else { return .failed("error \(status)") }
        var result: DWORD_PTR = 0
        _ = Array("Environment".utf16 + [0]).withUnsafeBufferPointer {
            SendMessageTimeoutW(HWND(bitPattern: 0xFFFF), UINT(WM_SETTINGCHANGE), 0, LPARAM(Int(bitPattern: $0.baseAddress)),
                                UINT(SMTO_ABORTIFHUNG), 2000, &result)
        }
        return .changed
    }

    /// read is `key`'s Path and its type, nil when there is none; unexpanded unless `expand`.
    private static func read(_ root: HKEY?, _ key: String, expand: Bool) -> (value: String, type: DWORD)? {
        var units = [UInt16](repeating: 0, count: 32_768)
        var size = DWORD(units.count * 2)
        var type: DWORD = 0
        // RRF_RT_REG_SZ alone takes a REG_EXPAND_SZ and expands it; asking for the type itself needs RRF_NOEXPAND
        let flags = expand ? DWORD(RRF_RT_REG_SZ) : DWORD(RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ | RRF_NOEXPAND)
        guard RegGetValueW(root, Array(key.utf16) + [0], Array("Path".utf16) + [0], flags, &type, &units, &size) == 0 else { return nil }
        return (String(decoding: units.prefix { $0 != 0 }, as: UTF16.self), type)
    }
}
#endif
