import Foundation
import AgtermWinKit
import Testing
import agtermCore

struct WSLServerEnsureTests {
    @Test func missingInstallTriggersInstall() {
        #expect(WSLServerEnsure.plan(health: .missingInstall, expectedVersion: "0.44.1")
            == .install(reason: "agterm-server is not installed in this distribution"))
    }

    @Test func matchingReadyConnects() {
        #expect(WSLServerEnsure.plan(health: .ready(installedVersion: "0.44.1"), expectedVersion: "0.44.1") == .connect)
    }

    @Test func stoppedMatchingVersionStartsService() {
        #expect(WSLServerEnsure.plan(health: .serviceStopped(installedVersion: "0.44.1"), expectedVersion: "0.44.1")
            == .startServiceThenConnect)
    }

    @Test func aDifferentVersionAsksByDefault() {
        let older = WSLServerEnsure.plan(health: .ready(installedVersion: "0.43.0-agw"), expectedVersion: "0.44.1-agw")
        #expect(older == .askVersion(ServerVersionQuestion(installed: "0.43.0-agw", expected: "0.44.1-agw", defaultUpdate: true, running: true)))
        let suffix = WSLServerEnsure.plan(health: .serviceStopped(installedVersion: "0.44.1-agw.1"), expectedVersion: "0.44.1-agw.pre1")
        #expect(suffix == .askVersion(ServerVersionQuestion(installed: "0.44.1-agw.1", expected: "0.44.1-agw.pre1", defaultUpdate: nil,
                                                            running: false)))
    }

    @Test func alwaysReplaceInstallsADifferentVersion() {
        #expect(WSLServerEnsure.plan(health: .ready(installedVersion: "0.45.0-agw"), expectedVersion: "0.44.1-agw", policy: .replace)
            == .install(reason: "agterm-server 0.45.0-agw is installed; updating to 0.44.1-agw"))
    }

    @Test func updateOlderKeepsAServerItWouldNotReplace() {
        #expect(WSLServerEnsure.plan(health: .ready(installedVersion: "0.45.0-agw"), expectedVersion: "0.44.1-agw", policy: .older) == .connect)
        #expect(WSLServerEnsure.plan(health: .serviceStopped(installedVersion: "0.44.1-agw.1"), expectedVersion: "0.44.1-agw.2", policy: .older)
            == .startServiceThenConnect)
        #expect(WSLServerEnsure.plan(health: .ready(installedVersion: "0.43.0-agw"), expectedVersion: "0.44.1-agw", policy: .older)
            == .install(reason: "agterm-server 0.43.0-agw is installed; updating to 0.44.1-agw"))
    }

    @Test func theAnswerPicksInstallOrTheInstalledServer() {
        let question = ServerVersionQuestion(installed: "0.45.0-agw", expected: "0.44.1-agw", defaultUpdate: nil, running: false)
        #expect(question.action(update: false) == .startServiceThenConnect)
        #expect(question.action(update: true) == .install(reason: "agterm-server 0.45.0-agw is installed; updating to 0.44.1-agw"))
    }

    @Test func theQuestionNamesBothVersionsAndDefaultsToUpdatingAnOlderServer() {
        let dialog = ServerVersionQuestion(installed: "0.44.0-agw", expected: "0.45.0-agw", defaultUpdate: true, running: true).dialog(label: "WSL Ubuntu")
        #expect(dialog.message?.contains("agterm-server 0.44.0-agw installed; this agterm-win ships 0.45.0-agw. The installed server is older.") == true)
        #expect(dialog.hasDefault && dialog.defaultIndex == 0 && dialog.cancelIndex == -1)
        #expect(dialog.choices?.choices.map(\.id) == ["ask", "replace", "older"] && dialog.choices?.checked == ["ask"])
        #expect(dialog.classicChoice == 0)
    }

    @Test func aDifferentSuffixHasNoDefaultButton() {
        let dialog = ServerVersionQuestion(installed: "0.45.0-agw.1", expected: "0.45.0-agw.pre1", defaultUpdate: nil, running: true)
            .dialog(label: "WSL Ubuntu")
        #expect(dialog.message?.contains("They are different builds (-agw.1 and -agw.pre1).") == true)
        #expect(!dialog.hasDefault && dialog.defaultIndex == -1)
        let ask = dialog.ask(id: "app-1")
        #expect(ask.defaultID == nil && ask.form == .choices(dialog.choices!))
    }

    @Test func theAnswerCarriesTheChoiceAndTheSettingFromNowOn() {
        let dialog = ServerVersionQuestion(installed: "0.46.0-agw", expected: "0.45.0-agw", defaultUpdate: nil, running: true).dialog(label: "WSL Ubuntu")
        let keep = ServerVersionQuestion.answer(dialog.classicAnswer(picked: 1, choice: 2))
        #expect(keep?.update == false && keep?.policy == .older)
        let update = ServerVersionQuestion.answer(dialog.answer(ControlAskResult(result: .answered, id: "update", selected: ["replace"])))
        #expect(update?.update == true && update?.policy == .replace)
        #expect(ServerVersionQuestion.answer(dialog.classicAnswer(picked: -1)) == nil)
    }

    @Test func unreachableRefuses() {
        #expect(WSLServerEnsure.plan(health: .distributionUnreachable("wsl.exe exited 1"), expectedVersion: "0.44.1")
            == .refuse("WSL distribution is not reachable: wsl.exe exited 1"))
    }

    @Test func aFailedInstallIsAnErrorOfferingInstallAndTheLog() {
        let failed = WSLServerEnsure.installNotice(exitCode: 1, error: nil, label: "WSL Ubuntu", source: "Ubuntu")
        #expect(failed == NoticeBar.Message(source: "Ubuntu", text: "WSL Ubuntu: install exited 1. See agterm-win.log.", severity: .error,
                                            actions: [.install, .openLog]))
        #expect(WSLServerEnsure.installNotice(exitCode: 0, error: "no network", label: "WSL Ubuntu", source: "Ubuntu").severity == .error)
        #expect(WSLServerEnsure.installNotice(exitCode: 3, error: nil, label: "WSL Ubuntu", source: "Ubuntu").severity == .info)
        #expect(WSLServerEnsure.installNotice(exitCode: 0, error: nil, label: "WSL Ubuntu", source: "Ubuntu").actions.isEmpty)
    }

    @Test func anInstallLeftForTheUserManagerOffersARestart() {
        let notice = WSLServerEnsure.installNotice(exitCode: 4, error: nil, label: "WSL Ubuntu", source: "Ubuntu")
        #expect(notice.severity == .error && notice.actions == [.restartDistribution, .openLog])
        #expect(WSLServerEnsure.installNotice(exitCode: 4, error: "no network", label: "WSL Ubuntu", source: "Ubuntu").actions == [.install, .openLog])
    }

    @Test func aColdDistributionIsWaitedForButAHiddenBusIsNot() {
        #expect(WSLServerEnsure.waitsForUserManager(.notRunning, elapsed: 29, hiddenFor: 0))
        #expect(!WSLServerEnsure.waitsForUserManager(.notRunning, elapsed: 30, hiddenFor: 0))
        #expect(WSLServerEnsure.waitsForUserManager(.busHidden, elapsed: 3, hiddenFor: 3))
        #expect(!WSLServerEnsure.waitsForUserManager(.busHidden, elapsed: 8, hiddenFor: 5))
        #expect(!WSLServerEnsure.waitsForUserManager(.ready, elapsed: 0, hiddenFor: 0))
        #expect(!WSLServerEnsure.waitsForUserManager(.unreachable, elapsed: 0, hiddenFor: 0))
    }

    @Test func onlyAFailedInstallIsRetried() {
        #expect(WSLServerEnsure.retriesInstall(WSLServerEnsure.installNotice(exitCode: 1, error: nil, label: "WSL Ubuntu", source: "Ubuntu"), manager: .ready))
        #expect(!WSLServerEnsure.retriesInstall(WSLServerEnsure.installNotice(exitCode: 4, error: nil, label: "WSL Ubuntu", source: "Ubuntu"), manager: .ready))
        #expect(!WSLServerEnsure.retriesInstall(WSLServerEnsure.installNotice(exitCode: 0, error: nil, label: "WSL Ubuntu", source: "Ubuntu"), manager: .ready))
        #expect(!WSLServerEnsure.retriesInstall(WSLServerEnsure.installNotice(exitCode: 1, error: nil, label: "WSL Ubuntu", source: "Ubuntu"), manager: .unreachable))
    }

    @Test(arguments: [(Int32(0), UserManagerState.ready), (3, .notRunning), (4, .busHidden), (64, .busHidden), (127, .busHidden)])
    func aHealExitReadsAsTheManagerItLeaves(_ exit: Int32, _ state: UserManagerState) {
        #expect(WSLServerEnsure.healedState(exitCode: exit) == state)
    }
}
