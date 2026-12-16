import Foundation
import Testing
@testable import agtermCore

// a pairing sshd is a POSIX path to an executable (the Mac's Remote Login alternative, #1204); on Windows it is a
// drive or share path to an .exe (#625), whose rules PairingSshdWindowsPathTests below cover
#if !os(Windows)
@Suite struct PairingSshdTests {
    let dir: URL
    let program: String
    let config: String

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pairing-sshd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        program = dir.appendingPathComponent("sshd").path
        config = dir.appendingPathComponent("sshd_config").path
        FileManager.default.createFile(atPath: program, contents: Data(), attributes: [.posixPermissions: 0o755])
        FileManager.default.createFile(atPath: config, contents: Data("port 2222\n".utf8))
    }

    @Test(arguments: [
        ("", "", "", "choose the sshd program"),
        ("sshd", "", "", "the sshd must be an absolute path"),
        ("/nonexistent/sshd", "", "", "/nonexistent/sshd is not an executable file"),
        ("PROGRAM", "sshd_config", "", "the sshd config must be an absolute path"),
        ("PROGRAM", "/nonexistent/sshd_config", "", "/nonexistent/sshd_config cannot be read"),
        ("PROGRAM", "", "0", "the port must be 1 to 65535"),
        ("PROGRAM", "", "65536", "the port must be 1 to 65535"),
        ("PROGRAM", "", "22a", "the port must be 1 to 65535"),
    ])
    func invalidFieldsSayWhy(programField: String, configField: String, port: String, problem: String) {
        let sshd = PairingSshd(enabled: true, program: programField == "PROGRAM" ? program : programField, config: configField, port: port)
        #expect(sshd.resolved == .invalid(problem))
    }
}
#endif

// agterm-win pairs through a chosen Win32-OpenSSH sshd.exe (#625): its paths are a drive's or a share's, and the
// program is an .exe; the rules are plain string checks, so they run on every platform
@Suite struct PairingSshdWindowsPathTests {
    @Test(arguments: [
        ("C:\\Program Files\\OpenSSH\\sshd.exe", true), ("c:/tools/sshd.exe", true), ("\\\\box\\share\\sshd.exe", true),
        ("sshd.exe", false), ("\\tools\\sshd.exe", false), ("C:tools\\sshd.exe", false), ("/usr/sbin/sshd", false), ("", false),
    ])
    func absoluteMeansADriveOrAShare(path: String, absolute: Bool) {
        #expect(PairingSshd.windowsAbsolute(path) == absolute)
    }

    @Test func aProgramIsAnAbsoluteExeThatExists() {
        let present: (String) -> Bool = { $0 == "C:\\OpenSSH\\sshd.exe" }
        #expect(PairingSshd.windowsProgramProblem("", exists: present) == "choose the sshd program")
        #expect(PairingSshd.windowsProgramProblem("sshd.exe", exists: present) == "the sshd must be an absolute path")
        #expect(PairingSshd.windowsProgramProblem("C:\\OpenSSH\\sshd", exists: present) == "C:\\OpenSSH\\sshd is not an .exe")
        #expect(PairingSshd.windowsProgramProblem("C:\\Other\\sshd.exe", exists: present) == "C:\\Other\\sshd.exe is not an executable file")
        #expect(PairingSshd.windowsProgramProblem("C:\\OpenSSH\\sshd.exe", exists: present) == nil)
    }

    @Test func aConfigIsAnAbsoluteReadableFile() {
        let readable: (String) -> Bool = { $0 == "C:\\ProgramData\\ssh\\sshd_config_2222" }
        #expect(PairingSshd.windowsConfigProblem("sshd_config", readable: readable) == "the sshd config must be an absolute path")
        #expect(PairingSshd.windowsConfigProblem("C:\\missing", readable: readable) == "C:\\missing cannot be read")
        #expect(PairingSshd.windowsConfigProblem("C:\\ProgramData\\ssh\\sshd_config_2222", readable: readable) == nil)
    }
}

#if os(Windows)
// on Windows the shared `resolved` takes these rules (#625)
@Suite struct PairingSshdOnWindowsTests {
    @Test func resolvedTakesWindowsPaths() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pairing-sshd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // native paths (C:\...), as a user types them; URL.path can read /C:/...
        let native: (URL) -> String = { url in url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path }
        let program = native(dir.appendingPathComponent("sshd.exe"))
        let config = native(dir.appendingPathComponent("sshd_config"))
        FileManager.default.createFile(atPath: program, contents: Data())
        FileManager.default.createFile(atPath: config, contents: Data("port 2222\n".utf8))
        #expect(PairingSshd(enabled: true, program: program, config: config, port: "2222").resolved
                == .custom(.init(program: program, config: config, port: 2222)))
        #expect(PairingSshd(enabled: true, program: "/usr/sbin/sshd").resolved == .invalid("the sshd must be an absolute path"))
        #expect(PairingSshd(enabled: false, program: "").resolved == .system)
    }
}
#endif
