import Testing
@testable import agtermCore

struct WirePathTests {
    @Test(arguments: [
        (#"C:\Users\me\x"#, "/C:/Users/me/x"),
        ("C:/Users/me/x", "/C:/Users/me/x"),
        (#"C:\"#, "/C:/"),
        (#"\\server\share\x"#, "//server/share/x"),
        (#"src\x"#, #"src\x"#),
        (#"/home/me/a\b"#, #"/home/me/a\b"#),
    ])
    func aWindowsHostSendsSlashPaths(_ local: String, _ wire: String) {
        #expect(WirePath.wire(windows: local) == wire)
    }

    @Test(arguments: [
        ("/C:/Users/me/x", #"C:\Users\me\x"#),
        ("/C:", #"C:\"#),
        ("//server/share/x", #"\\server\share\x"#),
        ("/home/me/x", "/home/me/x"),
        ("C:/Users/me/x", "C:/Users/me/x"),
        ("src/x", "src/x"),
    ])
    func aWindowsHostReadsWirePaths(_ wire: String, _ local: String) {
        #expect(WirePath.local(windows: wire) == local)
    }

    @Test
    func aRequestsPathArgumentsChangeFormAndNothingElse() {
        var args = ControlArgs()
        args.cwd = "/C:/src"
        args.name = "/C:/x"
        let request = ControlRequest(cmd: .sessionNew, target: "/C:/y", args: args)
        let local = request.mappingPaths { WirePath.local(windows: $0) }
        #expect(local.args?.cwd == #"C:\src"#)
        #expect(local.target == "/C:/y")
        #expect(local.args?.name == "/C:/x")
        args.review = ControlReviewArgs(open: ReviewOpenRequest(kind: .document, file: "/C:/r/plan.md", path: "/C:/r/plan.md", cards: "/C:/r/c.json"))
        let review = ControlRequest(cmd: .reviewOpen, target: "active", args: args).mappingPaths { WirePath.local(windows: $0) }.args?.review?.open
        #expect(review?.file == #"C:\r\plan.md"# && review?.cards == #"C:\r\c.json"#)
    }
}
