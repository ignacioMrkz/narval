import ActivityKit
import Foundation

struct SealAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var recordingSince: Date?
        var syncing = false
        var savedAt: Date?
        /// Se esta manteniendo pulsado: termina al soltar. Opcionales para poder leer tarjetas de versiones anteriores.
        var live: Bool?
        var canHold: Bool?
        /// Origen del bucle de la animacion.
        var loop = Date()
        var isIdle: Bool { recordingSince == nil && !syncing }

        static func == (a: Self, b: Self) -> Bool { a.recordingSince == b.recordingSince && a.syncing == b.syncing && a.savedAt == b.savedAt && a.live == b.live && a.canHold == b.canHold }
        func hash(into h: inout Hasher) { h.combine(recordingSince); h.combine(syncing); h.combine(savedAt); h.combine(live); h.combine(canHold) }
    }
}
