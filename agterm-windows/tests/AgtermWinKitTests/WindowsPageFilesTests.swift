import AgtermWinKit
import Foundation
import Testing

struct WindowsPageFilesTests {
    @Test func aWaitAndAPasteReadBack() {
        #expect(WindowsPageFiles.message(fromJSON: #"{"agtermFilesWait":3}"#) == .wait(3))
        #expect(WindowsPageFiles.message(fromJSON: #"{"agtermFilesGesture":"paste"}"#) == .gesture(.paste, x: nil, y: nil, paths: []))
    }

    @Test func aDropCarriesItsPointAndTheShimsPaths() {
        let json = #"{"agtermPaths":["C:\\in\\a b.txt","C:\\in\\c.png"],"message":{"agtermFilesGesture":"drop","x":12.5,"y":40}}"#
        #expect(WindowsPageFiles.message(fromJSON: json) == .gesture(.drop, x: 12.5, y: 40, paths: [#"C:\in\a b.txt"#, #"C:\in\c.png"#]))
    }

    @Test func aBridgeRequestOrAnUnknownGestureIsNotOne() {
        #expect(WindowsPageFiles.message(fromJSON: #"{"agtermBridge":7,"request":{"cmd":"tree"}}"#) == nil)
        #expect(WindowsPageFiles.message(fromJSON: #"{"agtermFilesGesture":"cut"}"#) == nil)
        #expect(WindowsPageFiles.message(fromJSON: "not json") == nil)
    }

    @Test func aDeliveryHandsThePathsAndOnlyADropItsPoint() {
        #expect(WindowsPageFiles.deliverScript(id: 2, paths: [#"C:\a.txt"#], kind: .drop, x: 1.5, y: 2.5)
            == #"window.__agtermFilesReply(2, null, {"kind":"drop","paths":["C:\\a.txt"],"x":1.5,"y":2.5});"#)
        #expect(WindowsPageFiles.deliverScript(id: 4, paths: ["/srv/b"], kind: .paste, x: 1, y: 2)
            == #"window.__agtermFilesReply(4, null, {"kind":"paste","paths":["/srv/b"]});"#)
        #expect(WindowsPageFiles.retireScript(id: 5, reason: WindowsPageFiles.changed) == #"window.__agtermFilesReply(5, "document changed", null);"#)
    }
}
