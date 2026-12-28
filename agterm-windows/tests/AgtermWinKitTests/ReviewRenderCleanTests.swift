@testable import AgtermWinKit
import Testing

struct ReviewRenderCleanTests {
    @Test func noReferenceToAnotherHostIsLeftButALinkAndNoLineMoves() {
        let page = """
        <!DOCTYPE html><html><head data-agterm-anchor="0">
        <link rel="dns-prefetch" href="//h1.invalid"><link rel=preconnect href=https://h2.invalid>
        <link rel="prefetch
          stylesheet" href="https://h3.invalid/a.css"><link rel=modulepreload href="https://h4.invalid/m.js">
        <meta http-equiv="refresh" content="0;url=https://h5.invalid/">
        <base href="https://h6.invalid/">
        <style>@import url("https://h7.invalid/i.css");
        p { background: url(https://h8.invalid/b.png); content: image-set("https://h9.invalid/c.png" 1x) }
        @font-face { font-family: x; src: url('https://h10.invalid/f.woff') }
        .ok { background: url(data:image/png;base64,AAAA) }</style>
        <style>p { background: u\\72l(https://h11.invalid/e.png) }</style>
        </head><body onload="fetch('https://h12.invalid')">
        <a href="https://link.invalid/doc" ping="https://h13.invalid/p">a link</a>
        <area href="javascript:alert(1)" ping=https://h14.invalid/>
        <form action="https://h15.invalid/f"><button formaction="https://h16.invalid/g">go</button></form>
        <img src="https://h17.invalid/i.png" srcset="https://h18.invalid/i2.png 2x" data-agterm-anchor="1">
        <img src="data:image/png;base64,AAAA" alt=kept>
        <video poster="https://h19.invalid/p.png"><source src="https://h20.invalid/v.mp4"></video>
        <p style="background:url('https://h21.invalid/s.png')" background=https://h22.invalid/t.png>text</p>
        <svg><use href="https://h23.invalid/s.svg#a"/><image xlink:href="https://h24.invalid/i.png"/>
        <feImage href="https://h25.invalid/f.png"/><use href="#local"/><script>fetch("https://h26.invalid")</script></svg>
        <iframe src="https://h27.invalid/" srcdoc="<img src=https://h28.invalid/>"></iframe>
        <object data="https://h29.invalid/o"></object><embed src="https://h30.invalid/e">
        <script>new Image().src = "https://h31.invalid/x"</script>
        </body></html>
        """
        let clean = ReviewRenderClean.clean(page)
        for host in 1...31 { #expect(!clean.contains("h\(host).invalid"), "h\(host).invalid is left") }
        #expect(clean.contains(#"href="https://link.invalid/doc""#))
        #expect(clean.contains("data:image/png;base64,AAAA"))
        #expect(clean.contains(##"href="#local""##))
        #expect(clean.filter { $0 == "\n" }.count == page.filter { $0 == "\n" }.count)
        #expect(clean.components(separatedBy: "data-agterm-anchor=").count == 3)
        #expect(clean.hasPrefix("<!DOCTYPE html>" + ReviewRenderClean.prefetchOff))
    }
}
