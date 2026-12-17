import AVFoundation
import BackgroundTasks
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
    let health = HealthStore(url: .applicationSupportDirectory.appending(path: Demo.on ? "demo.json" : "salud.json"),
                             profile: Profile(height: AppModel.info("HeightCM") ?? 170, weight: AppModel.info("WeightKG") ?? 70))
    /// Valores de partida que cada uno puede poner en .env.local; se cambian en Ajustes.
    private static func info(_ k: String) -> Int? { (Bundle.main.object(forInfoDictionaryKey: k) as? String).flatMap(Int.init) }
    private var described = Set<UUID>()
    @Published var error: String?
    let ring = RingClient(clearsRing: true, demo: Demo.on)
    let outbox: Outbox
    let island = SealIsland()
    private var bag = Set<AnyCancellable>()
    private let network = NWPathMonitor()
    private var working = false, workAgain = false
    private var retryTask: Task<Void, Never>?
    @Published private(set) var sending = Set<UUID>()
    var failed: [Note] { let a = active; return notes.filter { $0.hasFailed(a) } }

    init() {
        let dir = URL.applicationSupportDirectory.appending(path: Demo.on ? "DemoNotas" : "Notes")
        outbox = try! Outbox(directory: dir)  // sin disco no hay app posible
        ring.health = health
        ring.onRecording = { [weak self] rec in await self?.store(rec) ?? false }
        network.pathUpdateHandler = { [weak self] path in
            if path.status == .satisfied { Task { @MainActor in await self?.process() } }
        }
        network.start(queue: .main)
        ring.$holdToTalk.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.island.gestureChanged() }.store(in: &bag)
        ring.$recordingSince.combineLatest(ring.$download, ring.$liveHold)
            .map { since, download, live in SealAttributes.ContentState(recordingSince: since, syncing: download != nil, live: since != nil && live) }
            .removeDuplicates()
            .sink { [weak self] in self?.island.show($0) }
            .store(in: &bag)
        ring.$recordingSince.combineLatest(ring.$liveHold).map { since, live in live ? nil : since }.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main).sink { since in Task { await Interpreter.shared.fourTaps(since) } }.store(in: &bag)
        // En modo chino, cada segundo: de eso depende que el micro se abra pronto.
        Task { [weak self] in
            var n = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1)); n += 1
                guard let self else { return }
                if Interpreter.shared.active || n % 3 == 0 && UIApplication.shared.applicationState == .active { self.ring.askIfRecording() }
            }
        }
        Interpreter.shared.stopRing = { [weak self] in self?.ring.stopRecording() }
        // Al volver a hablar, se calla.
        ring.$recordingSince.removeDuplicates().sink { if $0 != nil { Voice.shared.stop(); Interpreter.shared.keepAlive() } }.store(in: &bag)
        ring.$recordingSince.removeDuplicates().sink { [weak self] in LongRecordingAlert.update(since: $0, live: self?.ring.liveHold == true) }.store(in: &bag)
        Task {
            #if DEBUG
            if Demo.on { await Demo.fill(self) }
            #endif
            await reload()
            await erase(trash.filter { $0.deletedAt! < Date().addingTimeInterval(-30 * 86400) }.map(\.id))
        }
    }

    /// Bots encendidos y conectados, con la fecha desde la que reciben notas.
    var active: [Destination: Date] {
        var out: [Destination: Date] = [:]
        for d in Destination.allCases where d.isOn && d.webhook != nil { out[d] = d.since }
        return out
    }

    func askPermissions() async {
        if Demo.on { return }
        _ = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        Task { await RecallIndex.shared.prepare(download: true) }
        await process()
    }

    private func store(_ rec: Recording) async -> Bool {
        if Interpreter.shared.wants(rec) { Task { await Interpreter.shared.handle(rec) }; return true }
        do { _ = try await outbox.add(rec); island.noteSaved() } catch { self.error = String(localized: "Could not save: \(error.localizedDescription)"); return false }
        await reload()
        Task { await process() }
        return true
    }

    func reload() async {
        let all = await outbox.all()
        notes = all.filter { $0.deletedAt == nil }
        trash = all.filter { $0.deletedAt != nil }.sorted { $0.deletedAt! > $1.deletedAt! }
    }

    func bin(_ ids: [UUID]) async { ids.forEach(SendFailure.clear); await each(ids) { $0.deletedAt = Date() } }
    func restore(_ ids: [UUID]) async { await each(ids) { $0.deletedAt = nil }; await process() }
    func erase(_ ids: [UUID]) async {
        for id in ids { do { try await outbox.remove(id) } catch { self.error = error.localizedDescription } }
        if !ids.isEmpty { await reload() }
    }

    private func each(_ ids: [UUID], _ edit: @Sendable (inout Note) -> Void) async {
        for id in ids { do { try await outbox.change(id, edit) } catch { self.error = error.localizedDescription } }
        await reload()
    }

    func correct(_ note: Note, _ text: String, resendTo: [Destination]) async {
        described.remove(note.id)
        await each([note.id]) { $0.correct(text, resendTo: resendTo) }
        await process()
    }

    func retry(_ note: Note) async {
        var n = note
        if n.text?.isEmpty != false { n.text = nil; n.status = .needsText } else { n.status = .needsSend }
        n.attempts = 0; n.lastError = nil
        await save(n)
        await process()
    }

    func send(_ note: Note, to d: Destination) async {
        await each([note.id]) { $0.requested = ($0.requested ?? []).filter { $0 != d } + [d] }
        await resend([note.id])
    }

    /// Nota larga aprobada: va a los bots encendidos, aunque aun se este transcribiendo.
    func sendLong(_ note: Note) async {
        let bots = Array(active.keys)
        await each([note.id]) { $0.requested = bots }
        await resend([note.id])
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
            for n in await outbox.all().sorted(by: { $0.duration < $1.duration }) where n.deletedAt == nil && (n.status == .needsText || n.isQuestion == true && n.answer == nil || !n.pending(active).isEmpty && n.isDue()) { await advance(n) }
            for n in await outbox.all() where n.titleVersion != Describer.version && n.isQuestion != true && n.deletedAt == nil && n.text?.isEmpty == false && described.insert(n.id).inserted {
                guard let d = await Describer.describe(n.text ?? "") else { continue }
                await each([n.id]) { $0.title = d.title; $0.summary = d.summary; $0.titleVersion = Describer.version }
            }
        } while workAgain
        scheduleRetry()
    }

    /// Despierta para la nota que antes toque. Con la app dormida, iOS decide el momento exacto.
    private func scheduleRetry() {
        retryTask?.cancel(); retryTask = nil
        guard let next = failed.compactMap(\.nextTry).min() else { BGTaskScheduler.shared.cancelAllTaskRequests(); return }
        let wait = max(1, next.timeIntervalSinceNow)
        // El primero cabe en el rato que iOS deja a la app en segundo plano.
        var bg = UIBackgroundTaskIdentifier.invalid
        let end: @MainActor @Sendable () -> Void = { if bg != .invalid { UIApplication.shared.endBackgroundTask(bg); bg = .invalid } }
        if wait <= 16 { bg = UIApplication.shared.beginBackgroundTask(expirationHandler: end) }
        else {
            let r = BGAppRefreshTaskRequest(identifier: SendFailure.taskID)
            r.earliestBeginDate = next
            do { try BGTaskScheduler.shared.submit(r) } catch { RingLog.add("reintento en segundo plano: \(error.localizedDescription)") }
        }
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled, let self {
                self.retryTask = nil  // process() programa el siguiente; que no se cancele a si mismo
                await self.process()
            }
            end()
        }
    }

    /// A mano: se envia ya, y si vuelve a fallar empieza otra vez el calendario.
    func resend(_ ids: [UUID]) async {
        sending.formUnion(ids)
        await each(ids) { $0.failures = nil; $0.nextTry = nil }
        await process()
        sending.subtract(ids)
    }
    func retryFailed() async { await resend(failed.map(\.id)) }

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
            if n.duration <= 60, let on = n.text.flatMap(Recall.interpreter), Interpreter.supported, Date().timeIntervalSince(n.recordedAt) < n.duration + 90 {
                await erase([n.id])
                await interpret(on)
                return
            }
            if n.duration <= 60, let q = n.text.flatMap(Recall.question) {
                await save(n, question: q)
                await answer(n.id, q)
                return
            }
            await save(n)
        }
        if n.isQuestion == true { if n.answer == nil { await answer(n.id, n.title ?? n.text ?? "") }; return }
        var sent: [String] = [], failed: [String] = []
        for d in n.pending(active) {
            guard let webhook = d.webhook else { continue }
            do {
                _ = try await Self.post(n, to: webhook)
                // Se apunta tras cada envio: si el otro bot falla, este no la recibe dos veces.
                await each([n.id]) { $0.markDelivered(d) }
                sent.append(d.name)
            } catch {
                RingLog.add("envio a \(d.name) fallido: \((error as NSError).domain) \((error as NSError).code)")
                failed.append("\(d.name): \(error.localizedDescription)")
            }
        }
        guard !sent.isEmpty || !failed.isEmpty else { return }
        let problem = failed.isEmpty ? nil : failed.joined(separator: "\n")
        await each([n.id]) { if let problem { $0.markFailed(problem); $0.warned = true } else { $0.clearFailure() } }
        if problem == nil { SendFailure.clear(n.id) }
        else if n.warned != true { SendFailure.warn(n, bots: n.pending(active).filter { !sent.contains($0.name) }.map(\.name)) }
        if !sent.isEmpty { notify(n.text ?? "", to: sent.formatted(.list(type: .and))) }
    }

    /// Devuelve la respuesta del bot, si la da en el momento (solo MausBot).
    static func post(_ n: Note, to webhook: Webhook, wait: Int = 2) async throws -> String? {
        let (data, response) = try await URLSession.shared.data(for: webhook.request(for: n, wait: wait))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        RingLog.add("envio a \(webhook.kind.name): \(code)")
        guard (200..<300).contains(code) else { throw SendError.http(code, webhook.kind) }
        guard webhook.kind == .mausbot else { return nil }
        // Una web cualquiera tambien responde 200: MausBot siempre devuelve el hilo.
        struct Answer: Decodable { let reply: String?; let thread: String }
        guard let a = try? JSONDecoder().decode(Answer.self, from: data) else { throw SendError.notMausBot }
        return a.reply
    }

    private func interpret(_ on: Bool) async {
        guard on else { Interpreter.shared.stop(); return }
        Interpreter.shared.start()
        let ready = await Interpreter.shared.check()
        // Opcional, en .env.local: OWNER_NAME
        let name = (Bundle.main.object(forInfoDictionaryKey: "OwnerName") as? String).flatMap { $0.isEmpty || $0.contains("$") ? nil : $0 }
        let on = name.map { String(localized: "Hey \($0), Chinese mode on.") } ?? String(localized: "Chinese mode on.")
        _ = await Voice.shared.say(ready ? on : String(localized: "Open Narval to download Chinese."))
    }

    private func answer(_ id: UUID, _ question: String) async {
        let a = await Answerer.answer(question, notes: notes)
        await each([id]) { $0.answer = a.text; $0.sources = a.sources }
        guard let n = notes.first(where: { $0.id == id }) else { return }
        // Si llega tarde (iOS durmio la app), no se pone a hablar de repente.
        let late = Date().timeIntervalSince(n.recordedAt) > n.duration + 90
        let aloud = UserDefaults.standard.object(forKey: "answerAloud") as? Bool ?? true
        let where_ = UIApplication.shared.applicationState == .active ? "abierta" : UIApplication.shared.isProtectedDataAvailable ? "en segundo plano" : "iPhone bloqueado"
        let spoken = aloud && !late ? await Voice.shared.say(a.text) : false
        RingLog.add("pregunta: app \(where_), voz \(spoken ? "si" : "no")")
        if UIApplication.shared.applicationState != .active { Answerer.notify(n, silent: spoken) }
        UserDefaults.standard.set(true, forKey: "askTipDone")
    }

    /// `question`: la nota es una pregunta. Se marca a la vez que el texto, para que no salga nunca hacia un bot.
    private func save(_ n: Note, question: String? = nil) async {
        await each([n.id]) { if let question { $0.isQuestion = true; $0.title = question; $0.titleVersion = Describer.version }; $0.text = n.text; $0.status = n.status; $0.attempts = n.attempts; $0.lastError = n.lastError }
    }

    private func notify(_ text: String, to bots: String) {
        let c = UNMutableNotificationContent()
        c.title = String(localized: "Idea sent to \(bots)"); c.body = text
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

/// El aviso sale un minuto despues del primer fallo, aunque iOS haya dormido la app, y se anula si la nota sale antes.
enum SendFailure {
    static let category = "envio-fallido", retry = "reintentar", taskID = "app.anillo.reintento"
    private static func key(_ id: UUID) -> String { "fallo-\(id)" }

    static func register() {
        let action = UNNotificationAction(identifier: retry, title: String(localized: "Try again"), options: [])
        UNUserNotificationCenter.current().setNotificationCategories([.init(identifier: category, actions: [action], intentIdentifiers: [])])
    }
    static func warn(_ n: Note, bots: [String]) {
        let c = UNMutableNotificationContent()
        c.title = String(localized: "Note not sent to \(bots.formatted(.list(type: .and)))")
        let text = n.text ?? ""
        c.body = String(localized: "It is saved in Narval. \(text)")
        c.sound = .default; c.categoryIdentifier = category
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key(n.id), content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)))
    }
    static func clear(_ id: UUID) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [key(id)])
        center.removeDeliveredNotifications(withIdentifiers: [key(id)])
    }
}

/// Se programa al empezar a grabar, asi que salta aunque iOS haya dormido la app.
enum LongRecordingAlert {
    static let id = "grabacion-larga"
    static func update(since: Date?, live: Bool) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
        guard let since else { return }
        let c = UNMutableNotificationContent()
        c.title = String(localized: "🦭 Still recording")
        c.body = live ? String(localized: "It's been 2 minutes. Release the ring to finish.") : String(localized: "It's been 2 minutes. Press and hold the ring to stop.")
        c.sound = .default  // el sonido es lo que hace vibrar el iPhone
        let wait = max(1, since.addingTimeInterval(120).timeIntervalSinceNow)
        center.add(UNNotificationRequest(identifier: id, content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)))
    }
}

enum SendError: LocalizedError {
    case http(Int, Destination), notMausBot
    var errorDescription: String? {
        switch self {
        case .notMausBot: String(localized: "That address is not the MausBot Bot API")
        case .http(401, _): String(localized: "The bot rejected the key (401)")
        case .http(403, .mausbot): String(localized: "The Bot API is turned off for that bot (403)")
        case .http(403, _): String(localized: "The bot rejected the key (403)")
        case .http(404, .mausbot): String(localized: "Bot not found. Check the address (404)")
        case .http(404, _): String(localized: "Routine not found. Check the URL (404)")
        case .http(409, .mausbot): String(localized: "The bot is busy (409)")
        case .http(429, _): String(localized: "Too many messages in a row (429)")
        case .http(let c, _): String(localized: "The bot returned an error (\(c))")
        }
    }
}

extension Destination {
    // Grok Bot conserva las claves de antes, para no perder la conexion ya hecha.
    var urlKey: String { self == .grok ? "webhookURL" : "mausbotURL" }
    var secretKey: String { self == .grok ? "webhookSecret" : "mausbotSecret" }
    private var sinceKey: String { self == .grok ? "webhookSince" : "mausbotSince" }
    private var onKey: String { "send.\(rawValue)" }

    var webhook: Webhook? { Webhook(url: Keychain.get(urlKey) ?? "", secret: Keychain.get(secretKey), kind: self) }
    var isOn: Bool { UserDefaults.standard.object(forKey: onKey) as? Bool ?? (self == .grok) }
    var since: Date { UserDefaults.standard.object(forKey: sinceKey) as? Date ?? .distantPast }

    /// Al conectar o encender un bot empieza a recibir desde ese momento, no todo lo anterior.
    func save(on: Bool, url: String, secret: String) {
        if on, !isOn || url != Keychain.get(urlKey) { UserDefaults.standard.set(Date(), forKey: sinceKey) }
        UserDefaults.standard.set(on, forKey: onKey)
        Keychain.set(urlKey, url); Keychain.set(secretKey, secret)
    }
}

enum Transcriber {
    enum Failure: LocalizedError {
        case permission, unavailable, timeout
        var errorDescription: String? {
            switch self {
            case .permission: String(localized: "Speech recognition permission is missing")
            case .unavailable: String(localized: "Offline Spanish dictation is not available on this iPhone")
            case .timeout: String(localized: "Transcription took too long")
            }
        }
    }

    /// Solo en el dispositivo: el audio no sale del iPhone.
    @MainActor static func text(of url: URL, limit: TimeInterval) async throws -> String {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw Failure.permission }
        if #available(iOS 26, *) {
            do { if let text = try await modern(url, limit: limit) { RingLog.add("motor de voz: nuevo"); return text } }
            catch { RingLog.add("motor de voz nuevo fallido: \(error.localizedDescription)") }
        }
        RingLog.add("motor de voz: clasico")
        return try await classic(url, limit: limit)
    }

    /// Da el texto por tramos, asi que las pausas no borran lo anterior. nil si el modelo aun no esta en el iPhone.
    @available(iOS 26, *)
    private static func modern(_ url: URL, limit: TimeInterval) async throws -> String? {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "es-ES")) else { return nil }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
            // Se descarga aparte para no retrasar esta nota; la siguiente ya lo usa.
            Task { @MainActor in
                do {
                    try await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall()
                    RingLog.add("modelo de voz descargado")
                } catch { RingLog.add("modelo de voz sin descargar: \(error.localizedDescription)") }
            }
            return nil
        }
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                let analyzer = SpeechAnalyzer(modules: [transcriber])
                async let parts: [String] = {
                    var out: [String] = []
                    for try await r in transcriber.results where r.isFinal { out.append(String(r.text.characters)) }
                    return out
                }()
                if let end = try await analyzer.analyzeSequence(from: AVAudioFile(forReading: url)) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else { await analyzer.cancelAndFinishNow() }
                return join(try await parts)
            }
            group.addTask { try await Task.sleep(for: .seconds(limit)); throw Failure.timeout }
            defer { group.cancelAll() }
            return try await group.next() ?? ""
        }
    }

    private static func join(_ parts: [String]) -> String {
        parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Tras una pausa este motor empieza de cero y su resultado final solo trae el ultimo tramo: hay que ir juntandolos.
    @MainActor private static func classic(_ url: URL, limit: TimeInterval) async throws -> String {
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: "es-ES")), r.supportsOnDeviceRecognition else { throw Failure.unavailable }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        return try await withCheckedThrowingContinuation { c in
            var done = false
            var parts: [String] = []
            let task = r.recognitionTask(with: request) { result, error in
                _ = r  // mantiene vivo el reconocedor hasta acabar
                guard !done else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    // Los metadatos solo llegan al cerrar un tramo.
                    if result.speechRecognitionMetadata != nil || result.isFinal, parts.last != text { parts.append(text) }
                    if result.isFinal { done = true; c.resume(returning: join(parts)); return }
                }
                if let error {
                    done = true
                    if parts.isEmpty { c.resume(throwing: error) } else { c.resume(returning: join(parts)) }
                }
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
