import SwiftUI

/// An alert can only appear above the frontmost view, so every sheet that saves attaches its own.
private struct StorageAlert: ViewModifier {
    let inSheet: Bool
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .alert("Couldn’t Save", isPresented: Binding(
                get: { model.storageProblem != nil && (inSheet || model.openSheets == 0) },
                set: { if !$0 { model.storageProblem = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                switch model.storageProblem {
                case .scan:
                    Text("Scan results can’t be saved right now. Check the free space on your iPhone.")
                case .deviceGone:
                    Text("This device is no longer in the list. Open it again from the device list.")
                case .change, nil:
                    Text("Your change wasn’t stored. Check the free space on your iPhone.")
                }
            }
            .onAppear { if inSheet { model.openSheets += 1 } }
            .onDisappear { if inSheet { model.openSheets -= 1 } }
    }
}

extension View {
    func storageAlert(inSheet: Bool) -> some View {
        modifier(StorageAlert(inSheet: inSheet))
    }
}
