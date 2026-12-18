import Testing
import agtermCore
@testable import AgtermServerKit

struct ServerWindowsInstallTests {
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
        let arguments = ServerWindowsInstall.createTaskArguments(layout, user: "jo")
        #expect(arguments.prefix(10) == ["/Create", "/F", "/TN", "agterm-server", "/SC", "ONLOGON", "/RU", "jo", "/IT", "/TR"])
        #expect(arguments.last == #""C:\Users\Jo Smith\.local\lib\agterm-server\agterm-server.exe" serve --state-dir "C:\Users\Jo Smith\.local\state\agterm-win""#)
    }

    @Test func aUserWithoutTheTaskRightStartsFromTheRunKeyWithTheSameLine() {
        let arguments = ServerWindowsInstall.addRunValueArguments(layout)
        #expect(arguments.prefix(6) == ["add", #"HKCU\Software\Microsoft\Windows\CurrentVersion\Run"#, "/v", "agterm-server", "/t", "REG_SZ"])
        #expect(arguments[7] == ServerWindowsInstall.createTaskArguments(layout, user: "jo").last)
    }

    @Test func onlyThisUsersLogonTaskIsChanged() {
        let sid = ServerWindowsInstall.sid(whoami: "\"win11\\jo\",\"S-1-5-21-40-84-30-1000\"\r\n")
        #expect(sid == "S-1-5-21-40-84-30-1000")
        let task = { (id: String) in "<Task><Principals><Principal id=\"Author\"><UserId>\(id)</UserId></Principal></Principals></Task>" }
        #expect(ServerWindowsInstall.taskRunsAs(user: "jo", sid: sid, xml: task("S-1-5-21-40-84-30-1000")))
        #expect(ServerWindowsInstall.taskRunsAs(user: "jo", sid: sid, xml: task(#"WIN11\Jo"#)))
        #expect(!ServerWindowsInstall.taskRunsAs(user: "jo", sid: sid, xml: task("S-1-5-21-40-84-30-1001")))
        #expect(!ServerWindowsInstall.taskRunsAs(user: "jo", sid: sid, xml: task(#"WIN11\ann"#)))
    }

    @Test func onlyARetiredNameIsCleanedUp() {
        let retired = ServerWindowsInstall.retiredName(#"C:\bin\agtermctl.exe"#, stamp: "1765000000")
        #expect(retired == #"C:\bin\agtermctl.exe.old-1765000000"#)
        #expect(ServerWindowsInstall.isRetired("agtermctl.exe.old-1765000000"))
        #expect(!ServerWindowsInstall.isRetired("agtermctl.exe") && !ServerWindowsInstall.isRetired("notes.old-draft"))
    }
}
