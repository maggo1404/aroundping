import Testing
@testable import AroundPingCore

@Test func parsesAddresses() {
    #expect(IPv4("192.168.1.20")?.description == "192.168.1.20")
    for bad in ["", "1.2.3", "1.2.3.256", "1.2.3.4.5", "1..3.4", "+1.2.3.4"] { #expect(IPv4(bad) == nil) }
    #expect(Subnet(containing: IPv4("10.1.2.3")!, prefix: 22).description == "10.1.0.0/22")
    #expect(MACAddress("a0-b1-c2-d3-e4-0f")?.description == "A0:B1:C2:D3:E4:0F")
    #expect(MACAddress("zz:00:00:00:00:00") == nil)
}
