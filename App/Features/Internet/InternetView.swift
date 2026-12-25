import AroundPingCore
import Combine
import SwiftUI
import UIKit

struct InternetView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var liveSize: CGFloat = 56
    @State private var test = SpeedTest()
    @State private var diagnosis = Diagnosis()
    @State private var publicAddresses = PublicAddressLookup()
    @State private var askCellular = false
    @State private var isOffline = false

    init() {}

    var body: some View {
        NavigationStack {
            List {
                speedSection
                ErrorSection(error: test.run.error)
                DiagnosisSection(diagnosis: diagnosis, isDisabled: test.run.isRunning)
                PublicIPSection(lookup: publicAddresses)
                SpeedHistorySection(history: test.history) { ids in
                    Task { await test.delete(ids, from: model.store) }
                }
            }
            .labelStyle(AlignedLabelStyle())
            .navigationTitle("Internet")
            .safeAreaBar(edge: .bottom) {
                PrimaryActionBar(title: "Start Speed Test", symbol: "gauge.with.needle", isRunning: test.run.isRunning,
                                 identifier: "speedTest.start") {
                    if test.run.isRunning { test.stop() } else { Task { await prepare() } }
                }
            }
            .alert("Use Mobile Data?", isPresented: $askCellular) {
                Button("Start Anyway") { startTest(.cellular) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You are on a mobile connection. The test can use up to about 500 MB of your data plan.")
            }
            .task { await test.load(from: model.store) }
            .task(id: isOffline) {
                while isOffline && !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    if await model.services.networkInfo.currentTransport() != nil { isOffline = false }
                }
            }
            // Heard also while another tab is shown; a measurement cut off by suspension is worthless.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                if test.run.isRunning { test.stop() }
                diagnosis.run.stop()
            }
            .sensoryFeedback(.success, trigger: test.result?.id) { _, new in new != nil }
        }
    }

    private var speedSection: some View {
        Section {
            VStack(spacing: Theme.Spacing.small) {
                if test.isIdle {
                    Image(systemName: "gauge.with.needle")
                        .font(.largeTitle)
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                    Text(test.phaseTitle).font(.headline)
                    Text("Measures download, upload and latency in about 20 seconds.")
                        .foregroundStyle(Color.explanatory)
                        .multilineTextAlignment(.center)
                } else {
                    Text(test.phaseTitle).font(.headline).foregroundStyle(Color.explanatory)
                    Text(verbatim: test.headline)
                        .font(.system(size: liveSize, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.3)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : .default, value: test.headline)
                    if test.run.isRunning {
                        ProgressView(value: test.progress)
                            .accessibilityLabel("Progress of this phase")
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Theme.Spacing.regular)
            // The content is centred, so the separator must not start at the first text.
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier("speedTest.live")

            if test.stoppedForCellular {
                Label("Stopped because the connection changed to mobile data.", systemImage: "antenna.radiowaves.left.and.right")
            }
            if isOffline {
                Label("You are offline. Connect to Wi-Fi or mobile data first.", systemImage: "wifi.slash")
            }
            if let latency = test.latency {
                if let result = test.result {
                    LabeledContent("Upload", explained: result.uploadText)
                        .accessibilityIdentifier("speedTest.upload")
                }
                LabeledContent("Latency", explained: Format.latency(latency))
                if let jitter = test.jitter {
                    LabeledContent("Jitter", explained: Format.latency(jitter))
                }
                if let result = test.result {
                    if let provider = result.provider {
                        LabeledContent("Provider", explained: provider)
                    }
                    if let location = result.serverLocation {
                        LabeledContent("Test Server", explained: CloudflareSite.name(for: location))
                    }
                }
            }
        } footer: {
            Text("The speed test exchanges data with Cloudflare, which sees your public IP address. A fast line can transfer 1–2 GB, so take care on metered connections such as hotspots.").foregroundStyle(Color.explanatory)
        }
    }

    private func startTest(_ kind: NetworkInfo.Kind) {
        // A saturated line would make the diagnosis report faults that are not there.
        diagnosis.run.stop()
        test.start(services: model.services, store: model.store, kind: kind)
    }

    private func prepare() async {
        let transport = await model.services.networkInfo.currentTransport()
        isOffline = transport == nil
        switch transport {
        case nil: return
        case .cellular?: askCellular = true
        case let kind?: startTest(kind)
        }
    }
}
