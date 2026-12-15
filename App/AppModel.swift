import Combine
import Network
import RingCore
import Speech
import SwiftUI
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var notes: [Note] = []
    @Published private(set) var trash: [Note] = []
    let health = HealthStore(url: .applicationSupportDirectory.appending(path: Demo.on ? "demo.json" : "salud.json"))
    private var described = Set<UUID>()
    @Published var error: String?
    let ring = RingClient(clearsRing: true, demo: Demo.on)
    let outbox: Outbox
    let island = SealIsland()
    private var bag = Set<AnyCancellable>()
    private let network = NWPathMonitor()
    private var working = false, workAgain = false

    init() {
        let dir = URL.applicationSupportDirectory.appending(path: Demo.on ? "DemoNotas" : "Notas")
        outbox = try! Outbox(directory: dir)  // sin disco no hay app posible
        ring.health = health
        ring.onRecording = { [weak self] rec in await self?.store(rec) ?? false }
        network.pathUpdateHandler = { [weak self] path in
            if path.status == .satisfied { Task { @MainActor in await self?.process() } }
        }
        network.start(queue: .main)
        ring.$recordingSince.combineLatest(ring.$download)
            .map { since, download in SealAttributes.ContentState(recordingSince: since, syncing: download != nil) }
            .removeDuplicates()
            .sink { [weak self] in self?.island.show($0) }
            .store(in: &bag)
        ring.$recordingSince.removeDuplicates().sink { LongRecordingAlert.update(since: $0) }.store(in: &bag)
        Task {
            #if DEBUG
            if Demo.on { await Demo.fill(self) }
            #endif
            await reload()
            await erase(trash.filter { $0.deletedAt! < Date().addingTimeInterval(-30 * 86400) }.map(\.id))
        }
    }

    var webhook: Webhook? { Webhook(url: Keychain.get("webhookURL") ?? "", secret: Keychain.get("webhookSecret")) }

    func askPermissions() async {
        if Demo.on { return }
        _ = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        await process()
    }

    private func store(_ rec: Recording) async -> Bool {
        do { _ = try await outbox.add(rec); island.noteSaved() } catch { self.error = "No se pudo guardar: \(error.localizedDescription)"; return false }
        await reload()
        Task { await process() }
        return true
    }

    func reload() async {
        let all = await outbox.all()
        notes = all.filter { $0.deletedAt == nil }
        trash = all.filter { $0.deletedAt != nil }.sorted { $0.deletedAt! > $1.deletedAt! }
    }

    func bin(_ ids: [UUID]) async { await each(ids) { $0.deletedAt = Date() } }
    func restore(_ ids: [UUID]) async { await each(ids) { $0.deletedAt = nil }; await process() }
    func erase(_ ids: [UUID]) async {
        for id in ids { do { try await outbox.remove(id) } catch { self.error = error.localizedDescription } }
        if !ids.isEmpty { await reload() }
    }

    private func each(_ ids: [UUID], _ edit: @Sendable (inout Note) -> Void) async {
        for id in ids { do { try await outbox.change(id, edit) } catch { self.error = error.localizedDescription } }
        await reload()
    }

    func retry(_ note: Note) async {
        var n = note
        if n.text?.isEmpty != false { n.text = nil; n.status = .needsText } else { n.status = .needsSend }
        n.attempts = 0; n.lastError = nil
        await save(n)
        await each([n.id]) { $0.sendAnyway = true }
        await process()
    }

    /// Transcribe y envia todo lo pendiente. Se puede llamar siempre: si ya trabaja, repite al acabar.
    func process() async {
        guard !Demo.on else { return }
        guard !working else { workAgain = true; return }
        working = true
        let bg = UIApplication.shared.beginBackgroundTask()
        defer { working = false; UIApplication.shared.endBackgroundTask(bg) }
        repeat {
            workAgain = false
            for n in await outbox.all().sorted(by: { $0.duration < $1.duration }) where n.status != .sent && n.deletedAt == nil { await advance(n) }
            for n in await outbox.all() where n.titleVersion != Describer.version && n.deletedAt == nil && n.text?.isEmpty == false && described.insert(n.id).inserted {
                guard let d = await Describer.describe(n.text ?? "") else { continue }
                await each([n.id]) { $0.title = d.title; $0.summary = d.summary; $0.titleVersion = Describer.version }
            }
        } while workAgain
    }

    private func advance(_ note: Note) async {
        var n = note
        if n.status == .needsText {
            guard n.attempts < 3 else { return }  // "Reintentar" pone el contador a cero
            do {
                let text = try await Transcriber.text(of: outbox.audioURL(n.id), limit: max(60, n.duration))
                n.text = text; n.status = .needsSend; n.lastError = nil
            } catch let e as NSError where e.domain == "kAFAssistantErrorDomain" && e.code == 1110 {
                n.text = ""; n.status = .needsSend; n.lastError = nil  // no hay voz
            } catch { n.lastError = error.localizedDescription; n.attempts += 1 }
            RingLog.add("texto de nota de \(n.duration) s: \(n.lastError ?? "bien")")
            await save(n)
        }
        let since = UserDefaults.standard.object(forKey: "webhookSince") as? Date ?? .distantPast
        guard n.status == .needsSend, n.text?.isEmpty == false, let webhook, n.sendAnyway == true || n.recordedAt >= since else { return }
        do {
            try await Self.post(n, to: webhook)
            n.status = .sent; n.lastError = nil
            notify(n.text ?? "")
        } catch { n.lastError = error.localizedDescription; n.attempts += 1 }
        await save(n)
    }

    static func post(_ n: Note, to webhook: Webhook) async throws {
        let (_, response) = try await URLSession.shared.data(for: webhook.request(for: n))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        RingLog.add("envio al bot: \(code)")
        guard (200..<300).contains(code) else { throw SendError.http(code) }
    }

    private func save(_ n: Note) async {
        await each([n.id]) { $0.text = n.text; $0.status = n.status; $0.attempts = n.attempts; $0.lastError = n.lastError }
    }

    private func notify(_ text: String) {
        let c = UNMutableNotificationContent()
        c.title = "Idea enviada"; c.body = text
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

/// Se programa al empezar a grabar, asi que salta aunque iOS haya dormido la app.
enum LongRecordingAlert {
    static let id = "grabacion-larga"
    static func update(since: Date?) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
        guard let since else { return }
        let c = UNMutableNotificationContent()
        c.title = "🦭 Sigo grabando"
        c.body = "Llevas 2 minutos. Da 4 toques al anillo para parar."
        c.sound = .default  // el sonido es lo que hace vibrar el iPhone
        let wait = max(1, since.addingTimeInterval(120).timeIntervalSinceNow)
        center.add(UNNotificationRequest(identifier: id, content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)))
    }
}

enum SendError: LocalizedError {
    case http(Int)
    var errorDescription: String? {
        guard case .http(let c) = self else { return nil }
        return switch c {
        case 401, 403: "El bot no acepta la clave (\(c))"
        case 404: "No se encuentra la rutina. Revisa la URL (404)"
        case 429: "Demasiados envíos seguidos (429)"
        default: "El bot respondió con un error (\(c))"
        }
    }
}

enum Transcriber {
    enum Failure: LocalizedError {
        case permission, unavailable, timeout
        var errorDescription: String? {
            switch self {
            case .permission: "Falta el permiso de reconocimiento de voz"
            case .unavailable: "El dictado en español no está disponible sin internet en este iPhone"
            case .timeout: "La transcripción ha tardado demasiado"
            }
        }
    }

    /// Solo en el dispositivo: el audio no sale del iPhone.
    @MainActor static func text(of url: URL, limit: TimeInterval) async throws -> String {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw Failure.permission }
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: "es-ES")), r.supportsOnDeviceRecognition else { throw Failure.unavailable }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        return try await withCheckedThrowingContinuation { c in
            var done = false
            let task = r.recognitionTask(with: request) { result, error in
                _ = r  // mantiene vivo el reconocedor hasta acabar
                guard !done else { return }
                if let error { done = true; c.resume(throwing: error) }
                else if let result, result.isFinal { done = true; c.resume(returning: result.bestTranscription.formattedString) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + limit) {
                guard !done else { return }
                done = true; task.cancel(); c.resume(throwing: Failure.timeout)
            }
        }
    }
}

enum Keychain {
    private static func query(_ key: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "anillo", kSecAttrAccount: key]
    }
    static func get(_ key: String) -> String? {
        var q = query(key), out: CFTypeRef?
        q[kSecReturnData] = true
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ key: String, _ value: String) {
        SecItemDelete(query(key) as CFDictionary)
        guard !value.isEmpty else { return }
        var q = query(key)
        q[kSecValueData] = Data(value.utf8)
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}
