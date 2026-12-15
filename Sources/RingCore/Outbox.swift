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
    /// Pedida a mano: se envia aunque sea anterior a conectar el bot.
    public var sendAnyway: Bool?

    public var isSilent: Bool { text?.isEmpty == true || (text == nil && lastError == "No speech detected") }
    public var displayTitle: String {
        let day = recordedAt.formatted(.dateTime.day().month(.abbreviated))
        if let title, !title.isEmpty { return "\(day) · \(title)" }
        return "\(day) · \(isSilent ? "Sin voz" : "Nota de voz")"  // nunca el principio del texto cortado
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

public struct Webhook: Sendable {
    public let url: URL
    public let secret: String?
    public init?(url: String, secret: String?) {
        guard let u = URL(string: url), u.scheme == "https", u.host != nil else { return nil }
        self.url = u; self.secret = secret
    }

    public static func test() -> Note {
        Note(id: UUID(), recordedAt: Date(), duration: 1, text: "Prueba de conexión desde Narval. Si lees esto, funciona.",
             status: .needsSend, attempts: 0, lastError: nil)
    }

    public func request(for n: Note) throws -> URLRequest {
        struct Body: Encodable { let id, text, context, source: String; let recordedAt: Date; let duration: Double }
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(n.id.uuidString, forHTTPHeaderField: "Idempotency-Key")
        if let secret, !secret.isEmpty { r.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization") }
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        r.httpBody = try e.encode(Body(id: n.id.uuidString, text: n.text ?? "", context: n.text ?? "", source: "narval",
                                       recordedAt: n.recordedAt, duration: n.duration))
        return r
    }
}
