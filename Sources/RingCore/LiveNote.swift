import Foundation

/// Voz en directo mientras se mantiene pulsado (firmware V132-V139): tramas 0x32 con [hora u32][00 00] + N x 40 bytes de Opus.
public struct LiveNote: Sendable {
    public let startedAt: Date
    public private(set) var frames: [Data] = []
    /// Paquetes que no han llegado, segun la numeracion del anillo.
    public private(set) var lost = 0
    private var last: UInt16?
    public var duration: TimeInterval { Double(frames.count) * 0.02 }

    public init(startedAt: Date = Date()) { self.startedAt = startedAt }

    /// Firmwares que mandan el micro del anillo. El 152 de fabrica avisa de la pulsacion, pero no manda audio.
    public static func supported(firmware: Int?) -> Bool { firmware.map { (132...139).contains($0) } ?? false }

    /// Hay que contestar en menos de 500 ms a la pulsacion: [1, 1] = usar el micro del anillo.
    public static let useRingMic = RingPacket(cmd: RingCommand.button, data: Data([1, 1]))

    public mutating func receive(_ p: RingPacket) {
        guard p.cmd == RingCommand.liveAudio, p.data.count >= 6 + Recording.frameBytes else { return }
        if let last {
            // va de 1 a 65535 y vuelve a 1
            let next = last == .max ? 1 : last + 1
            if p.current == last { return }
            if p.current > next { lost += Int(p.current - next) }
        }
        last = p.current
        let body = [UInt8](p.data.dropFirst(6)), n = Recording.frameBytes
        frames += stride(from: 0, to: body.count - n + 1, by: n).map { Data(body[$0..<($0 + n)]) }
    }

    /// nil si fue un roce: menos de medio segundo.
    public var recording: Recording? { duration >= 0.5 ? Recording(startedAt: startedAt, frames: frames) : nil }
}
