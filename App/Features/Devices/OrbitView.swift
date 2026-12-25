import AroundPingCore
import SwiftUI

/// The app's signature picture: this iPhone in the middle, devices on rings by response time.
struct OrbitView: View {
    /// Online devices.
    let devices: [Device]
    let newIDs: Set<UUID>
    let isScanning: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Marker diameter plus the gap to its neighbour.
    private static let slot: CGFloat = 26

    private struct Ring {
        var devices: [Device] = []
        var hidden = 0
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = max(min(size.width, size.height) / 2 - 14, 20)
            // Wider than tall: stretch the orbits to use the row.
            let stretch = min(max(size.width / max(size.height, 1), 1), 1.5)
            ZStack {
                ForEach(0..<3, id: \.self) { ring in
                    Ellipse()
                        .stroke(Theme.accent.opacity(0.25), lineWidth: 1)
                        .frame(width: radius * Self.fraction(ring) * 2 * stretch, height: radius * Self.fraction(ring) * 2)
                }
                if isScanning && !reduceMotion {
                    sweep(radius: radius)
                        .scaleEffect(x: stretch, y: 1)
                }
                Image(systemName: "iphone")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 40, height: 40)
                    .background(Theme.accent.opacity(0.15), in: .circle)
                ForEach(Array(rings(radius: radius).enumerated()), id: \.offset) { ring, content in
                    let count = content.devices.count + (content.hidden > 0 ? 1 : 0)
                    ForEach(Array(content.devices.enumerated()), id: \.element.id) { index, device in
                        marker(for: device)
                            .position(point(index, of: count, ring: ring, center: center, radius: radius,
                                            stretch: stretch))
                    }
                    if content.hidden > 0 {
                        overflow(content.hidden)
                            .position(point(count - 1, of: count, ring: ring, center: center, radius: radius,
                                            stretch: stretch))
                    }
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Network map. Devices online: \(devices.count)")
    }

    private static func fraction(_ ring: Int) -> CGFloat {
        [0.42, 0.71, 1.0][ring]
    }

    private static func ring(of device: Device) -> Int {
        switch device.observation.latency {
        case .some(let latency) where latency < 0.008: 0
        case .some(let latency) where latency < 0.040: 1
        default: 2
        }
    }

    /// Sorted by address so markers keep their order; a full ring ends in a count of the rest.
    private func rings(radius: CGFloat) -> [Ring] {
        let others = devices.filter { !$0.observation.isSelf }.sorted { $0.ip < $1.ip }
        return (0..<3).map { index in
            let members = others.filter { Self.ring(of: $0) == index }
            // Evenly spaced angles come closest on the short axis of the ellipse, so that limits the ring.
            let capacity = max(Int(2 * .pi * radius * Self.fraction(index) / Self.slot), 1)
            guard members.count > capacity else { return Ring(devices: members) }
            let shown = Array(members.prefix(capacity - 1))
            return Ring(devices: shown, hidden: members.count - shown.count)
        }
    }

    private func point(_ index: Int, of count: Int, ring: Int, center: CGPoint, radius: CGFloat,
                       stretch: CGFloat) -> CGPoint {
        // The offset per ring keeps neighbouring rings from lining up.
        let angle = 2 * Double.pi * Double(index) / Double(max(count, 1)) - Double.pi / 2 + Double(ring) * 0.7
        let distance = radius * Self.fraction(ring)
        return CGPoint(x: center.x + CGFloat(cos(angle)) * distance * stretch,
                       y: center.y + CGFloat(sin(angle)) * distance)
    }

    private func marker(for device: Device) -> some View {
        let isNew = newIDs.contains(device.id)
        return Image(systemName: device.type.symbol)
            .font(.system(size: 12, weight: .medium))
            .frame(width: 24, height: 24)
            .background(Color(.secondarySystemGroupedBackground), in: .circle)
            // New devices get a second shape cue, not only a colour.
            .overlay(Circle().stroke(isNew ? Theme.warning : Theme.accent,
                                     style: StrokeStyle(lineWidth: isNew ? 2 : 1, dash: isNew ? [3, 2] : [])))
    }

    private func overflow(_ count: Int) -> some View {
        Text(verbatim: "+\(count)")
            .font(.system(size: 10, weight: .semibold))
            .monospacedDigit()
            .frame(width: 24, height: 24)
            .background(Color(.secondarySystemGroupedBackground), in: .circle)
    }

    private func sweep(radius: CGFloat) -> some View {
        TimelineView(.animation) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3) / 3
            Circle()
                .fill(AngularGradient(
                    stops: [
                        .init(color: Theme.accent.opacity(0), location: 0),
                        .init(color: Theme.accent.opacity(0), location: 0.75),
                        .init(color: Theme.accent.opacity(0.28), location: 1),
                    ],
                    center: .center))
                .frame(width: radius * 2, height: radius * 2)
                .rotationEffect(.degrees(turn * 360))
        }
    }
}
