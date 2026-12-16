import RingCore
import SwiftUI

struct RingCard: View {
    @EnvironmentObject private var ring: RingClient
    @State private var confirm = false
    @State private var confirmLong = false

    private var label: (String, String, Color) {
        if ring.recordingSince != nil { return (String(localized: "Recording…"), "record.circle.fill", .red) }
        return switch ring.status {
        case .bluetoothOff: (String(localized: "Bluetooth is off"), "antenna.radiowaves.left.and.right.slash", .secondary)
        case .unauthorized: (String(localized: "No Bluetooth permission"), "lock", .red)
        case .paused: (String(localized: "Ring disconnected"), "circle.slash", .secondary)
        case .searching: (String(localized: "Looking for the ring…"), "magnifyingglass", .secondary)
        case .connecting: (String(localized: "Waiting for the ring…"), "circle.dotted", .secondary)
        case .ready: (String(localized: "Ring connected"), "circle.circle.fill", .green)
        case .recording: (String(localized: "Recording…"), "record.circle.fill", .red)
        case .syncing: (String(localized: "Collecting notes…"), "arrow.down.circle.fill", .blue)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: toggle) { header.contentShape(.rect) }
                .buttonStyle(.plain).allowsHitTesting(canToggle)
                .accessibilityHint(canToggle && hint == nil ? "Disconnects the ring" : "")
                .sensoryFeedback(.impact, trigger: ring.status == .paused)
            if let start = ring.recordingSince { recording(start) }
            if let secs = ring.waitingLongNote { longNote(secs) }
            else if let d = ring.download { downloading(d) }
        }
        .padding(.vertical, 6)
        .confirmationDialog("Delete this note from the ring?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Delete without saving", role: .destructive) { ring.toggleDiscard() }
        } message: { Text("It has to finish downloading first: the ring can't delete it before that.") }
        .confirmationDialog("Delete this note from the ring?", isPresented: $confirmLong, titleVisibility: .visible) {
            Button("Delete without saving", role: .destructive) { ring.discardLongNote() }
        } message: { Text("It will be downloaded so it can be deleted; a 30-minute note takes about 7 minutes.") }
    }

    /// Nota larga parada: tú decides qué hacer antes de gastar la descarga.
    private func longNote(_ secs: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Long note: \(clock(Int(secs)))", systemImage: "exclamationmark.circle.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
            Text("Download it? Short notes download on their own.").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("Download") { ring.downloadLongNote() }.buttonStyle(.borderedProminent)
                Button("Leave it") { ring.laterLongNote() }.buttonStyle(.bordered)
                Button("Delete", role: .destructive) { confirmLong = true }.buttonStyle(.bordered)
            }.font(.callout)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: .rect(cornerRadius: 10))
    }

    /// Tocar el estado suelta el anillo o lo vuelve a buscar. Nunca a mitad de una nota.
    private var canToggle: Bool { [.ready, .searching, .connecting, .paused, .bluetoothOff, .unauthorized].contains(ring.status) }
    private func toggle() {
        switch ring.status {
        case .paused: ring.reconnect()
        case .bluetoothOff: ring.askForBluetooth()
        case .unauthorized: if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
        default: ring.disconnect()
        }
    }
    private var hint: String? {
        switch ring.status {
        case .paused: String(localized: "Tap to connect")
        case .bluetoothOff: String(localized: "Tap to turn it on")
        case .unauthorized: String(localized: "Tap to allow it in Settings")
        default: nil
        }
    }

    private func recording(_ start: Date) -> some View {
        TimelineView(.periodic(from: start, by: 1)) { t in
            let s = max(0, Int(t.date.timeIntervalSince(start)))
            VStack(alignment: .leading, spacing: 2) {
                Text(clock(s)).font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(.red)
                Text(ring.liveHold ? String(localized: "Release to finish") : s < 120 ? String(localized: "Press and hold to stop") : String(localized: "Still recording. Press and hold to stop"))
                    .font(.caption).foregroundStyle(s < 120 || ring.liveHold ? Color.secondary : .orange)
            }
        }
    }

    private func downloading(_ d: RingClient.Download) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: d.fraction)
            HStack {
                Text("\(Int(d.fraction * 100))% · \(clock(Int(d.audioSeconds))) note")
                if let left = d.secondsLeft { Text("· \(clock(Int(left))) left") }
                Spacer()
                if d.discarding { Button("Will be deleted. Undo") { ring.toggleDiscard() }.buttonStyle(.borderless) }
                else { Button("Discard", role: .destructive) { confirm = true }.buttonStyle(.borderless) }
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }

    /// Mientras carga, el anillo repite el nivel que tenia al enchufarlo: se ensena como tal.
    @ViewBuilder private func batteryView(_ b: Int) -> some View {
        if ring.charging, let since = ring.chargingSince {
            TimelineView(.everyMinute) { t in
                VStack(alignment: .trailing, spacing: 2) {
                    Label("Charging", systemImage: "battery.100percent.bolt").foregroundStyle(.green)
                        .symbolEffect(.pulse)
                    Text("Last level: \(b)%").font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    if t.date.timeIntervalSince(since) > 60 { Text("\(Int(t.date.timeIntervalSince(since) / 60)) min").font(.caption).foregroundStyle(.secondary) }
                }
                .font(.subheadline.monospacedDigit())
            }
        } else {
            Label("\(b)%", systemImage: "battery.50percent").font(.subheadline.monospacedDigit())
                .foregroundStyle(b < 20 ? .red : .secondary)
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: label.1).font(.title).foregroundStyle(label.2)
                .symbolEffect(.pulse, isActive: ring.status == .recording || ring.status == .syncing)
            VStack(alignment: .leading, spacing: 2) {
                Text(label.0).font(.headline)
                if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
                if let e = ring.lastError { Text(e).font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if let b = ring.battery, ring.status != .paused { batteryView(b) }
        }
        .accessibilityElement(children: .combine)
    }
}
