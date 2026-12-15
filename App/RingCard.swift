import RingCore
import SwiftUI

struct RingCard: View {
    @EnvironmentObject private var ring: RingClient
    @State private var confirm = false

    private var label: (String, String, Color) {
        if ring.recordingSince != nil { return ("Grabando…", "record.circle.fill", .red) }
        return switch ring.status {
        case .bluetoothOff: ("Bluetooth apagado", "antenna.radiowaves.left.and.right.slash", .secondary)
        case .unauthorized: ("Sin permiso de Bluetooth", "lock", .red)
        case .searching: ("Buscando el anillo…", "magnifyingglass", .secondary)
        case .connecting: ("Esperando al anillo…", "circle.dotted", .secondary)
        case .ready: ("Anillo conectado", "circle.circle.fill", .green)
        case .recording: ("Grabando…", "record.circle.fill", .red)
        case .syncing: ("Recogiendo notas…", "arrow.down.circle.fill", .blue)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let start = ring.recordingSince { recording(start) }
            if let d = ring.download { downloading(d) }
        }
        .padding(.vertical, 6)
        .confirmationDialog("¿Borrar esta nota del anillo?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Borrar sin guardar", role: .destructive) { ring.toggleDiscard() }
        } message: { Text("Primero tiene que terminar de bajar: el anillo no deja borrarla antes.") }
    }

    private func recording(_ start: Date) -> some View {
        TimelineView(.periodic(from: start, by: 1)) { t in
            let s = max(0, Int(t.date.timeIntervalSince(start)))
            VStack(alignment: .leading, spacing: 2) {
                Text(clock(s)).font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(.red)
                Text(s < 120 ? "Da 4 toques para parar" : "Sigue grabando. Da 4 toques para parar")
                    .font(.caption).foregroundStyle(s < 120 ? Color.secondary : .orange)
            }
        }
    }

    private func downloading(_ d: RingClient.Download) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: d.fraction)
            HStack {
                Text("\(Int(d.fraction * 100)) % · nota de \(clock(Int(d.audioSeconds)))")
                if let left = d.secondsLeft { Text("· faltan \(clock(Int(left)))") }
                Spacer()
                if d.discarding { Button("Se borrará. Deshacer") { ring.toggleDiscard() }.buttonStyle(.borderless) }
                else { Button("Descartar", role: .destructive) { confirm = true }.buttonStyle(.borderless) }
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
                    Label("Cargando", systemImage: "battery.100percent.bolt").foregroundStyle(.green)
                        .symbolEffect(.pulse)
                    Text("Último nivel: \(b) %").font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    if t.date.timeIntervalSince(since) > 60 { Text("\(Int(t.date.timeIntervalSince(since) / 60)) min").font(.caption).foregroundStyle(.secondary) }
                }
                .font(.subheadline.monospacedDigit())
            }
        } else {
            Label("\(b) %", systemImage: "battery.50percent").font(.subheadline.monospacedDigit())
                .foregroundStyle(b < 20 ? .red : .secondary)
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: label.1).font(.title).foregroundStyle(label.2)
                .symbolEffect(.pulse, isActive: ring.status == .recording || ring.status == .syncing)
            VStack(alignment: .leading, spacing: 2) {
                Text(label.0).font(.headline)
                if let e = ring.lastError { Text(e).font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if let b = ring.battery { batteryView(b) }
        }
        .accessibilityElement(children: .combine)
    }
}
