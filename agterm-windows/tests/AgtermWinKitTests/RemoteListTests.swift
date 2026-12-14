import AgtermWinKit
import Testing
import agtermCore

struct RemoteListTests {
    private let commands = RemotesConf.parse("""
    [remote.this-pc]
    ssh = 'agterm@127.0.0.1'

    [remote.Ubuntu]
    wsl = 'Ubuntu'

    [remote.box]
    ssh = 'me@box.lan'

    [remote.run]
    cmd = 'cmd.exe /d /c'
    """).conf.commands().commands

    @Test func everyRecordIsListedInFileOrderByItsName() {
        let list = NativeControl.remoteList(commands, selfNames: ["this-pc"])
        #expect(list.entries.map(\.destination) == ["this-pc", "Ubuntu", "box", "run"])
        #expect(list.entries.map(\.label) == ["this-pc", "Ubuntu", "box", "run"])
        #expect(list.entries.map(\.isSelf) == [true, nil, nil, nil])
    }

    @Test func onlySshRecordsAreJudgedForThisPC() {
        #expect(NativeControl.sshTargets(commands) == ["this-pc": "agterm@127.0.0.1", "box": "me@box.lan"])
    }

    @Test func loopbackOnTheSshdPortIsThisPCAndAForwardedPortIsNot() {
        let identity = RemoteSelf.Identity(names: ["BUILD-PC"], addresses: ["10.0.0.5"], ports: [22])
        #expect(RemoteSelf.isSelf(RemoteSelf.Target(host: "127.0.0.1", port: 22), identity: identity))
        #expect(RemoteSelf.isSelf(RemoteSelf.Target(host: "build-pc", port: 22), identity: identity))
        #expect(!RemoteSelf.isSelf(RemoteSelf.Target(host: "127.0.0.1", port: 2222), identity: identity))
        #expect(!RemoteSelf.isSelf(RemoteSelf.Target(host: "box.lan", port: 22, addresses: ["10.0.0.9"]), identity: identity))
    }
}
