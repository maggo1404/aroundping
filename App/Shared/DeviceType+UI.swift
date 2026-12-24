import AroundPingCore
import Foundation

extension DeviceType {
    var symbol: String {
        switch self {
        case .router: "wifi.router"
        case .accessPoint: "wifi"
        case .networkSwitch: "rectangle.connected.to.line.below"
        case .phone: "iphone"
        case .tablet: "ipad"
        case .computer: "desktopcomputer"
        case .laptop: "laptopcomputer"
        case .server: "server.rack"
        case .nas: "externaldrive.connected.to.line.below"
        case .printer: "printer"
        case .tv: "tv"
        case .streamingBox: "appletv"
        case .speaker: "hifispeaker"
        case .gameConsole: "gamecontroller"
        case .camera: "web.camera"
        case .doorbell: "bell"
        case .light: "lightbulb"
        case .plug: "powerplug"
        case .thermostat: "thermometer.medium"
        case .hub: "circle.hexagongrid"
        case .watch: "applewatch"
        case .appliance: "washer"
        case .vehicle: "car"
        case .microcontroller: "cpu"
        case .generic: "network"
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .router: LocalizedStringResource("Router")
        case .accessPoint: LocalizedStringResource("Access Point")
        case .networkSwitch: LocalizedStringResource("Network Switch")
        case .phone: LocalizedStringResource("Phone")
        case .tablet: LocalizedStringResource("Tablet")
        case .computer: LocalizedStringResource("Computer")
        case .laptop: LocalizedStringResource("Laptop")
        case .server: LocalizedStringResource("Server")
        case .nas: LocalizedStringResource("Network Storage")
        case .printer: LocalizedStringResource("Printer")
        case .tv: LocalizedStringResource("TV")
        case .streamingBox: LocalizedStringResource("Streaming Box")
        case .speaker: LocalizedStringResource("Speaker")
        case .gameConsole: LocalizedStringResource("Game Console")
        case .camera: LocalizedStringResource("Camera")
        case .doorbell: LocalizedStringResource("Doorbell")
        case .light: LocalizedStringResource("Light")
        case .plug: LocalizedStringResource("Smart Plug")
        case .thermostat: LocalizedStringResource("Thermostat")
        case .hub: LocalizedStringResource("Smart Home Hub")
        case .watch: LocalizedStringResource("Watch")
        case .appliance: LocalizedStringResource("Home Appliance")
        case .vehicle: LocalizedStringResource("Vehicle")
        case .microcontroller: LocalizedStringResource("Microcontroller")
        case .generic: LocalizedStringResource("Unknown Device")
        }
    }
}
