@testable import agtermCore
import Testing

struct ClockSyncTests {
    @Test func w32tmStatusReadsAnUnsynchronizedClock() {
        #expect(ClockSync.windows("Leap Indicator: 0(no warning)\nStratum: 2 (secondary reference - syncd by (S)NTP)\nSource: time.windows.com,0x9\n") == true)
        #expect(ClockSync.windows("Leap Indicator: 3(not synchronized)\nStratum: 0 (unspecified)\nSource: Local CMOS Clock\n") == false)
        #expect(ClockSync.windows("Sprungindikator: 0(keine Warnung)\nReferenz-ID: 0x4C4F434C (Quellname: \"LOCL\")\nQuelle: Lokale CMOS-Uhr\n") == false)
        #expect(ClockSync.windows("The following error occurred: The service has not been started.") == nil)
    }
}
