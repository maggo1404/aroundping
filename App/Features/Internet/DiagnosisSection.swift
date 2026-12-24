import AroundPingCore
import SwiftUI

@Observable final class Diagnosis {
    let run = ToolRun()
    private(set) var checks: [ConnectivityCheck.Target: ConnectivityCheck] = [:]
    /// Partial results say nothing about where the fault is.
    private var isComplete = false

    func start(with internet: any InternetChecking, gateway: IPv4?) {
        checks = [:]
        isComplete = false
        run.start {
            for await check in internet.checkConnectivity(gateway: gateway) {
                if Task.isCancelled { return }
                self.checks[check.target] = check
            }
            if !Task.isCancelled { self.isComplete = true }
        }
    }

    var verdict: Verdict? {
        guard isComplete, !checks.isEmpty else { return nil }
        return Verdict(reachable: checks.mapValues(\.isReachable))
    }
}

/// The first broken step on the way from the phone to the internet.
enum Verdict: Equatable {
    case nothingAnswers
    case brokenBehindRouter
    case offline
    case webBlocked
    case namesOnly
    case dnsIndirect(hasRouter: Bool)
    case silentServices([ConnectivityCheck.Target])
    case testAddressSilent
    case routerSilent
    case allAnswer

    init(reachable: [ConnectivityCheck.Target: Bool]) {
        let services: [ConnectivityCheck.Target] = [.cloudflare, .google, .apple, .github]
        let router = reachable[.gateway]
        if !services.contains(where: { reachable[$0] == true }) {
            if reachable[.internet] == true {
                self = .webBlocked
            } else if reachable[.dns] == true {
                self = .namesOnly
            } else {
                switch router {
                case false?: self = .nothingAnswers
                case true?: self = .brokenBehindRouter
                case nil: self = .offline
                }
            }
            return
        }
        let silent = services.filter { reachable[$0] == false }
        if !silent.isEmpty {
            self = .silentServices(silent)
        } else if reachable[.internet] == false {
            self = .testAddressSilent
        } else if reachable[.dns] == false {
            self = .dnsIndirect(hasRouter: router != nil)
        } else if router == false {
            self = .routerSilent
        } else {
            self = .allAnswer
        }
    }

    var isProblem: Bool {
        switch self {
        case .dnsIndirect, .routerSilent, .allAnswer: false
        default: true
        }
    }

    var text: String {
        switch self {
        case .nothingAnswers:
            String(localized: "Neither your router nor the internet answers. Check the Wi-Fi connection and restart the router.")
        case .brokenBehindRouter:
            String(localized: "Your router answers, but the internet does not. The fault is between router and provider: check the modem and cables, or contact your provider.")
        case .offline:
            String(localized: "The internet does not answer. Check your Wi-Fi or mobile connection.")
        case .webBlocked:
            String(localized: "Web pages do not load. A sign-in page or firewall may block them.")
        case .namesOnly:
            String(localized: "Names are resolved, but nothing on the internet answers. The line may be down, or a sign-in page or firewall blocks access.")
        case .dnsIndirect(let hasRouter):
            hasRouter
                ? String(localized: "The router's DNS does not answer directly, but names are resolved.")
                : String(localized: "The DNS server does not answer directly, but names are resolved.")
        case .silentServices(let services):
            String(localized: "Your connection works. No answer from: \(services.map { String(localized: $0.title) }.formatted(.list(type: .and))).")
        case .testAddressSilent:
            String(localized: "Web services answer, but the test address 1.1.1.1 does not. A firewall or your provider may block it.")
        case .routerSilent:
            String(localized: "The internet works. Your router does not answer this check, which some routers do on purpose.")
        case .allAnswer:
            String(localized: "Every step that was checked answers.")
        }
    }
}

extension ConnectivityCheck.Target {
    var title: LocalizedStringResource {
        switch self {
        case .gateway: LocalizedStringResource("Router")
        case .dns: LocalizedStringResource("DNS (name lookup)")
        case .internet: LocalizedStringResource("Internet")
        case .cloudflare: LocalizedStringResource("Cloudflare")
        case .google: LocalizedStringResource("Google")
        case .apple: LocalizedStringResource("Apple")
        case .github: LocalizedStringResource("GitHub")
        }
    }
}

struct DiagnosisSection: View {
    @Environment(AppModel.self) var model
    let diagnosis: Diagnosis
    let isDisabled: Bool

    var body: some View {
        Section {
            if let verdict = diagnosis.verdict {
                Label {
                    Text(verbatim: verdict.text)
                } icon: {
                    Image(systemName: verdict.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(verdict.isProblem ? Theme.warning : Theme.online)
                }
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                // One element, or the identifier lands on the hidden icon first.
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("diagnosis.verdict")
            }
            ForEach(ConnectivityCheck.Target.allCases, id: \.self) { target in
                if let check = diagnosis.checks[target] { row(check) }
            }
            if diagnosis.run.isRunning {
                ProgressView("Checking the connection")
                Button("Stop") { diagnosis.run.stop() }
            } else {
                Button("Check Connection", systemImage: "stethoscope") {
                    diagnosis.start(with: model.services.internet, gateway: model.network?.gateway)
                }
                .disabled(isDisabled)
                .accessibilityIdentifier("diagnosis.run")
            }
        } header: {
            Text("Connection Diagnosis").readableHeader()
        } footer: {
            Text("Checks your router, name lookup and the internet, and contacts Cloudflare, Google, Apple and GitHub.").foregroundStyle(Color.explanatory)
        }
    }

    private func row(_ check: ConnectivityCheck) -> some View {
        // Not LabeledContent with a Label inside: in a list that makes rows several times too tall.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Spacing.small) {
                Text(check.target.title)
                Spacer()
                status(check, markTrails: true)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                Text(check.target.title)
                status(check, markTrails: false)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// In one-line rows the mark goes last, so the marks line up whatever the length of the values.
    private func status(_ check: ConnectivityCheck, markTrails: Bool) -> some View {
        HStack(spacing: Theme.Spacing.small) {
            if !markTrails { mark(check) }
            if !check.isReachable {
                Text("No answer")
            } else if let latency = check.latency {
                Text(verbatim: Format.latency(latency)).monospacedDigit()
            } else {
                Text("Answers")
            }
            if markTrails { mark(check) }
        }
        .foregroundStyle(Color.explanatory)
    }

    private func mark(_ check: ConnectivityCheck) -> some View {
        Image(systemName: check.isReachable ? "checkmark.circle.fill" : "xmark.octagon.fill")
            .foregroundStyle(check.isReachable ? Theme.online : Theme.danger)
            .accessibilityHidden(true)
    }
}
