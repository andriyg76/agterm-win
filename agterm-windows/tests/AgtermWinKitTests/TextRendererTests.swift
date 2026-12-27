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

    @Test func markdownGoesToWebView2WhileAScreenReaderRuns() {
        #expect(TextRenderer.markdown([:], screenReader: false) == .native)
        #expect(TextRenderer.markdown([:], screenReader: true) == .web)
        // the variable wins either way; an unknown value is no choice
        #expect(TextRenderer.markdown(["AGTERM_MARKDOWN_RENDERER": " Native "], screenReader: true) == .native)
        #expect(TextRenderer.markdown(["AGTERM_MARKDOWN_RENDERER": "web"], screenReader: false) == .web)
        #expect(TextRenderer.markdown(["AGTERM_MARKDOWN_RENDERER": "bogus"], screenReader: true) == .web)
    }
}
