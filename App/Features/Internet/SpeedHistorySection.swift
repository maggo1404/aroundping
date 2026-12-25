import AroundPingCore
import Charts
import SwiftUI

struct SpeedHistorySection: View {
    /// Newest first.
    let history: [SpeedTestResult]
    let delete: @MainActor ([UUID]) -> Void

    var body: some View {
        Section {
            if history.isEmpty {
                Text("No results yet. Your speed tests are kept on this iPhone only.")
                    .foregroundStyle(Color.explanatory)
            }
            if history.count > 1 { chart }
            ForEach(history) { result in row(result) }
                .onDelete { offsets in delete(offsets.map { history[$0].id }) }
        } header: {
            Text("History").readableHeader()
        }
    }

    private var chart: some View {
        let download = String(localized: "Download")
        let upload = String(localized: "Upload")
        let points = Array(history.prefix(30).reversed())
        let first = points.first?.date ?? .now
        let last = points.last?.date ?? first
        let span = last.timeIntervalSince(first)
        // Room beside the outer marks, so their labels are not cut off.
        let room = max(span * 0.15, 60)
        let middle = first.addingTimeInterval(span / 2)
        // Marks closer than this would overlap or repeat the same minute.
        let marks = span >= 180 ? [first, middle, last] : [middle]
        let style: Date.FormatStyle = span > 20 * 3600 ? .dateTime.day().month() : .dateTime.hour().minute()
        return Chart(points) { result in
            line(result, result.download, download)
            if let bits = result.upload {
                line(result, bits, upload)
            }
        }
        .chartXScale(domain: first.addingTimeInterval(-room)...last.addingTimeInterval(room))
        .chartXAxis {
            AxisMarks(values: marks) {
                AxisGridLine()
                AxisValueLabel(format: style, anchor: .top)
            }
        }
        .chartYAxisLabel { Text(verbatim: "Mbit/s") }
        .frame(height: 200)
        .padding(.vertical, Theme.Spacing.small)
        .accessibilityLabel("Speed of your last tests")
        .accessibilityIdentifier("speedTest.chart")
    }

    @ChartContentBuilder
    private func line(_ result: SpeedTestResult, _ bits: Double, _ series: String) -> some ChartContent {
        LineMark(x: .value("Date", result.date), y: .value("Mbit/s", bits / 1_000_000))
            .foregroundStyle(by: .value("Direction", series))
            .accessibilityHidden(true)
        // Symbol shapes keep the two series apart without relying on colour.
        PointMark(x: .value("Date", result.date), y: .value("Mbit/s", bits / 1_000_000))
            .foregroundStyle(by: .value("Direction", series))
            .symbol(by: .value("Direction", series))
            .accessibilityLabel("\(series), \(result.date.formatted(date: .abbreviated, time: .shortened))")
            .accessibilityValue(Format.speed(bits))
    }

    private func connection(_ kind: NetworkInfo.Kind) -> LocalizedStringKey {
        kind == .cellular ? "Mobile Data" : "Wi-Fi or Cable"
    }

    private func row(_ result: SpeedTestResult) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
            Text(result.date, format: .dateTime.day().month().year().hour().minute())
            Text("Down \(Format.speed(result.download)), up \(result.uploadText), latency \(Format.latency(result.latency))")
                .font(.footnote)
                .foregroundStyle(Color.explanatory)
            Label(connection(result.kind),
                  systemImage: result.kind == .cellular ? "antenna.radiowaves.left.and.right" : "wifi")
                .font(.footnote)
                .foregroundStyle(Color.explanatory)
        }
        .accessibilityElement(children: .combine)
    }
}

extension SpeedTestResult {
    var uploadText: String {
        upload.map { Format.speed($0) } ?? String(localized: "Not Measured")
    }
}
