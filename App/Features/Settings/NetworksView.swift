import AroundPingCore
import SwiftUI

struct NetworksView: View {
    @Environment(AppModel.self) private var model
    @State private var networks: [NetworkProfile] = []
    @State private var renaming: NetworkProfile?
    @State private var newName = ""
    @State private var deleting: NetworkProfile?

    var body: some View {
        List {
            ForEach(networks) { network in
                Button {
                    startRenaming(network)
                } label: {
                    row(network)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Renames the network")
                .swipeActions(allowsFullSwipe: false) {
                    Button("Delete", systemImage: "trash") { deleting = network }
                        .tint(Theme.danger)
                    Button("Rename", systemImage: "pencil") { startRenaming(network) }
                }
            }
        }
        .overlay {
            if networks.isEmpty {
                ContentUnavailableView("No Networks Yet", systemImage: "wifi")
            }
        }
        .navigationTitle("Known Networks")
        .task { await load() }
        .alert("Name This Network", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        ), presenting: renaming) { network in
            TextField("Network name", text: $newName)
            Button("Save") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                Task {
                    await model.renameNetwork(network.id, to: name.isEmpty ? nil : name)
                    await load()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete This Network?", isPresented: Binding(
            get: { deleting != nil },
            set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { network in
            Button("Delete", role: .destructive) {
                Task {
                    await model.deleteNetwork(network.id)
                    await load()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its devices and history are deleted too.")
        }
    }

    private func row(_ network: NetworkProfile) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let name = network.name, !name.isEmpty {
                Text(verbatim: name).foregroundStyle(.primary)
            } else {
                Text("Wi-Fi Network").foregroundStyle(.primary)
            }
            Text(verbatim: network.subnet.description)
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(Color.explanatory)
            if let lastScan = network.lastScan {
                Text("Last scan: \(lastScan.formatted(date: .abbreviated, time: .shortened))")
                    .font(.footnote)
                    .foregroundStyle(Color.explanatory)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func startRenaming(_ network: NetworkProfile) {
        newName = network.name ?? ""
        renaming = network
    }

    private func load() async {
        networks = await model.store.networks().sorted { ($0.lastScan ?? $0.firstSeen) > ($1.lastScan ?? $1.firstSeen) }
    }
}
