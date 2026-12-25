import AroundPingCore
import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct DNSClient: DNSResolving {
    static let fallbackServer = "1.1.1.1"
    private static let refused = 5

    private let port: UInt16
    private let timeout: TimeInterval
    /// How long the system server gets before the fallback is asked.
    private let systemTimeout: TimeInterval
    private let fallback: String
    private let access: LocalAccess
    private let systemServer: @Sendable () async -> String?

    public init() {
        self.init(port: 53, timeout: 5) { await SystemNetworkInfo().currentNetwork()?.dnsServers.first }
    }

    init(port: UInt16, timeout: TimeInterval, systemTimeout: TimeInterval = 1.5,
         fallback: String = DNSClient.fallbackServer, access: LocalAccess = LocalAccess(),
         systemServer: @escaping @Sendable () async -> String?) {
        self.port = port
        self.timeout = timeout
        self.systemTimeout = systemTimeout
        self.fallback = fallback
        self.access = access
        self.systemServer = systemServer
    }

    public func query(_ name: String, type: DNSRecordType, server: String?) async throws -> DNSAnswer {
        var question = try Resolver.sanitize(name)
        if type == .ptr, let reverse = DNSMessage.reverseName(for: question) {
            question = reverse
        } else {
            question = try Resolver.hostName(question)
        }
        let id = UInt16.random(in: .min ... .max)
        guard let query = DNSMessage.query(id: id, name: question, type: type) else {
            throw NetworkToolError.invalidInput
        }

        if let server, !server.trimmingCharacters(in: .whitespaces).isEmpty {
            // What the user asked for is never replaced by something else.
            let chosen = try Resolver.sanitize(server)
            let response = try await ask(chosen, query, timeout: timeout, retransmitAfter: timeout / 2,
                                         confirmsDenial: true)
            return try answer(from: chosen, response, name: name)
        }

        let system = await systemServer()
        if Self.isPrivateName(question) {
            // Names of the own network must not reach a public server; the router's verdict stands.
            guard let system else { throw NetworkToolError.noLocalNetwork }
            let response = try await ask(system, query, timeout: timeout, retransmitAfter: timeout / 2,
                                         confirmsDenial: true)
            return try answer(from: system, response, name: name)
        }
        if let system, system != fallback {
            // The system server is only a guess (the router): give it a short chance, with one
            // retransmission so that a single lost packet does not send the name elsewhere.
            do {
                let response = try await ask(system, query, timeout: systemTimeout,
                                             retransmitAfter: systemTimeout / 3, confirmsDenial: false)
                if response.message.responseCode != Self.refused {
                    return try answer(from: system, response, name: name)
                }
            } catch let error as NetworkToolError {
                if case .hostNotFound(name) = error { throw error }
                if case .serverRejected = error { throw error }
            }
        }
        try Task.checkCancellation()
        let response = try await ask(fallback, query, timeout: timeout, retransmitAfter: timeout / 2,
                                     confirmsDenial: false)
        return try answer(from: fallback, response, name: name)
    }

    /// Names that only mean something inside the own network, including reverse lookups of
    /// private addresses.
    static func isPrivateName(_ name: String) -> Bool {
        var lower = name.lowercased()
        while lower.hasSuffix(".") { lower.removeLast() }
        let labels = lower.split(separator: ".")
        if labels.count < 2 { return true }
        if ["local", "fritz.box", "home.arpa", "lan", "internal"].contains(where: { lower == $0 || lower.hasSuffix("." + $0) }) {
            return true
        }
        if lower.hasSuffix(".in-addr.arpa") {
            // Labels are the octets in reverse order.
            let octets = labels.dropLast(2).reversed().compactMap { UInt8($0) }
            guard let first = octets.first else { return false }
            let second = octets.count > 1 ? octets[1] : 0
            return first == 10 || first == 127 || (first == 172 && (16...31).contains(second))
                || (first == 192 && second == 168) || (first == 169 && second == 254)
                || (first == 100 && (64...127).contains(second))
        }
        if lower.hasSuffix(".ip6.arpa") {
            // Nibbles in reverse order: fc00::/7 (unique local), fe80::/10 (link-local) and ::1.
            let nibbles = labels.dropLast(2).reversed().joined()
            return nibbles.hasPrefix("fc") || nibbles.hasPrefix("fd") || ["fe8", "fe9", "fea", "feb"].contains(String(nibbles.prefix(3)))
                || nibbles == String(repeating: "0", count: 31) + "1"
        }
        return false
    }

    private typealias Response = (message: DNSMessage, duration: TimeInterval)

    private func answer(from server: String, _ response: Response, name: String) throws -> DNSAnswer {
        switch response.message.responseCode {
        case 0: DNSAnswer(server: server, duration: response.duration, records: response.message.answers)
        case 3: throw NetworkToolError.hostNotFound(name)
        default: throw NetworkToolError.serverRejected(response.message.responseCode)
        }
    }

    /// UDP with one retransmission, then TCP if the answer was truncated.
    private func ask(
        _ server: String, _ query: [UInt8], timeout: TimeInterval, retransmitAfter: TimeInterval, confirmsDenial: Bool
    ) async throws -> Response {
        guard let resolved = try await Resolver.resolve(server).first else {
            throw NetworkToolError.hostNotFound(server)
        }
        let endpoint = resolved.with(port: port)
        var confirmed = false
        while true {
            try Task.checkCancellation()
            switch await UDPProbe.request(
                endpoint, payload: query, timeout: timeout, requiringSourcePort: true,
                retransmitAfter: retransmitAfter, accept: { Self.isAnswer($0, to: query) }) {
            case .answer(var bytes, var sent):
                access.recordAnswer(from: endpoint.ipv4)
                if bytes[2] & 0x02 != 0 {
                    sent = .now
                    bytes = try await exchangeOverTCP(query, with: endpoint)
                }
                let duration = Deadline.now.seconds(since: sent)
                guard let message = DNSMessage(parsing: bytes) else { throw NetworkToolError.system(code: EBADMSG) }
                return (message, duration)
            case .silent:
                try Task.checkCancellation()
                throw NetworkToolError.timedOut
            case .failed(let code):
                if confirmsDenial, !confirmed, access.suspects(code, destination: endpoint.ipv4) {
                    let verdict = try await access.confirm(code, destination: endpoint.ipv4)
                    if verdict == .denied { throw NetworkToolError.localNetworkDenied }
                    confirmed = true
                    if verdict == .granted { continue }
                }
                if code == EHOSTUNREACH || code == EHOSTDOWN, access.isAttached(endpoint.ipv4) {
                    throw NetworkToolError.timedOut
                }
                throw access.failure(code)
            }
        }
    }

    /// A response with our id that repeats our question (names compare case-insensitively).
    static func isAnswer(_ response: [UInt8], to query: [UInt8]) -> Bool {
        guard response.count >= 12, query.count > 12,
              response[0] == query[0], response[1] == query[1], response[2] & 0x80 != 0 else { return false }
        let questions = UInt16(response[4]) << 8 | UInt16(response[5])
        // Servers that could not read the query answer with an error and no question.
        if questions == 0 { return response[3] & 0x0F != 0 }
        guard questions == 1 else { return false }
        var end = 12
        while end < query.count, query[end] != 0 { end += Int(query[end]) + 1 }
        end += 5 // Root label, type and class.
        guard end <= query.count, end <= response.count else { return false }
        func lowercased(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }
        let nameEnd = end - 4
        return response[12..<nameEnd].map(lowercased) == query[12..<nameEnd].map(lowercased)
            && response[nameEnd..<end] == query[nameEnd..<end]
    }

    private func exchangeOverTCP(_ query: [UInt8], with server: Endpoint) async throws -> [UInt8] {
        let deadline = Deadline.after(timeout)
        guard let fd = Sys.makeSocket(family: server.family, type: Sys.stream, proto: Sys.tcp) else {
            throw NetworkToolError.system(code: Sys.lastError)
        }
        defer { withExtendedLifetime(fd) {} }

        func wait(for readiness: Readiness) async throws {
            let result = await Reactor.shared.wait(fd.raw, for: readiness, until: deadline)
            try Task.checkCancellation()
            guard result == .ready else { throw NetworkToolError.timedOut }
        }

        var code = Sys.connectSocket(fd.raw, to: server)
        if code == EINPROGRESS || code == EINTR {
            try await wait(for: .writable)
            code = Sys.socketError(fd.raw)
        }
        guard code == 0 else { throw NetworkToolError.system(code: code) }

        let request = [UInt8(truncatingIfNeeded: query.count >> 8), UInt8(truncatingIfNeeded: query.count)] + query
        var sent = 0
        while sent < request.count {
            let count = Sys.sendStream(fd.raw, request[sent...])
            if count > 0 {
                sent += count
            } else if Sys.lastError == EAGAIN || Sys.lastError == EINTR {
                try await wait(for: .writable)
            } else {
                throw NetworkToolError.system(code: Sys.lastError)
            }
        }

        func read(_ length: Int) async throws -> [UInt8] {
            var buffer = [UInt8](repeating: 0, count: length)
            var received = 0
            while received < length {
                let count = Sys.receiveStream(fd.raw, into: &buffer, at: received)
                if count > 0 {
                    received += count
                } else if count < 0, Sys.lastError == EAGAIN || Sys.lastError == EINTR {
                    try await wait(for: .readable)
                } else {
                    throw NetworkToolError.system(code: count == 0 ? ECONNRESET : Sys.lastError)
                }
                // A server trickling bytes must not extend the timeout.
                if received < length, deadline.hasPassed { throw NetworkToolError.timedOut }
            }
            return buffer
        }

        let prefix = try await read(2)
        let response = try await read(Int(prefix[0]) << 8 | Int(prefix[1]))
        guard Self.isAnswer(response, to: query) else { throw NetworkToolError.system(code: EBADMSG) }
        return response
    }
}
