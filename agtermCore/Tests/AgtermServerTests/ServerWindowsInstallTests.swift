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

    @Test func aFolderHoldsItselfAndWhatIsUnderItOnly() {
        let lib = #"C:\Users\me\.local\lib\agterm-server"#
        #expect(ServerWindowsInstall.isInside(lib, lib))
        #expect(ServerWindowsInstall.isInside(#"c:/users/ME/.local/lib/agterm-server/resources"#, lib))
        #expect(ServerWindowsInstall.isInside(lib + #"\"#, lib + #"\"#))
        #expect(!ServerWindowsInstall.isInside(lib + ".new", lib))
        #expect(!ServerWindowsInstall.isInside(#"C:\Users\me\AppData\Local\Temp\x"#, lib))
    }
}
