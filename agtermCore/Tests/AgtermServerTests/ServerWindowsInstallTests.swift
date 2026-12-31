import Testing
import agtermCore
@testable import AgtermServerKit

struct ServerWindowsInstallTests {
    // #948: the installer's checkbox asks; an update asks nothing and keeps what the user chose
    @Test func theIconFollowsTheInstallersAnswerElseTheLastChoice() {
        #expect(ServerWindowsInstall.showsIcon(asked: true, hadIcon: true, runValue: false))
        #expect(!ServerWindowsInstall.showsIcon(asked: false, hadIcon: false, runValue: true))
        #expect(ServerWindowsInstall.showsIcon(asked: nil, hadIcon: false, runValue: false))
        #expect(ServerWindowsInstall.showsIcon(asked: nil, hadIcon: true, runValue: true))
        #expect(!ServerWindowsInstall.showsIcon(asked: nil, hadIcon: true, runValue: false))
    }

    @Test func theIconsRunValueQuotesItsPath() {
        let layout = ServerWindowsInstall.Layout(profile: #"C:\Users\a b"#)
        #expect(ServerWindowsInstall.addTrayRunValueArguments(layout).suffix(3)
            == ["/d", #""C:\Users\a b\.local\lib\agterm-server\agterm-server-tray.exe""#, "/f"])
    }

    private let layout = ServerWindowsInstall.Layout(profile: #"C:\Users\Jo Smith"#)

    @Test func theLayoutIsLinuxsUnderTheProfile() {
        #expect(layout.lib == #"C:\Users\Jo Smith\.local\lib\agterm-server"#)
        #expect(layout.bin == #"C:\Users\Jo Smith\.local\bin"#)
        #expect(layout.state == #"C:\Users\Jo Smith\.local\state\agterm-win"#)
        #if os(Windows)
        // agtermctl with no AGTERM_STATE_DIR reaches the logon task's server (#637)
        #expect(layout.state == ControlResolve.defaultStateDirectory(environment: ["USERPROFILE": #"C:\Users\Jo Smith"#]))
        #endif
        #expect(ServerWindowsInstall.isUnpacked(#"c:\users\jo smith\.local\lib\agterm-server.new"#, layout: layout))
        #expect(ServerWindowsInstall.isUnpacked("C:/Users/Jo Smith/.local/lib/agterm-server.new", layout: layout))
        #expect(!ServerWindowsInstall.isUnpacked(layout.lib, layout: layout))
    }

    @Test func aTestHomeTakesTheProfilesPlaceAndAnEmptyOneDoesNot() {
        let profile = ["USERPROFILE": #"C:\Users\jo"#]
        #expect(ServerWindowsInstall.home(profile) == #"C:\Users\jo"# && ServerWindowsInstall.testHome(profile) == nil)
        #expect(ServerWindowsInstall.home(profile.merging(["AGTERM_SERVER_HOME": ""]) { $1 }) == #"C:\Users\jo"#)
        let test = profile.merging(["AGTERM_SERVER_HOME": #"C:\t\server-home"#]) { $1 }
        #expect(ServerWindowsInstall.home(test) == #"C:\t\server-home"# && ServerWindowsInstall.testHome(test) == #"C:\t\server-home"#)
        #expect(ServerWindowsInstall.home([:]) == nil)
    }

    @Test func theLogonTaskServesAgtermWinsStateWithEveryPathQuoted() {
        let arguments = ServerWindowsInstall.createTaskArguments(layout, account: #"WIN11\jo"#, systemRoot: #"C:\WINDOWS"#)
        #expect(arguments.prefix(10) == ["/Create", "/F", "/TN", "agterm-server-jo@WIN11", "/SC", "ONLOGON", "/RU", #"WIN11\jo"#, "/IT", "/TR"])
        // through a console host with no window, whose console Windows never hands to the default terminal (#948)
        #expect(arguments.last == #""C:\WINDOWS\System32\conhost.exe" --headless "C:\Users\Jo Smith\.local\lib\agterm-server\agterm-server.exe" serve --state-dir "C:\Users\Jo Smith\.local\state\agterm-win""#)
    }

    @Test func aUserWithoutTheTaskRightStartsFromTheRunKeyWithTheSameLine() {
        let arguments = ServerWindowsInstall.addRunValueArguments(layout, systemRoot: #"C:\WINDOWS"#)
        #expect(arguments.prefix(6) == ["add", #"HKCU\Software\Microsoft\Windows\CurrentVersion\Run"#, "/v", "agterm-server", "/t", "REG_SZ"])
        #expect(arguments[7] == ServerWindowsInstall.createTaskArguments(layout, account: #"WIN11\jo"#, systemRoot: #"C:\WINDOWS"#).last)
    }

    @Test func anUnknownSystemRootFallsBackToWindowsOwnFolder() {
        #expect(ServerWindowsInstall.consoleHost(systemRoot: "") == #"C:\Windows\System32\conhost.exe"#)
        #expect(ServerWindowsInstall.consoleHost(systemRoot: #"D:\Win"#) == #"D:\Win\System32\conhost.exe"#)
    }

    @Test func onlyThisUsersLogonTaskIsChanged() {
        let me = ServerWindowsInstall.account(whoami: "\"win11\\jo\",\"S-1-5-21-40-84-30-1000\"\r\n")
        #expect(me.name == #"win11\jo"# && me.sid == "S-1-5-21-40-84-30-1000")
        let runs = { (id: String) in
            ServerWindowsInstall.taskRunsAs(account: me.name, sid: me.sid, xml: "<Principals><Principal><UserId>\(id)</UserId></Principal></Principals>")
        }
        #expect(runs("S-1-5-21-40-84-30-1000") && runs(#"WIN11\Jo"#) && runs("jo"))
        #expect(!runs("S-1-5-21-40-84-30-1001") && !runs(#"WIN11\ann"#) && !runs(#"CORP\jo"#))
    }

    @Test func onlyARetiredNameIsCleanedUp() {
        let retired = ServerWindowsInstall.retiredName(#"C:\bin\agtermctl.exe"#, stamp: "1765000000")
        #expect(retired == #"C:\bin\agtermctl.exe.old-1765000000"#)
        #expect(ServerWindowsInstall.isRetired("agtermctl.exe.old-1765000000"))
        #expect(!ServerWindowsInstall.isRetired("agtermctl.exe") && !ServerWindowsInstall.isRetired("notes.old-draft"))
    }

    @Test func aServerSetAsideWhileRunningStillCountsAsRunning() {
        let image = #"C:\Program Files\agterm-server-win\agterm-server.exe"#
        #expect(ServerWindowsInstall.runsImage(#"c:\program files\agterm-server-win\AGTERM-SERVER.EXE"#, image))
        #expect(ServerWindowsInstall.runsImage(image + ".old-20261229210000", image))
        #expect(!ServerWindowsInstall.runsImage(image + ".old-draft", image))
        #expect(!ServerWindowsInstall.runsImage(#"C:\Program Files\agterm-server-win\agterm-server-tray.exe"#, image))
        #expect(!ServerWindowsInstall.runsImage(#"C:\Users\ann\.local\lib\agterm-server\agterm-server.exe"#, image))
    }

    @Test func aScoopServerCountsByTheVersionFolderItRunsFrom() {
        let image = #"C:\Users\ann\scoop\apps\agterm-server-win\current\agterm-server.exe"#
        #expect(ServerWindowsInstall.runsImage(#"C:\Users\ann\scoop\apps\agterm-server-win\0.50.0.1\agterm-server.exe"#, image))
        #expect(ServerWindowsInstall.runsImage(#"c:\users\ann\scoop\apps\agterm-server-win\0.50.1\AGTERM-SERVER.EXE"#, image))
        #expect(!ServerWindowsInstall.runsImage(#"C:\Users\ann\scoop\apps\agterm-server-win\0.50.1\agterm-server-tray.exe"#, image))
        #expect(!ServerWindowsInstall.runsImage(#"C:\Users\ann\scoop\apps\agterm-server-win\0.50.1\bin\agterm-server.exe"#, image))
        #expect(!ServerWindowsInstall.runsImage(#"C:\Users\ann\scoop\apps\agterm-server-win\agterm-server.exe"#, image))
        #expect(!ServerWindowsInstall.runsImage(#"C:\Users\ann\scoop\apps\other\0.50.1\agterm-server.exe"#, image))
    }

    @Test func aFolderHoldsItselfAndWhatIsUnderItOnly() {
        let lib = #"C:\Users\me\.local\lib\agterm-server"#
        #expect(ServerWindowsInstall.isInside(lib, lib))
        #expect(ServerWindowsInstall.isInside(#"c:/users/ME/.local/lib/agterm-server/resources"#, lib))
        #expect(ServerWindowsInstall.isInside(lib + #"\"#, lib + #"\"#))
        #expect(!ServerWindowsInstall.isInside(lib + ".new", lib))
        #expect(!ServerWindowsInstall.isInside(#"C:\Users\me\AppData\Local\Temp\x"#, lib))
    }

    // #610: install puts .local\bin on the user's Path once, in whatever spelling it already has, and uninstall takes it away
    @Test func pathGainsTheBinFolderOnceAndLosesEverySpellingOfIt() {
        let bin = #"C:\Users\me\.local\bin"#
        #expect(ServerWindowsInstall.userPath("", adding: bin) == bin)
        #expect(ServerWindowsInstall.userPath(#"%USERPROFILE%\go\bin;C:\Tools;"#, adding: bin) == #"%USERPROFILE%\go\bin;C:\Tools;"# + bin)
        #expect(ServerWindowsInstall.userPath(#"C:\Tools;c:\users\ME\.local\bin\"#, adding: bin) == nil)
        #expect(ServerWindowsInstall.userPath(#"C:\Tools;c:\users\ME\.local\bin\;D:\x;"# + bin, removing: bin) == #"C:\Tools;D:\x"#)
        #expect(ServerWindowsInstall.userPath(#"C:\Tools"#, removing: bin) == nil)
        #expect(ServerWindowsInstall.userPath(bin, removing: bin) == "")
    }

    @Test func anEarlierAgtermctlInPathIsNamed() {
        let bin = #"C:\Users\me\.local\bin"#
        let found: Set<String> = [#"C:\Old\agtermctl.exe"#, bin + #"\agtermctl.exe"#]
        #expect(ServerWindowsInstall.shadowing(entries: [#"C:\Windows"#, #"C:\Old\"#, bin], bin: bin, exists: found.contains) == #"C:\Old\agtermctl.exe"#)
        #expect(ServerWindowsInstall.shadowing(entries: [#"C:\Windows"#, bin + #"\"#, #"C:\Old"#], bin: bin, exists: found.contains) == nil)
        #expect(ServerWindowsInstall.shadowing(entries: [" ", #"C:\Windows"#], bin: bin, exists: found.contains) == nil)
    }

    @Test func agtermWinsOwnCopiesAreItsInstallersAndScoops() {
        let profile = #"C:\Users\me"#
        #expect(ServerWindowsInstall.agtermWinCopies(["USERPROFILE": profile, "LOCALAPPDATA": profile + #"\AppData\Local"#])
                == [profile + #"\AppData\Local\Programs\agterm\agtermctl.exe"#, profile + #"\scoop\apps\agterm-win\current\agtermctl.exe"#])
        #expect(ServerWindowsInstall.agtermWinCopies(["USERPROFILE": profile, "SCOOP": #"D:\scoop"#])
                == [#"D:\scoop\apps\agterm-win\current\agtermctl.exe"#])
        #expect(ServerWindowsInstall.agtermWinCopies([:]).isEmpty)
    }

    // an update changes no setting the user has (28 Dec): only a first install puts .local\bin on the Path, so a user
    // who took it off keeps that through updates, silent ones and `agterm-server update` included
    @Test func onlyAFirstInstallPutsBinOnThePath() {
        #expect(ServerWindowsInstall.addsToPath(installedBefore: false))
        #expect(!ServerWindowsInstall.addsToPath(installedBefore: true))
    }

    // an update runs what ran before it (28 Dec): a running server runs again, with start at sign-in off too; a stopped
    // one stays stopped, with start at sign-in on too; a first install starts it as start at sign-in says
    @Test func anUpdateRunsTheServerOnlyIfItRanBefore() {
        #expect(ServerWindowsInstall.startsServerNow(installedBefore: true, ranBefore: true, startsAtLogon: false))
        #expect(ServerWindowsInstall.startsServerNow(installedBefore: true, ranBefore: true, startsAtLogon: true))
        #expect(!ServerWindowsInstall.startsServerNow(installedBefore: true, ranBefore: false, startsAtLogon: true))
        #expect(!ServerWindowsInstall.startsServerNow(installedBefore: true, ranBefore: false, startsAtLogon: false))
        #expect(ServerWindowsInstall.startsServerNow(installedBefore: false, ranBefore: false, startsAtLogon: true))
        #expect(!ServerWindowsInstall.startsServerNow(installedBefore: false, ranBefore: false, startsAtLogon: false))
    }

    // the icon starts now where the old version had none, and at an update only if it was running; never when not shown
    @Test func anUpdateStartsTheIconOnlyIfItRanBefore() {
        #expect(ServerWindowsInstall.startsIconNow(shows: true, hadIcon: false, ranBefore: false))
        #expect(ServerWindowsInstall.startsIconNow(shows: true, hadIcon: true, ranBefore: true))
        #expect(!ServerWindowsInstall.startsIconNow(shows: true, hadIcon: true, ranBefore: false))
        #expect(!ServerWindowsInstall.startsIconNow(shows: false, hadIcon: true, ranBefore: true))
    }

    // an update keeps an icon the user removed (no Run value) and shows it where it was, or where the old version had none
    @Test func anUpdateKeepsTheIconAsTheUserLeftIt() {
        #expect(!ServerWindowsInstall.showsIcon(asked: nil, hadIcon: true, runValue: false))
        #expect(ServerWindowsInstall.showsIcon(asked: nil, hadIcon: true, runValue: true))
        #expect(ServerWindowsInstall.showsIcon(asked: nil, hadIcon: false, runValue: false))
        #expect(!ServerWindowsInstall.showsIcon(asked: false, hadIcon: true, runValue: true))
    }

    // #610: the installer's "start at sign-in" box asks; an update asks nothing and keeps whether the server starts at logon
    @Test func theLogonStartFollowsTheInstallersAnswerElseTheLastChoice() {
        #expect(ServerWindowsInstall.startsAtLogon(asked: nil, installedBefore: false, hasLogonStart: false, agtermWin: false))
        #expect(!ServerWindowsInstall.startsAtLogon(asked: nil, installedBefore: false, hasLogonStart: false, agtermWin: true))
        #expect(ServerWindowsInstall.startsAtLogon(asked: nil, installedBefore: true, hasLogonStart: true, agtermWin: true))
        #expect(!ServerWindowsInstall.startsAtLogon(asked: nil, installedBefore: true, hasLogonStart: false, agtermWin: false))
        #expect(!ServerWindowsInstall.startsAtLogon(asked: false, installedBefore: false, hasLogonStart: true, agtermWin: false))
        #expect(ServerWindowsInstall.startsAtLogon(asked: true, installedBefore: true, hasLogonStart: false, agtermWin: true))
    }

    // #610: All users and Scoop keep the program outside the profile; the per-user state, bin and logon start stay the user's
    @Test func aCopyInstalledElsewhereKeepsTheUsersOwnStateAndBin() {
        let profile = #"C:\Users\me"#
        let shared = ServerWindowsInstall.Layout(profile: profile, program: #"C:\Program Files\agterm-server-win\"#)
        #expect(shared.lib == #"C:\Program Files\agterm-server-win"#)
        #expect(shared.server == #"C:\Program Files\agterm-server-win\agterm-server.exe"#)
        #expect(shared.bin == profile + #"\.local\bin"#)
        #expect(shared.state == profile + #"\.local\state\agterm-win"#)
        #expect(ServerWindowsInstall.Layout(profile: profile, program: nil) == ServerWindowsInstall.Layout(profile: profile))
    }

    @Test func aRecordedProgramCountsOnlyWhileItIsThere() {
        let there: Set<String> = [#"C:\Program Files\agterm-server-win\agterm-server.exe"#]
        #expect(ServerWindowsInstall.program(recorded: #"C:\Program Files\agterm-server-win\"#, exists: there.contains) == #"C:\Program Files\agterm-server-win"#)
        #expect(ServerWindowsInstall.program(recorded: #"D:\gone"#, exists: there.contains) == nil)
        #expect(ServerWindowsInstall.program(recorded: " ", exists: there.contains) == nil)
        #expect(ServerWindowsInstall.program(recorded: nil, exists: there.contains) == nil)
    }

    @Test func aRegistryValueIsReadFromRegQuery() {
        let printed = "\r\nHKEY_CURRENT_USER\\Software\\agterm-server-win\r\n    Program    REG_SZ    C:\\Program Files\\agterm-server-win\r\n\r\n"
        #expect(ServerWindowsInstall.registryString(printed, name: "Program") == #"C:\Program Files\agterm-server-win"#)
        #expect(ServerWindowsInstall.registryString(printed, name: "AddedToPath") == nil)
        #expect(ServerWindowsInstall.registryString("    ProgramX    REG_SZ    x", name: "Program") == nil)
    }
}
