import Testing
@testable import agtermCore

struct NumericAddressTests {
    @Test(arguments: ["192.168.1.10", "0.0.0.0", "255.255.255.255", "::1", "::", "fe80::1", "2001:db8::8a2e:370:7334",
                      "1:2:3:4:5:6:7:8", "::ffff:192.0.2.1", "64:ff9b::192.0.2.33"])
    func aLiteralIsNumericOnEveryPlatform(_ address: String) {
        #expect(NumericAddress.isNumeric(address))
        #expect(NumericAddress.isIPv4(Substring(address)) || NumericAddress.isIPv6(address))
    }

    @Test(arguments: ["host.local", "256.1.1.1", "1.2.3", "01.2.3.4", "1:2:3:4:5:6:7:8:9", "1::2::3", "12345::",
                      "::ffff:999.0.2.1", "", "1.2.3.4.5", "macbook"])
    func aNameOrMalformedLiteralIsNotNumeric(_ address: String) {
        #expect(!NumericAddress.isIPv4(Substring(address)) && !NumericAddress.isIPv6(address))
    }
}
