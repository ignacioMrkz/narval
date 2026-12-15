import ActivityKit
import Foundation

struct SealAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var recordingSince: Date?
        var syncing = false
        var savedAt: Date?
        /// Origen del bucle de la animacion.
        var loop = Date()
        var isIdle: Bool { recordingSince == nil && !syncing }

        static func == (a: Self, b: Self) -> Bool { a.recordingSince == b.recordingSince && a.syncing == b.syncing && a.savedAt == b.savedAt }
        func hash(into h: inout Hasher) { h.combine(recordingSince); h.combine(syncing); h.combine(savedAt) }
    }
}
