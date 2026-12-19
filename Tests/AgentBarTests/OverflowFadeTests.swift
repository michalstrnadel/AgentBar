import Testing
@testable import AgentBar

@Suite struct OverflowFadeTests {
    @Test func fitsShowsNeither() {
        let e = OverflowFade.edges(offset: 0, visible: 300, content: 280)
        #expect(!e.top && !e.bottom)
    }
    @Test func atTopWithMoreBelow() {
        let e = OverflowFade.edges(offset: 0, visible: 300, content: 500)
        #expect(!e.top && e.bottom)
    }
    @Test func midwayShowsBoth() {
        let e = OverflowFade.edges(offset: 100, visible: 300, content: 500)
        #expect(e.top && e.bottom)
    }
    @Test func atBottomShowsTopOnly() {
        let e = OverflowFade.edges(offset: 200, visible: 300, content: 500)
        #expect(e.top && !e.bottom)
    }
    @Test func subPixelSlackIgnored() {
        let e = OverflowFade.edges(offset: 0.5, visible: 300, content: 300.8)
        #expect(!e.top && !e.bottom)
    }
}
