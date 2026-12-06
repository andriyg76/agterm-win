import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct KeyMappingSettingsTests {
    @Test func theFolderResolvesAsMacOSResolvesIt() throws {
        let home = URL(fileURLWithPath: "/home/user")
        var settings = KeyMappingSettings()
        #expect(settings.directory(stateDir: nil, home: home).path.hasSuffix(".config/agterm"))
        #expect(settings.directory(stateDir: "/state", home: home).lastPathComponent == "config")
        settings.configDirectory = "/mine"
        #expect(settings.directory(stateDir: "/state", home: home).path == "/mine")
        settings.terminalInputSource = "04090409"
        let decoded = try JSONDecoder().decode(NativeSettings.self, from: Data(#"{"keyMapping": {"configDirectory": "/mine", "terminalInputSource": "04090409"}}"#.utf8))
        #expect(decoded.keyMapping == settings)
        #expect(try JSONDecoder().decode(NativeSettings.self, from: Data("{}".utf8)).keyMapping == KeyMappingSettings())
    }

    @Test func theLayoutModeIsLockUnlessAKnownOtherModeIsSaved() throws {
        let read = { (json: String) in try JSONDecoder().decode(NativeSettings.self, from: Data(json.utf8)).keyMapping }
        #expect(try read(#"{"keyMapping": {"terminalInputSource": "04090409"}}"#).effectiveInputSourceMode == .lock)
        #expect(try read(#"{"keyMapping": {"inputSourceMode": "switchOnFocus"}}"#).effectiveInputSourceMode == .switchOnFocus)
        #expect(try read(#"{"keyMapping": {"inputSourceMode": "later"}}"#).effectiveInputSourceMode == .lock)
    }

    @Test func aLayoutIsNamedByItsHandleInHex() {
        #expect(KeyMappingSettings.layoutID(0x0409_0409) == "04090409")
        // a variant layout's handle is sign-extended on 64-bit Windows
        #expect(KeyMappingSettings.layoutID(UInt(bitPattern: Int(Int32(bitPattern: 0xF002_0409)))) == "F0020409")
    }

    @Test func aDiagnosticReadsAsTheTabListsIt() {
        #expect(KeyMappingSettings.diagnosticLine(KeymapDiagnostic(line: 3, message: "unknown verb")) == "line 3: unknown verb")
        #expect(KeyMappingSettings.diagnosticLine(KeymapDiagnostic(line: 0, message: "two binds collide")) == "two binds collide")
    }
}
