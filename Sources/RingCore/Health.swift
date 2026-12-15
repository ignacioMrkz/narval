import Foundation

public enum HealthKind: String, Codable, Sendable {
    case heart, oxygen
    public var valid: ClosedRange<Int> { self == .heart ? 30...230 : 70...100 }
}

public struct Reading: Codable, Hashable, Identifiable, Sendable {
    public let kind: HealthKind
    public let date: Date
    public let value: Int
    public var id: String { "\(kind.rawValue)\(Int(date.timeIntervalSince1970))" }
    public init(kind: HealthKind, date: Date, value: Int) { self.kind = kind; self.date = date; self.value = value }
}

public struct DaySteps: Codable, Hashable, Identifiable, Sendable {
    public let day: Date
    public let steps, kcal, meters: Int
    public var id: Date { day }
    public init(day: Date, steps: Int, kcal: Int, meters: Int) { self.day = day; self.steps = steps; self.kcal = kcal; self.meters = meters }
}

/// Tramo de 5 minutos. El anillo solo mide movimiento: no distingue sueno profundo o REM.
public struct SleepSlot: Codable, Hashable, Identifiable, Sendable {
    public enum State: Int, Codable, Sendable { case asleep, restless, awake }
    public let date: Date
    public let state: State
    public var id: Date { date }
    public init(date: Date, state: State) { self.date = date; self.state = state }
}

public struct Night: Identifiable, Equatable, Sendable {
    /// Dia en que te despiertas.
    public let day: Date
    public let slots: [SleepSlot]
    public var id: Date { day }
    public var start: Date { slots[0].date }
    public var end: Date { slots[slots.count - 1].date.addingTimeInterval(300) }
    public var asleep: TimeInterval { Double(slots.filter { $0.state != .awake }.count) * 300 }
    public var awake: TimeInterval { Double(slots.filter { $0.state == .awake }.count) * 300 }

    /// De mediodia a mediodia, sin el rato despierto de antes y despues.
    public static func group(_ slots: [SleepSlot]) -> [Night] {
        Dictionary(grouping: slots) { Calendar.current.startOfDay(for: $0.date.addingTimeInterval(12 * 3600)) }
            .compactMap { day, s in
                let s = s.sorted { $0.date < $1.date }
                guard let a = s.firstIndex(where: { $0.state != .awake }), let b = s.lastIndex(where: { $0.state != .awake }) else { return nil }
                return Night(day: day, slots: Array(s[a...b]))
            }.sorted { $0.day < $1.day }
    }
}

/// El reloj del anillo va en hora local.
public enum RingClock {
    /// Cambios de zona horaria: [hora del anillo, desfase]. Sin esto, al viajar se desplazarian los registros viejos.
    static let key = "ringOffsets"

    public static func date(_ secs: Int, defaults: UserDefaults = .standard) -> Date {
        let changes = defaults.array(forKey: key) as? [[Int]] ?? []
        let wall = Date(timeIntervalSince1970: Double(secs))
        let offset = (changes.last { $0[0] <= secs } ?? changes.first)?[1] ?? TimeZone.current.secondsFromGMT(for: wall)
        return wall.addingTimeInterval(-Double(offset))
    }

    /// Llamar al poner en hora el anillo.
    public static func noteSet(now: Date = Date(), offset: Int = TimeZone.current.secondsFromGMT(), defaults: UserDefaults = .standard) {
        var changes = defaults.array(forKey: key) as? [[Int]] ?? []
        guard changes.last?[1] != offset else { return }
        changes.append([Int(now.timeIntervalSince1970) + offset, offset])
        defaults.set(Array(changes.suffix(20)), forKey: key)
    }

    public static func packet(now: Date = Date()) -> RingPacket {
        let s = Int(now.timeIntervalSince1970) + TimeZone.current.secondsFromGMT(for: now)
        return RingPacket(cmd: 0x01, data: Data((0..<6).map { UInt8((s >> (8 * $0)) & 0xFF) } + [0]))
    }
}

public enum HealthParser {
    private static func int(_ b: [UInt8], _ at: Int, _ n: Int) -> Int { (0..<n).reduce(0) { $0 | Int(b[at + $1]) << (8 * $1) } }

    /// Registros de 14 bytes: [u32 hora][00 00][pulso][oxigeno][...]
    public static func records(_ data: Data, now: Date = Date()) -> [Reading] {
        let b = [UInt8](data)
        return stride(from: 0, to: max(0, b.count - 13), by: 14).flatMap { o -> [Reading] in
            let at = RingClock.date(int(b, o, 4))
            guard at > now.addingTimeInterval(-31 * 86400), at < now.addingTimeInterval(3600) else { return [] }
            return [(HealthKind.heart, Int(b[o + 6])), (.oxygen, Int(b[o + 7]))]
                .filter { $0.0.valid.contains($0.1) }.map { Reading(kind: $0.0, date: at, value: $0.1) }
        }
    }

    /// Registros de 8 bytes cada 5 minutos: [u32 hora][00 00][movimiento][0 dormido, 1 inquieto, 2 despierto]
    public static func sleep(_ data: Data, now: Date = Date()) -> [SleepSlot] {
        let b = [UInt8](data)
        return stride(from: 0, to: max(0, b.count - 7), by: 8).compactMap { o in
            let at = RingClock.date(int(b, o, 4))
            guard at > now.addingTimeInterval(-31 * 86400), at < now.addingTimeInterval(3600),
                  let s = SleepSlot.State(rawValue: Int(b[o + 7])) else { return nil }
            return SleepSlot(date: at, state: s)
        }
    }

    /// 0x1D: [u32 hora][00 00][u32 pasos][u16 kcal][u16 metros]
    public static func steps(_ data: Data, now: Date = Date()) -> DaySteps? {
        let b = [UInt8](data)
        guard b.count >= 14 else { return nil }
        let at = RingClock.date(int(b, 0, 4)), steps = int(b, 6, 4)
        guard abs(at.timeIntervalSince(now)) < 2 * 86400, steps < 200_000 else { return nil }
        return DaySteps(day: Calendar.current.startOfDay(for: at), steps: steps, kcal: int(b, 10, 2), meters: int(b, 12, 2))
    }
}

/// Historial en el iPhone: el anillo solo recuerda unos dias, aqui se conserva.
@MainActor
public final class HealthStore: ObservableObject {
    @Published public private(set) var readings: [Reading] = []  // de antigua a reciente
    @Published public private(set) var days: [DaySteps] = []
    @Published public private(set) var nights: [Night] = []
    private var slots: [SleepSlot] = []
    private struct File: Codable { var readings: [Reading]; var days: [DaySteps]; var sleep: [SleepSlot]? }
    private let url: URL

    public init(url: URL) {
        self.url = url
        if let d = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: d) {
            readings = f.readings; days = f.days; slots = f.sleep ?? []; nights = Night.group(slots)
        }
    }

    public func merge(_ new: [Reading]) {
        let known = Set(readings.map(\.id))
        let added = new.filter { !known.contains($0.id) }
        guard !added.isEmpty else { return }
        readings = (readings + Set(added)).sorted { $0.date < $1.date }
        save()
    }

    public func merge(_ new: [SleepSlot]) {
        let known = Set(slots.map(\.date))
        let added = new.filter { !known.contains($0.date) }
        guard !added.isEmpty else { return }
        slots += added; nights = Night.group(slots)
        save()
    }

    public func merge(_ d: DaySteps) {
        if let i = days.firstIndex(where: { Calendar.current.isDate($0.day, inSameDayAs: d.day) }) {
            guard d.steps > days[i].steps else { return }  // si el anillo se reinicia, se queda el mayor
            days[i] = d
        } else { days = (days + [d]).sorted { $0.day < $1.day } }
        save()
    }

    public func of(_ k: HealthKind, since: Date = .distantPast) -> [Reading] { readings.filter { $0.kind == k && $0.date >= since } }

    private func save() {
        guard let d = try? JSONEncoder().encode(File(readings: readings, days: days, sleep: slots)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try? d.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? d.write(to: url, options: .atomic)
        #endif
    }
}
