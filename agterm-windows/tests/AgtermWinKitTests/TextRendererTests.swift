import AgtermWinKit
import Testing

struct TextRendererTests {
    @Test func theSwitchRoutesOnlyTextPagesToTheNativeRenderer() {
        let native = TextRenderer.chosen(["AGTERM_TEXT_RENDERER": " Native "])
        #expect(native.draws(.text))
        #expect(!native.draws(.markdown))
        #expect(!native.draws(.text, file: "C:/work/fix.patch"))
        #expect(!TextRenderer.chosen(["AGTERM_TEXT_RENDERER": "web"]).draws(.text))
        #expect(TextRenderer.chosen(["AGTERM_TEXT_RENDERER": "bogus"]) == TextRenderer.standard)
    }
}
