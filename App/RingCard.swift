import RingCore
import SwiftUI

struct RingCard: View {
    @EnvironmentObject private var ring: RingClient
    @State private var confirm = false
    @State private var confirmLong = false

    private var label: (String, String, Color) {
        if ring.recordingSince != nil { return ("Grabando…", "record.circle.fill", .red) }
        return switch ring.status {
        case .bluetoothOff: ("Bluetooth apagado", "antenna.radiowaves.left.and.right.slash", .secondary)
        case .unauthorized: ("Sin permiso de Bluetooth", "lock", .red)
        case .paused: ("Anillo desconectado", "circle.slash", .secondary)
        case .searching: ("Buscando el anillo…", "magnifyingglass", .secondary)
        case .connecting: ("Esperando al anillo…", "circle.dotted", .secondary)
        case .ready: ("Anillo conectado", "circle.circle.fill", .green)
        case .recording: ("Grabando…", "record.circle.fill", .red)
        case .syncing: ("Recogiendo notas…", "arrow.down.circle.fill", .blue)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: toggle) { header.contentShape(.rect) }
                .buttonStyle(.plain).allowsHitTesting(canToggle)
                .accessibilityHint(canToggle && hint == nil ? "Desconecta el anillo" : "")
                .sensoryFeedback(.impact, trigger: ring.status == .paused)
            if let start = ring.recordingSince { recording(start) }
            if let secs = ring.waitingLongNote { longNote(secs) }
            else if let d = ring.download { downloading(d) }
        }
        .padding(.vertical, 6)
        .confirmationDialog("¿Borrar esta nota del anillo?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Borrar sin guardar", role: .destructive) { ring.toggleDiscard() }
        } message: { Text("Primero tiene que terminar de bajar: el anillo no deja borrarla antes.") }
        .confirmationDialog("¿Borrar esta nota del anillo?", isPresented: $confirmLong, titleVisibility: .visible) {
            Button("Borrar sin guardar", role: .destructive) { ring.discardLongNote() }
        } message: { Text("Se descargará para poder borrarla; puede tardar un par de minutos.") }
    }

    /// Nota larga parada: tú decides qué hacer antes de gastar la descarga.
    private func longNote(_ secs: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Nota larga de \(clock(Int(secs)))", systemImage: "exclamationmark.circle.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
            Text("¿La bajo? Las cortas se bajan solas.").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("Descargar") { ring.downloadLongNote() }.buttonStyle(.borderedProminent)
                Button("Dejarla") { ring.laterLongNote() }.buttonStyle(.bordered)
                Button("Borrar", role: .destructive) { confirmLong = true }.buttonStyle(.bordered)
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
        case .paused: "Toca para conectar"
        case .bluetoothOff: "Toca para activarlo"
        case .unauthorized: "Toca para dar permiso en Ajustes"
        default: nil
        }
    }

    private func recording(_ start: Date) -> some View {
        TimelineView(.periodic(from: start, by: 1)) { t in
            let s = max(0, Int(t.date.timeIntervalSince(start)))
            VStack(alignment: .leading, spacing: 2) {
                Text(clock(s)).font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(.red)
                Text(s < 120 ? "Mantén pulsado para parar" : "Sigue grabando. Mantén pulsado para parar")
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
                if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
                if let e = ring.lastError { Text(e).font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if let b = ring.battery, ring.status != .paused { batteryView(b) }
        }
        .accessibilityElement(children: .combine)
    }
}
