import AgtermWinKit
import Foundation
import agtermCore

/// OnboardingSetUp installs agterm-server on one place the onboarding's places step picked, through the one install
/// Session ▸ Remote runs (`agtermctl server install`), and says in one line how it went.
enum OnboardingSetUp {
    /// installTimeout bounds one install: a host that never answers ends with a line instead of holding the rest.
    static let installTimeout = 600.0

    nonisolated static func install(_ place: OnboardingPlaces.Place, configDirectory: URL, agtermctl: String) -> String {
        guard let name = place.record else { return "\(place.label): nothing to install" }
        var added = false
        if let record = OnboardingPlaces.record(for: place) {
            do {
                try RemoteCommands.add(record, configDirectory: configDirectory)
                added = true
            } catch {
                return "\(place.label): not added to remotes.conf, \(error)"
            }
        }
        let commandLine = RemoteHost.commandLine([agtermctl, "server", "install", name, "--if-different", "replace"])
        let process: HiddenProcess
        do {
            process = try HiddenProcess(commandLine: commandLine, captureErrors: true, endsWithApp: true)
        } catch {
            return OnboardingPlaces.setUpLine(place, recordAdded: added, exitCode: nil, errors: String(describing: error))
        }
        process.closeInput()
        let errors = Collected()
        let done = DispatchGroup()
        for (read, into) in [(process.readToEnd, Collected()), (process.readErrorsToEnd, errors)] {
            done.enter()
            DispatchQueue.global().async {
                into.data = read()
                done.leave()
            }
        }
        guard process.waitUntilExit(timeout: installTimeout) else {
            process.terminate()
            _ = done.wait(timeout: .now() + 2)
            return OnboardingPlaces.setUpLine(place, recordAdded: added, exitCode: nil, errors: "did not finish in \(Int(installTimeout / 60)) minutes")
        }
        _ = done.wait(timeout: .now() + 2)
        let code = process.terminationStatus
        let text = String(decoding: errors.data, as: UTF8.self)
        log(.outcome(code == 0), "onboarding: server install \(name) exited \(code)\(text.isEmpty ? "" : ": \(text)")")
        return OnboardingPlaces.setUpLine(place, recordAdded: added, exitCode: code, errors: text)
    }

    private final class Collected: @unchecked Sendable {
        var data = Data()
    }
}
