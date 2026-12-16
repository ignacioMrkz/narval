import RingCore
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            Tab("Notes", systemImage: "waveform", value: 0) { NotesView() }
            Tab("Health", systemImage: "heart.fill", value: 1) { HealthView() }
        }
        .task { await model.askPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: .demo)) { tab = ($0.object as? String).map { Metric(rawValue: $0) != nil || $0 == "salud" } == true ? 1 : 0 }
        .alert("Something went wrong", isPresented: .init(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") {}
        } message: { Text(model.error ?? "") }
    }
}
