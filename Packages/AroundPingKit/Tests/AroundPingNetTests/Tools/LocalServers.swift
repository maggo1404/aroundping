import AroundPingCore
import Foundation
@testable import AroundPingNet

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

let localhost = IPv4(rawValue: 0x7F00_0001)

enum SetupError: Error { case socket(Int32) }

/// A loopback socket bound to `port` (0: any free port).
func loopbackSocket(type: Int32, proto: Int32, port: UInt16 = 0) throws -> (fd: OwnedFD, port: UInt16) {
    guard let fd = Sys.makeSocket(family: AF_INET, type: type, proto: proto) else {
        throw SetupError.socket(Sys.lastError)
    }
    Sys.setOption(fd.raw, level: SOL_SOCKET, name: SO_REUSEADDR, value: 1)
    let code = Sys.bindSocket(fd.raw, to: Endpoint(ip: localhost, port: port))
    guard code == 0, let bound = Sys.localPort(fd.raw) else { throw SetupError.socket(code) }
    return (fd, bound)
}

func tcpListener(backlog: Int32 = 128, port: UInt16 = 0) throws -> (fd: OwnedFD, port: UInt16) {
    let server = try loopbackSocket(type: Sys.stream, proto: Sys.tcp, port: port)
    guard listen(server.fd.raw, backlog) == 0 else { throw SetupError.socket(Sys.lastError) }
    return server
}

/// Answers each datagram with whatever `reply` returns, until cancelled.
func serveUDP(_ fd: OwnedFD, reply: @escaping @Sendable ([UInt8]) -> [[UInt8]]) -> Task<Void, Never> {
    serveUDP(fd) { bytes, _ in reply(bytes) }
}

/// Like the above, also passing the client's port, which tells its sockets apart.
func serveUDP(_ fd: OwnedFD, reply: @escaping @Sendable ([UInt8], UInt16) -> [[UInt8]]) -> Task<Void, Never> {
    Task {
        while !Task.isCancelled {
            if case .datagram(let bytes, let source?) = Sys.receiveDatagram(fd.raw) {
                for answer in reply(bytes, source.port) { _ = Sys.sendDatagram(fd.raw, answer, to: source) }
            } else {
                _ = await Reactor.shared.wait(fd.raw, for: .readable, until: .after(5))
            }
        }
    }
}

/// Ports nothing is bound to, so that connecting is refused. A socket that is bound but not listening
/// would not do: Darwin drops the SYN silently then. Another process can grab such a port at any time,
/// so callers retry with fresh ones when they find it open.
func closedTCPPorts(_ count: Int) throws -> [UInt16] {
    // All are held at once, which makes them distinct, and released on return.
    let held = try (0..<count).map { _ in try loopbackSocket(type: Sys.stream, proto: Sys.tcp) }
    return held.map(\.port)
}

/// Accepts one connection, reads one length-prefixed message and writes the answer in two pieces.
func serveTCPOnce(_ listener: OwnedFD, reply: @escaping @Sendable ([UInt8]) -> [UInt8]) -> Task<Void, Never> {
    Task {
        guard await Reactor.shared.wait(listener.raw, for: .readable, until: .after(5)) == .ready else { return }
        let raw = accept(listener.raw, nil, nil)
        guard raw >= 0 else { return }
        let connection = OwnedFD(raw)
        _ = fcntl(raw, F_SETFL, fcntl(raw, F_GETFL, 0) | O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 4096)
        var received = 0
        while received < 2 || received < 2 + (Int(buffer[0]) << 8 | Int(buffer[1])) {
            let count = Sys.receiveStream(connection.raw, into: &buffer, at: received)
            if count > 0 {
                received += count
            } else if await Reactor.shared.wait(raw, for: .readable, until: .after(5)) != .ready {
                return
            }
        }
        let answer = reply(Array(buffer[2..<received]))
        let message = [UInt8(answer.count >> 8), UInt8(answer.count & 0xFF)] + answer
        _ = Sys.sendStream(connection.raw, message[..<3])
        try? await Task.sleep(for: .milliseconds(30))
        _ = Sys.sendStream(connection.raw, message[3...])
        try? await Task.sleep(for: .milliseconds(200))
    }
}

/// Accepts one connection and reports once the peer has closed it (recv returns 0). Works on every
/// platform, unlike looking at the socket table.
func acceptAndAwaitClose(_ listener: OwnedFD, onData: @escaping @Sendable () -> Void) -> Task<Bool, Never> {
    Task {
        guard await Reactor.shared.wait(listener.raw, for: .readable, until: .after(5)) == .ready else { return false }
        let raw = accept(listener.raw, nil, nil)
        guard raw >= 0 else { return false }
        let connection = OwnedFD(raw)
        defer { withExtendedLifetime(connection) {} }
        _ = fcntl(raw, F_SETFL, fcntl(raw, F_GETFL, 0) | O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Sys.receiveStream(raw, into: &buffer, at: 0)
            if count == 0 { return true }
            if count > 0 {
                onData()
            } else if await Reactor.shared.wait(raw, for: .readable, until: .after(5)) != .ready {
                return false
            }
        }
    }
}

#if os(Linux)
/// Sockets of the machine that are talking to 127.0.0.1:`port`, from /proc.
func socketsConnected(toPort port: UInt16, state: String) -> Int {
    let hex = String(port, radix: 16, uppercase: true)
    let remote = "0100007F:" + String(repeating: "0", count: 4 - hex.count) + hex
    return readProcFile("/proc/net/tcp").split(separator: "\n").filter { line in
        let fields = line.split(whereSeparator: \.isWhitespace)
        return fields.count > 3 && fields[2] == remote && fields[3] == state
    }.count
}

/// /proc files report no size and are produced piecewise, so read until the end.
private func readProcFile(_ path: String) -> String {
    let fd = open(path, O_RDONLY)
    guard fd >= 0 else { return "" }
    defer { Sys.closeDescriptor(fd) }
    var bytes: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while case let count = read(fd, &buffer, buffer.count), count > 0 {
        bytes += buffer[0..<count]
    }
    return String(decoding: bytes, as: UTF8.self)
}
#endif

/// A phone at 192.168.1.23/24 on en0, independent of the machine running the tests.
func homeNetwork() -> [InterfaceAddress] {
    [InterfaceAddress(name: "en0", isUp: true, isLoopback: false, isPointToPoint: false,
                      ipv4: IPv4("192.168.1.23"), netmask: IPv4("255.255.255.0"), ipv6: nil)]
}

/// An `iOS` view of the home network whose datagrams fail with whatever `send` returns.
func access(patience: TimeInterval = 0.2, send: @escaping @Sendable (IPv4) -> Int32 = { _ in 0 }) -> LocalAccess {
    LocalAccess(interfaces: { homeNetwork() }, gateway: { IPv4("192.168.1.1") }, send: send,
                isDarwin: true, patience: patience, pause: 0.02, memory: AccessMemory())
}

// @unchecked: guarded by `lock`.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    @discardableResult func next() -> Int { lock.withLock { count += 1; return count } }
}
