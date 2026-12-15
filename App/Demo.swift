import Network
import RingCore
import SwiftUI

extension Notification.Name { static let demo = Notification.Name("demo") }

/// Datos inventados para revisar el diseno en el Mac, sin Bluetooth ni datos reales. Solo si se compila con DEMO.
@MainActor
enum Demo {
    #if DEMO
    static let on = true

    static func fill(_ m: AppModel) async {
        for n in await m.outbox.all() { try? await m.outbox.remove(n.id) }
        let long = "He estado pensando en el taller de primavera. Lo mejor sería hacerlo en tres días y no en dos, porque la gente llega cansada el primer día. El viernes lo dejamos para conocernos y cenar juntos. El sábado sería el día fuerte, con los grupos trabajando desde la mañana. Hay que preguntar si la sala grande está libre y cuánto costaría la comida para veinte personas. También quiero que cada grupo enseñe algo el domingo, aunque esté a medias. Y acordarme de mandar el correo antes del viernes."
        let items: [(String?, String?, String?, Double, Double)] = [
            (long, "Taller de primavera en tres días", "Hacer el taller de viernes a domingo, confirmar la sala y la comida, y mandar el correo antes del viernes.", 0.5, 74),
            ("Llamar al proveedor mañana por la mañana", nil, nil, 2, 5), ("", nil, nil, 3, 2),
            ("Comprar cables y una regleta para la oficina, y mirar si queda sitio en el armario", "Cables y regleta para la oficina", nil, 26, 11)]
        for (text, title, summary, hours, secs) in items {
            guard var n = try? await m.outbox.add(Recording(startedAt: Date().addingTimeInterval(-hours * 3600), frames: Array(repeating: Data(count: 40), count: Int(secs * 50)))) else { continue }
            n.text = text; n.title = title; n.summary = summary; n.status = .needsSend
            try? await m.outbox.update(n)
        }
        var r: [Reading] = []
        for d in 0..<30 {
            let day = Calendar.current.date(byAdding: .day, value: -d, to: Calendar.current.startOfDay(for: Date()))!
            m.health.merge(DaySteps(day: day, steps: 4000 + (d * 2713) % 7000, kcal: 150 + d * 3, meters: 3000 + (d * 1900) % 5000))
            for h in stride(from: 0, to: 24, by: 1) {
                let at = day.addingTimeInterval(Double(h) * 3600)
                guard at < Date() else { continue }
                r.append(Reading(kind: .heart, date: at, value: 58 + (h * 7 + d * 5) % 45)); r.append(Reading(kind: .oxygen, date: at, value: 95 + (h + d) % 5))
            }
        }
        m.health.merge(r)
        var z: [SleepSlot] = []
        for d in 0..<30 {
            let bed = Calendar.current.date(byAdding: .day, value: -d, to: Calendar.current.startOfDay(for: Date()))!.addingTimeInterval(Double(d * 17 % 60) * 60)
            for i in 0..<(78 + d * 7 % 24) { z.append(SleepSlot(date: bed.addingTimeInterval(Double(i) * 300), state: i % 31 == 30 ? .awake : i % 9 == 8 ? .restless : .asleep)) }
        }
        m.health.merge(z)
        await m.reload()
        Task {
            try? await Task.sleep(for: .seconds(1.5)); await shoot("portada")
            try? await Task.sleep(for: .seconds(3)); await shoot("notas")
            for name in ["nota", "seleccionar", "salud", "steps", "heart", "oxygen", "sleep"] {
                NotificationCenter.default.post(name: .demo, object: name)
                try? await Task.sleep(for: .seconds(2)); await shoot(name)
            }
            exit(0)
        }
    }

    /// Dibuja solo la ventana de la app y la manda a este mismo Mac.
    private static func shoot(_ name: String) async {
        guard let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.windows.first }).first else { return }
        let png = UIGraphicsImageRenderer(bounds: w.bounds).pngData { _ in w.drawHierarchy(in: w.bounds, afterScreenUpdates: true) }
        let c = NWConnection(host: "127.0.0.1", port: 8765, using: .tcp)
        c.start(queue: .global())
        await withCheckedContinuation { k in
            c.send(content: Data("\(name)\n".utf8) + png, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in k.resume() })
        }
    }
    #else
    static let on = false
    static func fill(_ m: AppModel) async {}
    #endif
}
