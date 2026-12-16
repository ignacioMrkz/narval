import Foundation

public struct Recording: Sendable {
    public static let frameBytes = 40
    public init(startedAt: Date, frames: [Data]) { self.startedAt = startedAt; self.frames = frames }
    /// Hora de inicio segun el reloj del anillo, que va en hora local.
    public let startedAt: Date
    public let frames: [Data]
    public var duration: TimeInterval { Double(frames.count) * 0.02 }
}

/// Logica de bajar notas, sin Bluetooth: entran paquetes, salen acciones.
/// Regla: una nota solo se borra del anillo despues de `saved(ok: true)`.
public struct RingSync: Sendable {
    public enum Action: Equatable, Sendable {
        case send(RingPacket)
        case after(TimeInterval, Step)
        case save              // guardar `finished` y llamar a saved(ok:)
        case recording(Bool)
        case button(Bool)
        case failed(String)
        case idle
    }
    public enum Step: Equatable, Sendable { case askCount, clear }
    public enum LongChoice: Sendable { case download, discard, later }
    private enum State { case idle, counting, pulling, waiting, saving, clearing }

    public private(set) var finished: Recording?
    public var isBusy: Bool { state != .idle }
    /// Paquetes recibidos y totales de la nota que se esta bajando.
    public var progress: (received: Int, total: Int)? {
        state == .pulling && total > 0 ? (parts.count, Int(total)) : nil
    }
    private var state = State.idle
    private var lastSaved: (start: Date, frames: Int)?
    private var repeats = 0
    private var parts: [UInt16: Data] = [:]
    private var total: UInt16 = 0
    private var again = false
    private var advancing = false
    private var recordingNow = false
    private let clearsRing: Bool
    private var thresholdPackets: UInt16

    /// `longNoteThreshold`: segundos a partir de los cuales una nota se para y pregunta. 0 = desactivado.
    public init(clearsRing: Bool, longNoteThreshold: TimeInterval = 0) {
        self.clearsRing = clearsRing
        self.thresholdPackets = Self.packets(longNoteThreshold)
    }

    private static func packets(_ seconds: TimeInterval) -> UInt16 {
        seconds > 0 ? UInt16(min(65000.0, seconds / 0.24)) : 0
    }
    /// Cambia el umbral en caliente, sin reiniciar nada.
    public mutating func setLongNoteThreshold(_ seconds: TimeInterval) { thresholdPackets = Self.packets(seconds) }

    // Notas largas: ids (los 4 bytes de marca de tiempo) ya decididos por el usuario.
    private var waitingID: Data?
    private var waitingTotal: UInt16 = 0
    private var forceIDs: Set<Data> = []    // bajar entera pese al limite
    private var discardIDs: Set<Data> = []  // bajar y borrar sin guardar
    private var skipIDs: Set<Data> = []     // "mas tarde": no volver a preguntar esta sesion
    /// Segundos de la nota larga que espera tu decision, o nil.
    public var waitingSeconds: Double? { state == .waiting ? Double(waitingTotal) * 0.24 : nil }
    public var isWaiting: Bool { state == .waiting }

    /// Decide que hacer con la nota larga que esta esperando.
    public mutating func decideLong(_ choice: LongChoice) -> [Action] {
        guard state == .waiting, let id = waitingID else { return [] }
        waitingID = nil; waitingTotal = 0; state = .idle; again = false
        switch choice {
        case .download: forceIDs.insert(id)
        case .discard:  forceIDs.insert(id); discardIDs.insert(id)
        case .later:    skipIDs.insert(id); return [.idle]
        }
        return start()
    }

    /// Primer paquete de una nota: aqui ya se sabe su duracion (p.total paquetes).
    private mutating func onFirstPacket(_ p: RingPacket) -> [Action] {
        advancing = false
        let id = Data(p.data.prefix(4))
        let tot = p.total
        if thresholdPackets > 0, tot > thresholdPackets, !forceIDs.contains(id) {
            if skipIDs.contains(id) {  // ya la pospusiste: parar sin volver a preguntar
                state = .idle; parts = [:]; total = 0; again = false
                return [.send(RingPacket(cmd: RingCommand.stopTransfer)), .idle]
            }
            state = .waiting; waitingID = id; waitingTotal = tot; parts = [:]; total = 0
            return [.send(RingPacket(cmd: RingCommand.stopTransfer))]
        }
        state = .pulling; parts = [1: p.data]; total = tot
        return tot <= 1 ? assemble() : []
    }

    public mutating func start() -> [Action] {
        guard state == .idle else { again = true; return [] }
        guard !recordingNow else { return [] }
        state = .counting; advancing = false
        return [.send(RingPacket(cmd: RingCommand.stopTransfer)), .after(1.2, .askCount)]
    }

    public mutating func step(_ s: Step) -> [Action] {
        switch s {
        case .askCount where state == .counting: return [.send(RingPacket(cmd: RingCommand.fileCount))]
        // Se cuenta otra vez justo antes de borrar: puede haber notas grabadas durante la descarga.
        case .clear where state == .clearing:
            return recordingNow ? [.after(1, .clear)] : [.send(RingPacket(cmd: RingCommand.fileCount))]
        default: return []
        }
    }

    /// Solo a peticion del usuario. El anillo ignora el borrado de una nota a medias, asi que
    /// se termina de bajar y entonces se borra sin guardarla. Volver a llamar lo deshace.
    public mutating func toggleDiscard() {
        guard state == .pulling, let id = parts[1]?.prefix(4) else { return }
        discardID = discardID == Data(id) ? nil : Data(id)
    }
    public var discarding: Bool { discardID != nil && parts[1].map { Data($0.prefix(4)) } == discardID }
    private var discardID: Data?

    public mutating func receive(_ p: RingPacket) -> [Action] {
        let first = p.data.first
        switch p.cmd {
        case RingCommand.button where first == 1 || first == 2:
            return [.button(first == 1)]
        // Bits: 0x10 empieza a grabar, 0x40 termina, 0x20 hay una descarga en curso.
        case RingCommand.audioState where (first ?? 0) & 0x10 != 0:
            guard !recordingNow else { return [] }
            recordingNow = true
            return [.recording(true)]
        // El 152 termina con 0x40 y el V132 puede volver a 0: basta con que se apague 0x10.
        case RingCommand.audioState where first != nil:
            guard recordingNow else { return [] }
            recordingNow = false
            return [.recording(false)] + start()
        case RingCommand.fileCount where state == .clearing && p.data.count >= 2:
            let left = max(0, count(p) - 1)
            state = .counting; advancing = left > 0
            return [.send(RingPacket(cmd: RingCommand.clearAudio, data: Data([UInt8(left & 0xFF), UInt8(left >> 8)]))),
                    .after(0.8, .askCount)]
        case RingCommand.fileCount where state == .counting && p.data.count >= 2:
            guard count(p) > 0 else { return finish() }
            return pull()
        // Primer paquete (tambien el que el anillo manda solo tras borrar): aqui se sabe la duracion.
        case RingCommand.pullAudio where (state == .pulling || (state == .counting && advancing)) && p.current == 1 && p.data.count > 6:
            return onFirstPacket(p)
        case RingCommand.pullAudio where state == .pulling && p.data.count > 6:
            total = p.total
            parts[p.current] = p.data
            return p.current >= total ? assemble() : []
        // Paquetes en vuelo tras parar por una nota larga: se ignoran.
        case RingCommand.pullAudio where state == .waiting:
            return []
        default: return []
        }
    }

    public mutating func saved(ok: Bool) -> [Action] {
        guard state == .saving else { return [] }
        finished = nil
        if !ok { lastSaved = nil }
        guard ok else { state = .idle; return [.failed(String(localized: "Could not save; the note is still on the ring"))] }
        guard clearsRing else { return finish() }  // sin borrar, el anillo repetiria la misma nota
        state = .clearing; total = 0
        return [.after(0.1, .clear)]
    }

    private func count(_ p: RingPacket) -> Int {
        Int(p.data[p.data.startIndex]) | Int(p.data[p.data.startIndex + 1]) << 8
    }

    /// Conexion perdida o transferencia parada: se descarta lo parcial y no se borra nada.
    public mutating func abort(_ reason: String) -> [Action] {
        guard state == .counting || state == .pulling || state == .waiting || state == .clearing else { return [] }
        state = .idle; parts = [:]; total = 0; again = false; waitingID = nil; waitingTotal = 0
        return [.failed(reason)]
    }

    public mutating func disconnected() { _ = abort(""); recordingNow = false }

    private mutating func pull() -> [Action] {
        state = .pulling; parts = [:]; total = 0
        return [.send(RingPacket(cmd: RingCommand.pullAudio))]
    }

    private mutating func finish() -> [Action] {
        state = .idle
        if again { again = false; return start() }
        return [.idle]
    }

    private mutating func assemble() -> [Action] {
        guard total > 0, parts.count == Int(total) else {
            return abort(String(localized: "Incomplete note (\(parts.count)/\(Int(total))); it is still on the ring"))
        }
        let ordered = (1...total).compactMap { parts[$0] }
        guard ordered.count == Int(total) else { return abort(String(localized: "Some data is missing; the note is still on the ring")) }
        let secs = [UInt8](ordered[0].prefix(4)).enumerated().reduce(0) { $0 + Int($1.element) << (8 * $1.offset) }
        let frames = ordered.flatMap { part -> [Data] in
            let body = [UInt8](part.dropFirst(6)), n = Recording.frameBytes
            return stride(from: 0, to: body.count - n + 1, by: n).map { Data(body[$0..<($0 + n)]) }
        }
        let rec = Recording(startedAt: RingClock.date(secs), frames: frames)
        let noteID = Data(ordered[0].prefix(4))
        let unwanted = discarding || discardIDs.contains(noteID)
        forceIDs.remove(noteID); discardIDs.remove(noteID)
        parts = [:]
        if unwanted {
            repeats += 1
            guard repeats <= 2 else { discardID = nil; repeats = 0; return abort(String(localized: "The ring is not deleting the discarded note")) }
            state = .clearing
            return [.after(0.1, .clear)]
        }
        if clearsRing, let l = lastSaved, l.start == rec.startedAt, l.frames == frames.count {
            repeats += 1  // ya guardada, pero el anillo no la borro: se reintenta sin duplicarla
            guard repeats <= 2 else { return abort(String(localized: "The ring is not deleting a note that was already saved")) }
            state = .clearing
            return [.after(0.1, .clear)]
        }
        lastSaved = (rec.startedAt, frames.count); repeats = 0
        finished = rec
        state = .saving
        return [.save]
    }
}
