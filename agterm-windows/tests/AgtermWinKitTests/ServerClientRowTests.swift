import Foundation
import Testing
@testable import AgtermWinKit
import agtermCore

/// The tray window's "Connected now" rows (#948).
struct ServerClientRowTests {
    private let utc = TimeZone(identifier: "UTC")!
    private let now = Date(timeIntervalSince1970: 1_798_362_000) // 2026-12-27 09:00 UTC

    private func row(_ address: String?, _ device: String?, since: Double) -> ServerClientRow {
        ServerClientRow.row(ControlServerClient(address: address, device: device, catalogs: 1, sessions: 1, since: since),
                            now: now, timeZone: utc)
    }

    @Test func aPhoneReadsAsItsDeviceAndAddress() {
        #expect(row("192.168.1.20", "iphone", since: 1_798_362_000 - 3_600)
            == ServerClientRow(kind: .phone, title: "iPhone", detail: "192.168.1.20 · since 08:00"))
        #expect(row("2001:db8::7", "android", since: 1_798_362_000).title == "Android")
    }

    // nothing a Mac's or agterm-win's viewer sends says it is a computer, so it is not called one
    @Test func aViewerThatNamesNoDeviceIsADevice() {
        #expect(row("192.168.1.31", nil, since: 1_798_362_000)
            == ServerClientRow(kind: .unnamed, title: "Device", detail: "192.168.1.31 · since 09:00"))
    }

    // a tunnel or relay on this PC connects from loopback, which is its address, not this PC
    @Test func onlyAViewerWithNoAddressIsThisPC() {
        #expect(row(nil, nil, since: 1_798_362_000).title == "This PC")
        #expect(row("127.0.0.1", nil, since: 1_798_362_000).title == "Device")
        #expect(row("127.0.0.1", nil, since: 1_798_362_000).detail.hasPrefix("127.0.0.1 · "))
    }

    @Test func twoPhonesBehindOneAddressSayHowMany() {
        let client = ControlServerClient(address: "127.0.0.1", device: "iphone", connections: 2, catalogs: 2, sessions: 2,
                                         since: 1_798_362_000)

        #expect(ServerClientRow.row(client, now: now, timeZone: utc).detail == "127.0.0.1 · 2 connections · since 09:00")
    }

    @Test func anOlderStartNamesTheDay() {
        #expect(row("192.168.1.31", nil, since: 1_798_362_000 - 2 * 86_400).detail == "192.168.1.31 · since 25 December")
    }
}
