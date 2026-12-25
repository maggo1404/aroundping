import AroundPingCore

extension NetworkServices {
    /// The real implementations, talking to the actual network.
    public static var live: NetworkServices {
        NetworkServices(
            networkInfo: SystemNetworkInfo(), scanner: LANScanner(), pinger: ICMPPinger(), tracer: ICMPTracer(),
            portScanner: TCPPortScanner(), dns: DNSClient(), wakeOnLAN: WakeOnLANSender(),
            speedTest: CloudflareSpeedTest(), internet: InternetProbe(), routerAudit: UPnPRouterAuditor())
    }
}
