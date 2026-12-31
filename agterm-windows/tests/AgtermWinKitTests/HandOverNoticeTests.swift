import AgtermWinKit
import Testing

struct HandOverNoticeTests {
    @Test func theBannerNamesWhyAndOpensWindowsSettings() {
        let xml = HandOverNotice.toast(held: true)
        #expect(xml.contains("<text>A program opened in Windows&apos; console</text>"))
        #expect(xml.contains("agterm-server already serves this PC&apos;s sessions"))
        #expect(xml.contains("launch=\"ms-settings:developers\""))
        #expect(xml.contains("arguments=\"ms-settings:developers\""))
        #expect(!xml.contains("'"))
    }

    @Test func aStateFolderAgtermCannotUseIsNotBlamedOnTheServer() {
        let xml = HandOverNotice.toast(held: false)
        #expect(xml.contains("agterm could not use its state folder"))
        #expect(!xml.contains("agterm-server"))
    }
}
