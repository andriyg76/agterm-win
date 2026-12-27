import Testing
@testable import AgtermWinKit

struct HandOverClientTests {
    @Test func onlyAgtermServersOwnConsoleIsTheServers() {
        #expect(HandOverClient.isServer(#"C:\Users\Jo Smith\.local\lib\agterm-server\agterm-server.exe"#))
        #expect(HandOverClient.isServer(#"C:\Program Files\agterm-server\AGTERM-SERVER.EXE"#))
        #expect(HandOverClient.isServer("C:/Users/jo/.local/lib/agterm-server/agterm-server.exe"))
        #expect(!HandOverClient.isServer(#"C:\Users\jo\.local\lib\agterm-server\agtermctl.exe"#))
        #expect(!HandOverClient.isServer(#"C:\Windows\System32\cmd.exe"#))
        #expect(!HandOverClient.isServer(#"C:\tools\agterm-server.exe.old-1765000000"#))
        #expect(!HandOverClient.isServer(""))
    }
}
