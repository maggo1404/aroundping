import AroundPingCore
import SwiftUI

extension NetworkEvent.Kind {
    var symbol: String {
        switch self {
        case .newDevice: "sparkle"
        case .cameOnline: "arrow.up.circle"
        case .wentOffline: "arrow.down.circle"
        case .addressChanged: "arrow.left.arrow.right.circle"
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .newDevice: LocalizedStringResource("New Device")
        case .cameOnline: LocalizedStringResource("Came Online")
        case .wentOffline: LocalizedStringResource("Went Offline")
        case .addressChanged: LocalizedStringResource("Address Changed")
        }
    }
}

struct EventRow: View {
    let event: NetworkEvent
    var showsDate = false

    var body: some View {
        HStack(spacing: Theme.Spacing.regular) {
            Image(systemName: event.kind.symbol)
                .foregroundStyle(event.kind == .newDevice ? Theme.warning : Theme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: event.deviceName)
                Text(event.kind.title).font(.footnote).foregroundStyle(Color.explanatory)
                Text(verbatim: event.date.formatted(date: showsDate ? .abbreviated : .omitted, time: .shortened))
                    .font(.footnote)
                    .foregroundStyle(Color.explanatory)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct HistoryView: View {
    @Environment(AppModel.self) private var model

    private struct Day: Identifiable {
        let date: Date
        let events: [NetworkEvent]
        var id: Date { date }
    }

    private var days: [Day] {
        Dictionary(grouping: model.events) { Calendar.current.startOfDay(for: $0.date) }
            .map { Day(date: $0.key, events: $0.value.sorted { $0.date > $1.date }) }
            .sorted { $0.date > $1.date }
    }

    var body: some View {
        List {
            ForEach(days) { day in
                Section {
                    ForEach(day.events) { event in
                        if model.devices.contains(where: { $0.id == event.deviceID }) {
                            NavigationLink(value: DeviceRoute.device(event.deviceID)) {
                                EventRow(event: event)
                            }
                        } else {
                            EventRow(event: event)
                        }
                    }
                } header: {
                    Text(verbatim: day.date.formatted(date: .complete, time: .omitted)).readableHeader()
                }
            }
        }
        .overlay {
            if model.events.isEmpty {
                ContentUnavailableView {
                    Label("No Events Yet", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("New devices and devices coming or going show up here after later scans.")
                        .foregroundStyle(Color.explanatory)
                }
            }
        }
        .navigationTitle("History")
    }
}
