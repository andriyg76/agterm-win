import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// WindowsHookLauncher starts one hidden cmd.exe per event, as agterm-linux's launcher starts /bin/sh: the event JSON on
/// stdin, output discarded, and the exit reported on the main thread after stdin closes and the child ends.
@MainActor
final class WindowsHookLauncher: HookLauncher {
    func launch(entry: HookEntry, event: ControlEvent,
                onDeliveryFailure: @escaping @MainActor @Sendable (String) -> Void,
                onExit: @escaping @MainActor @Sendable (Int32) -> Void) throws -> Int32 {
        let environment = NativeHooks.environment(event: event, socket: NativeApp.socketPath, stateDirectory: NativeApp.stateDirectory.path,
                                                  cliDirectory: Bundle.main.executableURL?.deletingLastPathComponent().path,
                                                  base: ProcessInfo.processInfo.environment)
        let comSpec = environment.first { $0.key.uppercased() == "COMSPEC" }?.value
        let process = try HiddenProcess(commandLine: NativeHooks.commandLine(entry.command, comSpec: comSpec), captureErrors: false,
                                        environment: environment)
        let data = try JSONEncoder().encode(event) + Data("\n".utf8)
        let pid = process.processID
        Thread { _ = process.readToEnd() }.start()
        Thread {
            // a hook that exits without reading its event breaks the pipe; its exit status is the outcome
            process.write(data)
            process.closeInput()
            process.waitUntilExit()
            let status = process.terminationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated { onExit(status) } }
        }.start()
        return pid
    }
}
