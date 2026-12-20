#if os(Windows)
import AgtermLaunchProfiles
import agtermCore
import Foundation

/// ServerProfiles finds what agterm-win offers at launch, then adds the WSL distributions once `wsl.exe` lists them, off
/// the main actor: the first call can wait for the WSL service.
enum ServerProfiles {
    @MainActor
    static func detect(into actions: ServerActions, environment: [String: String]) {
        let exists = { FileManager.default.fileExists(atPath: $0) }
        let powerShell7 = LaunchProfiles.powerShell7(environment: environment, fileExists: exists)
        let gitBash = LaunchProfiles.gitBash(environment: environment, fileExists: exists)
        actions.profiles = LaunchProfiles.available(wslDistributions: [], powerShell7: powerShell7, gitBash: gitBash)
        actions.profilesFile = seededFile(detected: actions.profiles, environment: environment)
        Task.detached { [weak actions] in
            let distributions = wslDistributions(environment: environment)
            guard !distributions.isEmpty else { return }
            await MainActor.run {
                actions?.profiles = LaunchProfiles.available(wslDistributions: distributions, powerShell7: powerShell7, gitBash: gitBash)
            }
        }
    }

    /// seededFile is `profiles.properties` in the config directory agterm-win would use for this account, written as the
    /// commented starter when missing.
    private static func seededFile(detected: [LaunchProfile], environment: [String: String]) -> URL {
        let home = URL(fileURLWithPath: environment["USERPROFILE"] ?? NSHomeDirectory())
        let directory = ConfigPaths.configDirectory(setting: nil, stateDir: environment["AGTERM_STATE_DIR"], home: home)
        let file = LaunchProfiles.path(configDirectory: directory)
        if !FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? Data(LaunchProfiles.template(detected: detected).utf8).write(to: file, options: .withoutOverwriting)
        }
        return file
    }

    /// wslDistributions asks for UTF-8; an older wsl.exe still writes UTF-16LE, whose ASCII names read the same once the
    /// NULs are dropped. Without WSL, or with no distribution, it fails and names none.
    private static func wslDistributions(environment: [String: String]) -> [String] {
        guard LaunchProfiles.wslHasDistributions() else { return [] }
        let wsl = "\(environment["SystemRoot"] ?? #"C:\Windows"#)\\System32\\wsl.exe"
        var environment = environment
        environment["WSL_UTF8"] = "1"
        guard let output = try? ServerProcess.run([wsl, "--list", "--quiet"], environment: environment, timeout: 30),
              output.status == 0 else { return [] }
        return output.stdout.split(whereSeparator: \.isNewline)
            .map { $0.filter { $0 != "\u{FEFF}" && $0 != "\0" } }
            .filter { !$0.isEmpty }
    }
}
#endif
