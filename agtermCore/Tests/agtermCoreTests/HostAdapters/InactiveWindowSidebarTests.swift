import Testing
@testable import agtermCore

struct InactiveWindowSidebarTests {
    @Test func onlyTheFrontmostOfSeveralWindowsShowsItsSidebar() {
        #expect(InactiveWindowSidebar.shows(visible: true, activeOnly: true, frontmost: true, openWindows: 2))
        #expect(!InactiveWindowSidebar.shows(visible: true, activeOnly: true, frontmost: false, openWindows: 2))
    }

    @Test func aLoneWindowAndTheSettingOffShowItEverywhere() {
        #expect(InactiveWindowSidebar.shows(visible: true, activeOnly: true, frontmost: false, openWindows: 1))
        #expect(InactiveWindowSidebar.shows(visible: true, activeOnly: false, frontmost: false, openWindows: 3))
    }

    @Test func aHiddenSidebarStaysHidden() {
        #expect(!InactiveWindowSidebar.shows(visible: false, activeOnly: true, frontmost: true, openWindows: 2))
        #expect(!InactiveWindowSidebar.shows(visible: false, activeOnly: false, frontmost: true, openWindows: 1))
    }

    @Test func anotherWindowComingForwardBringsTheSidebarBack() {
        #expect(InactiveWindowSidebar.reshows(activeOnly: true, frontmostChanged: true))
        #expect(!InactiveWindowSidebar.reshows(activeOnly: true, frontmostChanged: false))
        #expect(!InactiveWindowSidebar.reshows(activeOnly: false, frontmostChanged: true))
    }
}
