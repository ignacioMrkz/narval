import Foundation

// Protocolo del anillo SR116.
// Trama (little-endian): FE FC | cmd | total | actual | longitud | datos

public enum RingCommand {
    public static let button: UInt16 = 0x28        // [1] pulsado, [2] soltado
    public static let audioState: UInt16 = 0x2F    // [0x10] grabando, [0x40] en reposo
    public static let info: UInt16 = 0x25
    public static let liveAudio: UInt16 = 0x32
    public static let pullAudio: UInt16 = 0x34
    public static let clearAudio: UInt16 = 0x36    // BORRA la nota recien bajada
    public static let fileCount: UInt16 = 0x3D
    public static let heartbeat: UInt16 = 0x3E
    public static let stopTransfer: UInt16 = 0x40
    public static let battery: UInt16 = 0x06
    public static let tapRemote: UInt16 = 0x3B  // [1] los toques mandan ordenes de mando al movil, [0] no
}

public struct RingPacket: Equatable, Sendable {
    public let cmd, total, current: UInt16
    public let data: Data

    public init(cmd: UInt16, total: UInt16 = 1, current: UInt16 = 1, data: Data = Data()) {
        self.cmd = cmd; self.total = total; self.current = current; self.data = data
    }

    public var encoded: Data {
        var d = Data([0xFE, 0xFC])
        for v in [cmd, total, current, UInt16(data.count)] { d.append(UInt8(v & 0xFF)); d.append(UInt8(v >> 8)) }
        return d + data
    }
}

/// Reconstruye paquetes aunque lleguen partidos o pegados en varias notificaciones.
public struct RingParser: Sendable {
    private var buffer: [UInt8] = []
    public init() {}

    public mutating func feed(_ chunk: Data) -> [RingPacket] {
        buffer += chunk
        var out: [RingPacket] = [], i = 0
        func u16(_ at: Int) -> UInt16 { UInt16(buffer[at]) | UInt16(buffer[at + 1]) << 8 }
        while buffer.count - i >= 10 {
            guard buffer[i] == 0xFE, buffer[i + 1] == 0xFC else { i += 1; continue }
            let n = Int(u16(i + 8))
            guard buffer.count - i >= 10 + n else { break }
            out.append(RingPacket(cmd: u16(i + 2), total: u16(i + 4), current: u16(i + 6),
                                  data: Data(buffer[(i + 10)..<(i + 10 + n)])))
            i += 10 + n
        }
        buffer.removeFirst(i)
        return out
    }
}
