import Foundation

public struct Note: Codable, Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case needsText, needsSend, sent }
    public let id: UUID
    public let recordedAt: Date
    public let duration: TimeInterval
    public var text: String?
    public var status: Status
    public var attempts: Int
    public var lastError: String?
    public var title: String?
    public var summary: String?
    /// Version de las instrucciones con que se hizo el titulo, para rehacerlo si mejoran.
    public var titleVersion: Int?
    public var deletedAt: Date?
    /// Bots que ya la tienen. Las notas antiguas no lo guardaban: si constan enviadas, fue a Grok Bot.
    public var delivered: [Destination]?
    /// Pedida a mano para estos bots, aunque sea anterior a conectarlos o esten apagados.
    public var requested: [Destination]?

    /// "Narval, ¿...?": se responde con las demas notas y no va a ningun bot.
    public var isQuestion: Bool?
    public var answer: String?
    public var sources: [UUID]?

    /// Ya se aviso de que no salia, para no repetir el aviso en cada reintento.
    public var warned: Bool?

    /// Reintentos automaticos: a los 15 s, 15 min y 2 h. Luego solo a mano.
    public static let retryDelays: [TimeInterval] = [15, 900, 7200]
    public var failures: Int?
    public var nextTry: Date?
    public func isDue(_ now: Date = Date()) -> Bool { (failures ?? 0) == 0 || nextTry.map { $0 <= now } == true }
    public mutating func markFailed(_ why: String, now: Date = Date()) {
        let f = failures ?? 0
        lastError = why; failures = f + 1
        nextTry = f < Self.retryDelays.count ? now.addingTimeInterval(Self.retryDelays[f]) : nil
    }
    public mutating func clearFailure() { lastError = nil; failures = nil; nextTry = nil; warned = nil }

    public var deliveredTo: [Destination] { delivered ?? (status == .sent ? [.grok] : []) }
    /// `active`: bots encendidos y desde cuando reciben notas.
    public func pending(_ active: [Destination: Date]) -> [Destination] {
        guard deletedAt == nil, text?.isEmpty == false else { return [] }
        return Destination.allCases.filter { d in
            guard !deliveredTo.contains(d) else { return false }
            return requested?.contains(d) == true || (!isLong && isQuestion != true && active[d].map { recordedAt >= $0 } == true)
        }
    }

    /// Las de mas de 5 minutos suelen ser sin querer: se guardan, pero no salen hasta que lo pidas.
    public static let longSeconds: TimeInterval = 300
    public var isLong: Bool { duration > Self.longSeconds }
    /// Nota larga que habria salido sola y espera a que la envies o la borres.
    public func awaitsDecision(_ active: [Destination: Date]) -> Bool {
        isLong && deletedAt == nil && !isSilent && deliveredTo.isEmpty && requested?.isEmpty != false && active.values.contains { recordedAt >= $0 }
    }
    public func hasFailed(_ active: [Destination: Date]) -> Bool { lastError != nil && !pending(active).isEmpty }
    public mutating func markDelivered(_ d: Destination) {
        delivered = deliveredTo + [d]; requested?.removeAll { $0 == d }; status = .sent
    }

    /// Veces que se ha corregido y vuelto a enviar.
    public var revision: Int?
    /// Cambia en cada reenvio: con la misma clave, un bot puede tomar la correccion por un duplicado.
    public var sendKey: String { revision.map { "\(id.uuidString)-\($0)" } ?? id.uuidString }

    /// Texto corregido a mano. `resendTo`: bots que ya tenian la version anterior y deben recibir esta.
    public mutating func correct(_ new: String, resendTo: [Destination] = []) {
        text = new; titleVersion = nil  // el titulo y el resumen se rehacen
        guard !resendTo.isEmpty else { return }
        delivered = deliveredTo.filter { !resendTo.contains($0) }
        requested = (requested ?? []).filter { !resendTo.contains($0) } + resendTo
        revision = (revision ?? 0) + 1; status = .needsSend
        clearFailure()
    }

    public var isSilent: Bool { text?.isEmpty == true || (text == nil && lastError == "No speech detected") }
    public var displayTitle: String {
        let day = recordedAt.formatted(.dateTime.day().month(.abbreviated))
        if let title, !title.isEmpty { return "\(day) · \(title)" }
        return "\(day) · \(isSilent ? String(localized: "No speech") : String(localized: "Voice note"))"  // nunca el principio del texto cortado
    }
}

/// Cola en disco: cada nota es un .json y un .wav. Nada se pierde si se cierra la app o no hay red.
public actor Outbox {
    private let dir: URL
    public init(directory: URL) throws {
        dir = directory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    public nonisolated func audioURL(_ id: UUID) -> URL { dir.appendingPathComponent("\(id).wav") }

    public func add(_ r: Recording) throws -> Note {
        let note = Note(id: UUID(), recordedAt: r.startedAt, duration: r.duration, text: nil,
                        status: .needsText, attempts: 0, lastError: nil)
        try write(RingAudio.wav(from: r.frames), to: audioURL(note.id))
        try update(note)
        return note
    }

    public func update(_ n: Note) throws {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        try write(e.encode(n), to: dir.appendingPathComponent("\(n.id).json"))
    }

    /// Cambia la version que hay en disco, para no pisar lo que se haya hecho mientras tanto.
    public func change(_ id: UUID, _ edit: @Sendable (inout Note) -> Void) throws {
        guard var n = all().first(where: { $0.id == id }) else { return }
        edit(&n)
        try update(n)
    }

    public func remove(_ id: UUID) throws {
        try FileManager.default.removeItem(at: dir.appendingPathComponent("\(id).json"))
        try? FileManager.default.removeItem(at: audioURL(id))
    }

    public func all() -> [Note] {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? d.decode(Note.self, from: Data(contentsOf: $0)) }
            .sorted { $0.recordedAt > $1.recordedAt }
    }

    private func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        // Legible con el movil bloqueado, tras el primer desbloqueo.
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}

public enum Destination: String, Codable, CaseIterable, Sendable, Identifiable {
    case grok, mausbot
    public var id: String { rawValue }
    public var name: String { self == .grok ? "Grok Bot" : "MausBot" }
}

public struct Webhook: Sendable {
    public let url: URL
    public let secret: String?
    public let kind: Destination
    public init?(url: String, secret: String?, kind: Destination = .grok) {
        guard let u = URL(string: url), u.scheme == "https", u.host != nil else { return nil }
        self.url = u; self.secret = secret; self.kind = kind
    }

    /// MausBot da un comando curl con la direccion y la clave dentro: se puede pegar entero.
    public static func parse(command: String) -> (url: String, secret: String)? {
        guard let u = command.firstMatch(of: #/https?://[^\s"'\\]+/#),
              let k = command.firstMatch(of: #/Bearer\s+([^\s"'\\]+)/#) else { return nil }
        return (String(u.0), String(k.1))
    }

    public static func test() -> Note {
        Note(id: UUID(), recordedAt: Date(), duration: 1, text: String(localized: "Connection test from Narval. If you can read this, it works."),
             status: .needsSend, attempts: 0, lastError: nil)
    }

    /// `wait`: segundos que MausBot espera a tener la respuesta antes de contestar "working".
    public func request(for n: Note, wait: Int = 2) throws -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 30 + Double(wait))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(n.sendKey, forHTTPHeaderField: "Idempotency-Key")
        if let secret, !secret.isEmpty { r.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization") }
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let text = n.text ?? ""
        switch kind {
        case .grok:
            struct Body: Encodable { let id, text, context, source: String; let recordedAt: Date; let duration: Double }
            r.httpBody = try e.encode(Body(id: n.sendKey, text: text, context: text, source: "narval",
                                           recordedAt: n.recordedAt, duration: n.duration))
        case .mausbot:
            struct Body: Encodable { let message: String; let wait: Int }
            // MausBot admite 20.000 caracteres por mensaje.
            let message = text.utf16.count <= 20_000 ? text : String(text.prefix(19_000)) + String(localized: "\n\n[Note shortened: the full text is in Narval]")
            r.httpBody = try e.encode(Body(message: message, wait: wait))
        }
        return r
    }
}
