import ArgumentParser
import Foundation
import agtermCore
#if os(Windows)
import WinSDK
#endif

/// RemoteExec runs a program with this console after setting its variables: a client's attach to a Windows host, where cmd
/// cannot carry the attach's words (`RemoteWindowsLine`). Hidden, as only that line calls it.
struct RemoteExec: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: RemoteWindowsLine.execCommand, shouldDisplay: false)

    @Option(name: .customLong("set"), help: "NAME=value to set first; an empty value unsets NAME.")
    var assignments: [String] = []
    @Argument(parsing: .postTerminator)
    var argv: [String]

    func validate() throws {
        guard !argv.isEmpty else { throw ValidationError("remote-exec needs a program after --") }
        guard assignments.allSatisfy({ ($0.firstIndex(of: "=") ?? $0.startIndex) != $0.startIndex }) else {
            throw ValidationError("--set takes NAME=value")
        }
    }

    func run() throws {
        #if os(Windows)
        throw ExitCode(Self.run(RemoteWindowsLine.localAttach(argv), assignments: assignments))
        #else
        throw ValidationError("remote-exec runs on Windows only")
        #endif
    }

    #if os(Windows)
    private static func wide(_ value: String) -> [WCHAR] { Array(value.utf16) + [0] }

    static func run(_ argv: [String], assignments: [String]) -> Int32 {
        for assignment in assignments {
            let split = assignment.firstIndex(of: "=")!
            let value = String(assignment[assignment.index(after: split)...])
            _ = value.isEmpty ? SetEnvironmentVariableW(wide(String(assignment[..<split])), nil)
                : SetEnvironmentVariableW(wide(String(assignment[..<split])), wide(value))
        }
        // the child takes Ctrl+C and Ctrl+Break; this process only waits for it
        SetConsoleCtrlHandler(nil, true)
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var info = PROCESS_INFORMATION()
        var commandLine = wide(argv.map(WindowsCommandLine.quoted).joined(separator: " "))
        guard CreateProcessW(wide(argv[0]), &commandLine, nil, nil, true, 0, nil, nil, &startup, &info) else {
            FileHandle.standardError.write(Data("agtermctl: could not start \(argv[0]): error \(GetLastError())\n".utf8))
            return 127
        }
        CloseHandle(info.hThread)
        WaitForSingleObject(info.hProcess, INFINITE)
        var code: DWORD = 1
        GetExitCodeProcess(info.hProcess, &code)
        CloseHandle(info.hProcess)
        return Int32(bitPattern: code)
    }
    #endif
}
