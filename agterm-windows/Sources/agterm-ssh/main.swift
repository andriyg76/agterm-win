// agterm-ssh: Windows OpenSSH's DefaultShell, so any client reaches this host as a POSIX one: agterm-win's Live sessions
// through agterm-win's copy, agterm-server-win's through the server's (#608); SshCommandShim says what it runs. sshd starts
// it per session as `agterm-ssh.exe -c <command>`, as does a remotes.conf record naming it with `-c {cmd}`. A key's forced command
// gets SSH_ORIGINAL_COMMAND instead, but OpenSSH_for_Windows 9.5 hands every session multiplexed over one connection the
// first session's command, and a Mac multiplexes its remote window's commands (#331).
import AgtermWinKit
import Foundation
import WinSDK

func wide(_ value: String) -> [WCHAR] { Array(value.utf16) + [0] }

/// run starts `argv` (or `line` as given) with this process's console and standard handles and returns its exit code.
func run(_ application: String, _ line: String) -> Int32 {
    var startup = STARTUPINFOW()
    startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
    var info = PROCESS_INFORMATION()
    var commandLine = wide(line)
    guard CreateProcessW(wide(application), &commandLine, nil, nil, true, 0, nil, nil, &startup, &info) else {
        FileHandle.standardError.write(Data("agterm-ssh: could not start \(application): error \(GetLastError())\n".utf8))
        return 127
    }
    CloseHandle(info.hThread)
    WaitForSingleObject(info.hProcess, INFINITE)
    var code: DWORD = 1
    GetExitCodeProcess(info.hProcess, &code)
    CloseHandle(info.hProcess)
    return Int32(bitPattern: code)
}

func ownDirectory() -> URL {
    var buffer = [WCHAR](repeating: 0, count: 32_768)
    let length = GetModuleFileNameW(nil, &buffer, DWORD(buffer.count))
    return URL(fileURLWithPath: String(decoding: buffer[..<Int(length)], as: UTF16.self)).deletingLastPathComponent()
}

// the child takes Ctrl+C and Ctrl+Break; this process only waits for it
SetConsoleCtrlHandler(nil, true)
let own = ownDirectory()
// the server's copy sits in its lib folder beside agterm-server-win.exe; outside a pane nothing else names its socket
if FileManager.default.fileExists(atPath: own.appendingPathComponent("agterm-server-win.exe").path) {
    let state = own.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("state/agterm-server")
    let path = (state.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? state.path).replacingOccurrences(of: "/", with: "\\")
    _ = SetEnvironmentVariableW(wide("AGTERM_STATE_DIR"), wide(path))
}
let environment = ProcessInfo.processInfo.environment
let shell = environment["ComSpec"] ?? #"C:\Windows\System32\cmd.exe"#
let arguments = CommandLine.arguments
let passed = arguments.count >= 3 && ["-c", "/c"].contains(arguments[1]) ? arguments.dropFirst(2).joined(separator: " ") : nil
guard let line = passed ?? environment["SSH_ORIGINAL_COMMAND"] else { exit(run(shell, SshCommandShim.commandLine([shell]))) }
switch SshCommandShim.plan(line) {
case .agtermctl(let arguments):
    let agtermctl = own.appendingPathComponent("agtermctl.exe").path
    exit(run(agtermctl, SshCommandShim.commandLine([agtermctl] + arguments)))
case .program(let executable, let arguments, let assignments):
    for assignment in assignments {
        let split = assignment.firstIndex(of: "=")!
        let value = String(assignment[assignment.index(after: split)...])
        _ = value.isEmpty ? SetEnvironmentVariableW(wide(String(assignment[..<split])), nil)
            : SetEnvironmentVariableW(wide(String(assignment[..<split])), wide(value))
    }
    exit(run(executable, SshCommandShim.commandLine([executable] + arguments)))
case .exit(let code):
    exit(code)
case .passthrough:
    exit(run(shell, SshCommandShim.commandLine([shell]) + " /c " + line))
}
