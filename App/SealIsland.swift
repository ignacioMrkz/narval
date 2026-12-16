import ActivityKit
import RingCore
import UIKit
import UserNotifications

/// iOS solo deja crear la actividad con la app abierta, pero si actualizarla en segundo plano.
/// Por eso se deja preparada y vacia, y la foca solo se dibuja al grabar o al recibir la nota.
@MainActor
final class SealIsland {
    typealias State = SealAttributes.ContentState
    private var wanted = State(canHold: canHold)
    private static var canHold: Bool { UserDefaults.standard.bool(forKey: RingClient.holdKey) }
    private var updating = false
    private var previewing = false
    private var savedAt: Date?
    /// Preparada: funciona con la app en segundo plano, a cambio de una tarjeta en la pantalla bloqueada.
    private var ready: Bool { UserDefaults.standard.object(forKey: "sealReady") as? Bool ?? true }
    private var enabled: Bool { UserDefaults.standard.object(forKey: "seal") as? Bool ?? true }

    func appActive() {
        guard !previewing else { return }
        // Primero la nueva y luego se quitan las viejas: si sales de la app a mitad, nunca se queda sin tarjeta.
        let old = Activity<SealAttributes>.activities
        let wants = enabled && (ready || !wanted.isIdle)
        guard !wants || start() else { return }
        Task { for a in old { await a.end(nil, dismissalPolicy: .immediate) } }
    }

    func gestureChanged() { show(wanted) }
    func noteSaved() { savedAt = Date(); show(wanted) }

    @discardableResult private func start() -> Bool {
        guard enabled, ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        do { _ = try Activity.request(attributes: SealAttributes(), content: .init(state: wanted, staleDate: nil)); return true }
        catch { RingLog.add("isla: \(error.localizedDescription)"); return false }
    }

    private static let recordingNote = "grabando"
    private var announced: Date?
    /// Al mantener pulsado se termina soltando; con 4 toques, manteniendo.
    private var howToStop: String { wanted.live == true ? String(localized: "Release to finish") : String(localized: "Press and hold to stop") }

    /// Al empezar a grabar con el iPhone bloqueado o en otra app: enciende la pantalla, sin sonido para no colarse en la nota.
    private func announcement(_ s: State) -> AlertConfiguration? {
        guard let since = s.recordingSince, since != announced else { return nil }
        announced = since
        guard UIApplication.shared.applicationState != .active else { return nil }
        guard Activity<SealAttributes>.activities.isEmpty else {
            RingLog.add("isla: aviso de grabando")
            return AlertConfiguration(title: "Recording", body: "\(howToStop)", sound: .named("silencio.caf"))
        }
        // Sin tarjeta (iOS la quita a las 8 horas y no deja crearla desde fuera de la app): notificacion normal.
        RingLog.add("isla: sin tarjeta, notificacion de grabando")
        let c = UNMutableNotificationContent()
        c.title = String(localized: "🦭 Recording"); c.body = howToStop
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.recordingNote, content: c, trigger: nil))
        return nil
    }

    func show(_ state: State) {
        guard !previewing else { return }
        set(state)
    }

    private func set(_ state: State) {
        wanted = state
        wanted.savedAt = savedAt
        wanted.canHold = Self.canHold
        guard !updating else { return }
        updating = true
        Task {
            var sent: State?
            while sent != wanted {
                // entre el fin de la grabacion y la descarga pasa un momento: que no parpadee
                if wanted.isIdle && sent != nil || wanted.isIdle && !previewing { try? await Task.sleep(for: .seconds(2.5)) }
                let next = wanted
                if Activity<SealAttributes>.activities.isEmpty && !next.isIdle { start() }
                let alert = announcement(next)
                if next.recordingSince == nil { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.recordingNote]) }
                for a in Activity<SealAttributes>.activities {
                    if next.isIdle && !ready { await a.end(nil, dismissalPolicy: .immediate) }
                    else { await a.update(.init(state: next, staleDate: nil), alertConfiguration: alert) }
                }
                sent = next
            }
            updating = false
        }
    }

    func preview() {
        guard !previewing else { return }
        previewing = true
        let bg = UIApplication.shared.beginBackgroundTask()
        Task {
            set(State(recordingSince: Date(), live: Self.canHold))
            try? await Task.sleep(for: .seconds(11))
            set(State(syncing: true))
            try? await Task.sleep(for: .seconds(9))
            previewing = false
            set(State())
            try? await Task.sleep(for: .seconds(4))
            UIApplication.shared.endBackgroundTask(bg)
        }
    }
}
