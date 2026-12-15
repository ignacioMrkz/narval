import ActivityKit
import RingCore
import UIKit

/// iOS solo deja crear la actividad con la app abierta, pero si actualizarla en segundo plano.
/// Por eso se deja preparada y vacia, y la foca solo se dibuja al grabar o al recibir la nota.
@MainActor
final class SealIsland {
    typealias State = SealAttributes.ContentState
    private var wanted = State()
    private var updating = false
    private var previewing = false
    private var savedAt: Date?
    /// Preparada: funciona con la app en segundo plano, a cambio de una tarjeta en la pantalla bloqueada.
    private var ready: Bool { UserDefaults.standard.object(forKey: "sealReady") as? Bool ?? true }
    private var enabled: Bool { UserDefaults.standard.object(forKey: "seal") as? Bool ?? true }

    func appActive() {
        guard !previewing else { return }
        Task {
            for a in Activity<SealAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
            if ready || !wanted.isIdle { start() }
        }
    }

    func noteSaved() { savedAt = Date(); show(wanted) }

    private func start() {
        guard enabled, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do { _ = try Activity.request(attributes: SealAttributes(), content: .init(state: wanted, staleDate: nil)) }
        catch { RingLog.add("isla: \(error.localizedDescription)") }
    }

    func show(_ state: State) {
        guard !previewing else { return }
        set(state)
    }

    private func set(_ state: State) {
        wanted = state
        wanted.savedAt = savedAt
        guard !updating else { return }
        updating = true
        Task {
            var sent: State?
            while sent != wanted {
                // entre el fin de la grabacion y la descarga pasa un momento: que no parpadee
                if wanted.isIdle && sent != nil || wanted.isIdle && !previewing { try? await Task.sleep(for: .seconds(2.5)) }
                let next = wanted
                if Activity<SealAttributes>.activities.isEmpty && !next.isIdle { start() }
                for a in Activity<SealAttributes>.activities {
                    if next.isIdle && !ready { await a.end(nil, dismissalPolicy: .immediate) }
                    else { await a.update(.init(state: next, staleDate: nil)) }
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
            set(State(recordingSince: Date()))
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
