// agterm-ssh: the forced command of an ssh key in authorized_keys, so an upstream agterm on a Mac reaches agterm-win's
// Live sessions; SshCommandShim says what it runs.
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
let environment = ProcessInfo.processInfo.environment
let shell = environment["ComSpec"] ?? #"C:\Windows\System32\cmd.exe"#
guard let line = environment["SSH_ORIGINAL_COMMAND"] else { exit(run(shell, SshCommandShim.commandLine([shell]))) }
switch SshCommandShim.plan(line) {
case .agtermctl(let arguments):
    let agtermctl = ownDirectory().appendingPathComponent("agtermctl.exe").path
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
