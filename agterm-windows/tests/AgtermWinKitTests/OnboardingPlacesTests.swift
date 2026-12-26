import Testing
import agtermCore
@testable import AgtermWinKit

struct OnboardingPlacesTests {
    @Test func seededWslRecordsAloneAreNoServer() {
        let seeded = RemotesConf(records: [RemotesConf.Record(name: "Ubuntu", kind: .wsl, target: "Ubuntu"),
                                           RemotesConf.Record(name: "Gone", kind: .wsl, target: "Gone")])
        #expect(!OnboardingPlaces.hasServer(knownServers: [], conf: seeded))
        #expect(OnboardingPlaces.hasServer(knownServers: ["Ubuntu"], conf: seeded))
        var added = seeded
        added.records.append(RemotesConf.Record(name: "box", kind: .ssh, target: "box"))
        #expect(OnboardingPlaces.hasServer(knownServers: [], conf: added))
    }

    @Test func sshConfigHostsSkipPatternsAndMatchAndFollowIncludesOnce() {
        let files = [
            "/h/.ssh/config": """
            # comment
            Host build-box "dev box" *.corp !bad
              HostName 10.0.0.1
            Host=gpu
            Match host foo
            Include conf.d/* /abs/loop
            Host build-box
            """,
            "/h/.ssh/conf.d/a": "Host alpha ?eta\nInclude conf.d/*",
            "/abs/loop": "host omega\nInclude /abs/loop",
        ]
        let hosts = SshConfigHosts.hosts(files["/h/.ssh/config"]!, base: "/h/.ssh", read: { files[$0] }, expand: { path in
            path.hasSuffix("/*") ? files.keys.filter { $0.hasPrefix(String(path.dropLast())) }.sorted() : [path]
        })
        #expect(hosts == ["build-box", "dev box", "gpu", "alpha", "omega"])
    }

    @Test func aRowRemotesConfAlreadyNamesKeepsItsRecordAndAddsNone() {
        let conf = RemotesConf(records: [RemotesConf.Record(name: "deb", kind: .wsl, target: "Debian")])
        let rows = OnboardingPlaces.places(distributions: ["Debian", "docker-desktop", "Ubuntu"], running: ["Ubuntu"], docker: .windowsContainers,
                                           sshHosts: ["box"], conf: conf)
        #expect(rows.map(\.id) == ["windows", "wsl:Debian", "wsl:Ubuntu", "docker", "ssh:box"])
        #expect(rows[1].record == "deb" && OnboardingPlaces.record(for: rows[1]) == nil)
        #expect(OnboardingPlaces.record(for: rows[2]) == RemotesConf.Record(name: "Ubuntu", kind: .wsl, target: "Ubuntu"))
        #expect(!rows[0].enabled && !rows[3].enabled)
    }

    @Test func placesCalledTheSameAddRecordsOfTheirOwnNames() {
        let conf = RemotesConf(records: [RemotesConf.Record(name: "ubuntu", kind: .ssh, target: "far")])
        let rows = OnboardingPlaces.places(distributions: ["ubuntu"], running: [], docker: .containers([.init(name: "ubuntu", image: "")]),
                                           sshHosts: ["ubuntu-docker"], conf: conf)
        #expect(rows.dropFirst().map(\.record) == ["ubuntu-wsl", "ubuntu-docker", "ubuntu-docker-ssh"])
    }
}

struct DialogRowsTests {
    @Test func arrowsChangeTheFocusedRowAndLeaveTheButtonsTheirKeysOnceFocusMovesPastTheRows() {
        var rows = DialogRows([
            AppDialog.Row(id: "mode", kind: .segments, label: "Mode", options: ["a", "b"], value: -1),
            AppDialog.Row(id: "win", kind: .check, label: "Windows", value: 1, enabled: false),
            AppDialog.Row(id: "box", kind: .check, label: "box"),
        ])
        #expect(rows.press(.right) == .changed(0))
        #expect(rows.press(.right) == .changed(0) && rows.values["mode"] == 1)
        #expect(rows.press(.down) == .moved && rows.focus == 2)
        #expect(rows.press(.space) == .changed(2) && rows.values["box"] == 1)
        #expect(rows.press(.down) == .moved && rows.focus == nil)
        #expect(rows.press(.left) == .unhandled && rows.press(.tab) == .unhandled && rows.press(.space) == .unhandled)
        #expect(rows.press(.up) == .moved && rows.focus == 2)
        #expect(rows.set(1, 0) == .unhandled)
        var now = rows.rows
        now[2].hidden = true
        rows.replace(now)
        #expect(rows.focus == 0 && rows.set(2, 0) == .unhandled)
        #expect(rows.press(.down) == .moved && rows.focus == nil)
    }
}

struct OnboardingLookTests {
    @Test func switchingTheModeKeepsBothThemesAndFollowWindowsPreviewsTheOnePicked() {
        let themes = ["Light A", "Dark B"]
        var look = OnboardingLook(appearance: Appearance(), points: NativeMenu.defaultPoints, density: .standard)
        #expect(look.mode == .oneTheme)
        func set(_ id: String, _ value: Int) {
            var row = look.rows(themes: themes).first { $0.id == id }!
            row.value = value
            look = look.setting(row, themes: themes)
        }
        set("mode", OnboardingLook.Mode.followWindows.rawValue)
        #expect(look.rows(themes: themes).map(\.hidden) == [false, false, false, false, false])
        set("theme", 1)
        set("darkTheme", 2)
        #expect(look.shown(after: "darkTheme").appearance.alwaysDark && look.shown(after: "darkTheme").appearance.darkTheme == "Dark B")
        set("mode", OnboardingLook.Mode.alwaysDark.rawValue)
        #expect(look.rows(themes: themes)[1].value == 2 && look.rows(themes: themes)[2].hidden)
        set("mode", OnboardingLook.Mode.oneTheme.rawValue)
        #expect(look.rows(themes: themes)[1].value == 1)
        set("mode", OnboardingLook.Mode.followWindows.rawValue)
        #expect(look.appearance.theme == "Light A" && look.appearance.darkTheme == "Dark B")
    }
}

struct OnboardingSetUpLineTests {
    @Test func anSshHostThatWouldAskForAKeyOrAPasswordSaysWhatToDoAndKeepsItsRecord() {
        let host = OnboardingPlaces.Place(id: "ssh:box", label: "box", detail: "", kind: .ssh, record: "box")
        let key = OnboardingPlaces.setUpLine(host, recordAdded: true, exitCode: 255, errors: "Host key verification failed.")
        #expect(key.contains("host key is not trusted") && key.contains("record stays"))
        let password = OnboardingPlaces.setUpLine(host, recordAdded: false, exitCode: 255, errors: "box: Permission denied (publickey,password).")
        #expect(password.contains("key login") && !password.contains("record stays"))
        #expect(OnboardingPlaces.setUpLine(host, recordAdded: true, exitCode: 4, errors: "").contains("next log in"))
    }
}
