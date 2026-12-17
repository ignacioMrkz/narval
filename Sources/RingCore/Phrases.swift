import Foundation

/// Parte lo que oye el micro en frases, por los silencios. Mientras se habla va dando borradores. Audio mono a 16 kHz.
public struct Phrases: Sendable {
    public enum Event: Sendable { case draft([Float]), phrase([Float]) }
    public static let rate = 16_000
    private static let frame = 320  // 20 ms
    private var rest: [Float] = [], before: [Float] = [], current: [Float] = []
    private var floor: Float = 0.004
    public private(set) var talking = false
    private var voiced = 0, quiet = 0, loud = 0, drafted = 0
    public init() {}

    public mutating func feed(_ samples: [Float]) -> [Event] {
        rest += samples
        var out: [Event] = [], i = 0
        while rest.count - i >= Self.frame { if let e = step(Array(rest[i..<(i + Self.frame)])) { out.append(e) }; i += Self.frame }
        rest.removeFirst(i)
        return out
    }

    /// Lo que quede al parar.
    public mutating func finish() -> Event? { talking ? close() : nil }

    private mutating func step(_ f: [Float]) -> Event? {
        let level = (f.reduce(0) { $0 + $1 * $1 } / Float(f.count)).squareRoot()
        floor = level < floor ? max(0.0005, level) : floor + (level - floor) * 0.001  // se acostumbra al ruido del sitio
        let voice = level > max(0.006, floor * 3)
        guard talking else {
            before += f
            loud = voice ? loud + 1 : 0
            if loud >= 3 { talking = true; current = before; before = []; voiced = loud; quiet = 0; loud = 0; drafted = 0 }
            else if before.count > Self.rate * 2 / 5 { before.removeFirst(Self.frame) }  // 0,4 s de antes, para no comerse la primera silaba
            return nil
        }
        current += f
        if voice { voiced += 1; quiet = 0 } else { quiet += 1 }
        if quiet >= 35 || current.count >= Self.rate * 15 { return close() }  // 0,7 s callado
        if voice, voiced >= 25, current.count - drafted >= Self.rate * 3 / 2 { drafted = current.count; return .draft(current) }
        return nil
    }

    private mutating func close() -> Event? {
        let all = current, enough = voiced >= 12  // menos de un cuarto de segundo es un golpe o una tos
        talking = false; current = []; before = []; voiced = 0; quiet = 0
        return enough ? .phrase(all) : nil
    }
}
