import Foundation
import Testing
import AgtermWinKit

struct WindowsPageInsertTests {
    @Test func returnIsAKeyDownWithItsTextThenAKeyUp() throws {
        let keys = WindowsPageInsert.returnKeys
        #expect(keys.method == "Input.dispatchKeyEvent")
        let events = try keys.params.map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
        #expect(events.map { $0["type"] as? String } == ["keyDown", "keyUp"])
        #expect(events.allSatisfy { $0["key"] as? String == "Enter" && $0["windowsVirtualKeyCode"] as? Int == 13 })
        #expect(events[0]["text"] as? String == "\r")
        #expect(events[1]["text"] == nil)
    }
}
