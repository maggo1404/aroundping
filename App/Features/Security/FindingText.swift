import AroundPingCore
import SwiftUI

extension SecurityFinding.Severity {
    var title: LocalizedStringResource {
        switch self {
        case .high: LocalizedStringResource("High Risk")
        case .medium: LocalizedStringResource("Medium Risk")
        case .low: LocalizedStringResource("Low Risk")
        case .info: LocalizedStringResource("For Your Information")
        }
    }

    var symbol: String {
        switch self {
        case .high: "exclamationmark.octagon.fill"
        case .medium: "exclamationmark.triangle.fill"
        case .low: "exclamationmark.circle.fill"
        case .info: "info.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .high: Theme.danger
        case .medium: Theme.warning
        case .low: .blue
        case .info: .secondary
        }
    }
}

extension SecurityFinding {
    /// With HTTPS offered too, the plain router page is a note rather than an exposed login.
    private var isAlsoEncrypted: Bool { kind == .routerAdminUnencrypted && severity == .info }

    var title: LocalizedStringResource {
        isAlsoEncrypted ? LocalizedStringResource("Router Page Also Answers Without Encryption") : kind.title
    }

    var explanation: LocalizedStringResource {
        isAlsoEncrypted
            ? LocalizedStringResource("The router's settings page is offered with and without encryption.")
            : kind.explanation
    }

    var advice: LocalizedStringResource {
        isAlsoEncrypted
            ? LocalizedStringResource("Open the router's settings page with https:// at the start of the address.")
            : kind.advice
    }
}

extension SecurityFinding.Kind {
    var title: LocalizedStringResource {
        switch self {
        case .telnetOpen: LocalizedStringResource("Telnet Is Open")
        case .ftpOpen: LocalizedStringResource("FTP Is Open")
        case .smbExposed: LocalizedStringResource("File Sharing Is Reachable")
        case .remoteDesktopOpen: LocalizedStringResource("Remote Desktop Is Open")
        case .vncOpen: LocalizedStringResource("Screen Sharing Is Open")
        case .adbOpen: LocalizedStringResource("Android Debugging Is Open")
        case .databaseOpen: LocalizedStringResource("A Database Is Reachable")
        case .routerAdminUnencrypted: LocalizedStringResource("Router Login Is Not Encrypted")
        case .upnpEnabled: LocalizedStringResource("UPnP Port Control Is On")
        case .portForwarded: LocalizedStringResource("Port Forwarded from the Internet")
        case .unknownDevice: LocalizedStringResource("Unconfirmed Device")
        case .possibleCamera: LocalizedStringResource("Possible Camera")
        }
    }

    var explanation: LocalizedStringResource {
        switch self {
        case .telnetOpen: LocalizedStringResource("Telnet is an old remote access that sends passwords in readable form. Attackers often target it.")
        case .ftpOpen: LocalizedStringResource("FTP transfers files and passwords without encryption.")
        case .smbExposed: LocalizedStringResource("Other devices on the network can reach shared folders. This is normal for a file server, but not for every device.")
        case .remoteDesktopOpen: LocalizedStringResource("Someone with the login can control this computer from the network.")
        case .vncOpen: LocalizedStringResource("Someone with the password can see and control this screen. Some setups use no password.")
        case .adbOpen: LocalizedStringResource("Network debugging can give full control of the device, often without a password.")
        case .databaseOpen: LocalizedStringResource("A database accepts connections from the network. Without good passwords its content is at risk.")
        case .routerAdminUnencrypted: LocalizedStringResource("The router's settings page is offered without encryption. Others on your network could read the password.")
        case .upnpEnabled: LocalizedStringResource("Devices and apps can open ports to the internet on their own, including unwanted software.")
        case .portForwarded: LocalizedStringResource("Your router passes requests from the internet to a device in your network.")
        case .unknownDevice: LocalizedStringResource("You have not confirmed that this device belongs to your network.")
        case .possibleCamera: LocalizedStringResource("Its name, manufacturer or services suggest a camera. This is a guess, not proof.")
        }
    }

    var advice: LocalizedStringResource {
        switch self {
        case .telnetOpen: LocalizedStringResource("Turn Telnet off in the device settings and use SSH if you need remote access. Update the firmware.")
        case .ftpOpen: LocalizedStringResource("Turn FTP off, or switch to SFTP or FTPS.")
        case .smbExposed: LocalizedStringResource("If you do not share files from this device, turn file sharing off. Otherwise require a password and disable guest access.")
        case .remoteDesktopOpen: LocalizedStringResource("Turn Remote Desktop off if you do not use it. Otherwise use a strong password.")
        case .vncOpen: LocalizedStringResource("Turn screen sharing off if you do not use it. Otherwise protect it with a strong password.")
        case .adbOpen: LocalizedStringResource("Turn off network or wireless debugging in the developer options of the device.")
        case .databaseOpen: LocalizedStringResource("Allow access only from the machines that need it and require a strong password.")
        case .routerAdminUnencrypted: LocalizedStringResource("Turn on HTTPS for the router's settings page if it offers it, and use a password you use nowhere else.")
        case .upnpEnabled: LocalizedStringResource("Turn UPnP off in your router unless a game console or app really needs it.")
        case .portForwarded: LocalizedStringResource("Check in your router whether you still need this forwarding. Delete it if you don't know it.")
        case .unknownDevice: LocalizedStringResource("If you recognise it, mark it as known. If not, change your Wi-Fi password and check your router's device list.")
        case .possibleCamera: LocalizedStringResource("Find the device and check that you know about it. In rented rooms, ask the host.")
        }
    }
}
