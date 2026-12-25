import AroundPingCore
import Foundation

extension NetworkToolError {
    var title: LocalizedStringResource {
        switch self {
        case .noLocalNetwork: LocalizedStringResource("No Local Network")
        case .offline: LocalizedStringResource("No Internet Connection")
        case .localNetworkDenied: LocalizedStringResource("Local Network Access Is Off")
        case .hostNotFound: LocalizedStringResource("Host Not Found")
        case .invalidInput: LocalizedStringResource("Invalid Input")
        case .timedOut: LocalizedStringResource("No Answer in Time")
        case .serverRejected: LocalizedStringResource("Server Rejected the Request")
        case .broadcastNotAllowed: LocalizedStringResource("Wake Signal Not Allowed")
        case .system: LocalizedStringResource("Network Error")
        }
    }

    var advice: LocalizedStringResource {
        switch self {
        case .noLocalNetwork:
            LocalizedStringResource("Connect your iPhone to Wi-Fi and try again.")
        case .offline:
            LocalizedStringResource("Turn on Wi-Fi or mobile data, then try again.")
        case .localNetworkDenied:
            LocalizedStringResource("Allow Local Network for AroundPing in Settings.")
        case .hostNotFound(let host):
            LocalizedStringResource("Check the spelling of “\(host)” and your connection.")
        case .invalidInput:
            LocalizedStringResource("Check what you entered and try again.")
        case .timedOut:
            LocalizedStringResource("The other side may be off or blocking requests. Try again.")
        case .serverRejected(let status):
            LocalizedStringResource("The server answered with status \(status). Try again later.")
        case .broadcastNotAllowed:
            LocalizedStringResource("iOS blocks the wake signal to the whole network. Enter the device's last IP address, or use your router's wake function.")
        case .system(let code):
            LocalizedStringResource("Check your connection and try again. Error code \(Int(code)).")
        }
    }
}
