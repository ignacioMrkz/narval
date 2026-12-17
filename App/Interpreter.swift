import AVFoundation
import RingCore
import SwiftUI
import Translation
import UserNotifications

/// Modo chino: lo que se habla al anillo se traduce y se dice en voz alta. No se guarda nada ni se envia a nadie.
@MainActor
final class Interpreter: ObservableObject {
    static let shared = Interpreter()
    struct Turn: Identifiable { var id = UUID(); let original: String, translated: String, tongue: Interpret.Tongue, pinyin: String; var draft = false }

    @Published private(set) var turns: [Turn] = []
    @Published private(set) var translating = false
    @Published private(set) var ready: Bool?
    @Published private(set) var problem: String?
    /// Se apaga solo: si se quedara encendido, las ideas del dia siguiente no se guardarian.
    @Published private(set) var until: Date? { didSet { UserDefaults.standard.set(until, forKey: "interpreterUntil") } }
    /// Se recuerda para que, si iOS cierra la app, una reunion anterior que siga en el anillo no se tome por conversacion.
    private var since: Date {
        get { UserDefaults.standard.object(forKey: "interpreterSince") as? Date ?? Date() }
        set { UserDefaults.standard.set(newValue, forKey: "interpreterSince") }
    }
    /// El idioma en que has hablado tu la ultima vez: a ese se traduce lo que diga la otra persona.
    private var mine = Interpret.Tongue.es
    private var scratch: Outbox?
    /// Micro del iPhone: con 4 toques y la pantalla abierta, traduce mientras se habla.
    @Published private(set) var listening = false
    @Published private(set) var speaking = false
    private var toSay: [(text: String, tongue: Interpret.Tongue)] = []
    var stopRing: () -> Void = {}
    private var ear: Ear?, finals: [[Float]] = [], draft: [Float]?, pumping = false
    /// Grabaciones del anillo que el iPhone ya ha traducido al momento, y cuando se apago: ninguna es una nota.
    private var covered: [Date] {
        get { UserDefaults.standard.object(forKey: "interpreterCovered") as? [Date] ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(10)), forKey: "interpreterCovered") }
    }
    private var ended: Date {
        get { UserDefaults.standard.object(forKey: "interpreterEnded") as? Date ?? .distantPast }
        set { UserDefaults.standard.set(newValue, forKey: "interpreterEnded") }
    }
    private var timer: Task<Void, Never>?
    private static let idle: TimeInterval = 10 * 60

    static var supported: Bool { if #available(iOS 26, *) { true } else { false } }
    var active: Bool { until.map { $0 > Date() } ?? false }

    private init() {
        // iOS puede cerrar la app a mitad de una conversacion.
        if let u = UserDefaults.standard.object(forKey: "interpreterUntil") as? Date, u > Date() { until = u; arm() }
    }

    func start() { turns = []; problem = nil; since = Date(); touch(); RingLog.add("interprete: encendido"); Task { await check() } }
    func stop() {
        if until != nil { ended = Date() }
        if listening { stopRing() }
        closeMic()
        finals = []; draft = nil; toSay = []
        until = nil; timer?.cancel(); turns = []; problem = nil; Voice.shared.stop(); RingLog.add("interprete: apagado")
    }
    private func touch() { until = Date().addingTimeInterval(Self.idle); arm() }
    private func arm() {
        timer?.cancel()
        timer = Task { [weak self] in
            guard let u = self?.until else { return }
            try? await Task.sleep(for: .seconds(max(0, u.timeIntervalSinceNow)))
            if !Task.isCancelled, self?.active == false { self?.stop() }
        }
    }

    /// Las grabaciones de antes de encenderlo, y las reuniones, siguen siendo notas.
    /// Las empezadas aqui no se guardan, aunque terminen de bajar del anillo despues de apagarlo.
    func wants(_ rec: Recording) -> Bool {
        if isCovered(rec) { return true }
        return rec.startedAt > since.addingTimeInterval(-1) && (active || rec.startedAt < ended) && rec.duration <= 10 * 60
    }
    private func isCovered(_ rec: Recording) -> Bool { covered.contains { abs($0.timeIntervalSince(rec.startedAt)) < 10 } }
    /// Que no se apague a mitad de una grabacion larga de 4 toques.
    func keepAlive() { if active { until = Date().addingTimeInterval(Self.idle + 5 * 60); arm() } }

    // MARK: Descargas

    /// Lo que falta por descargar para traducir, o nil si esta todo.
    func missingPair() async -> (from: Locale.Language, to: Locale.Language)? {
        for (a, b) in [(Interpret.Tongue.es, Interpret.Tongue.zh), (.en, .zh), (.zh, .es), (.zh, .en)] {
            let from = Locale.Language(identifier: a.translation), to = Locale.Language(identifier: b.translation)
            if await LanguageAvailability().status(from: from, to: to) != .installed { return (from, to) }
        }
        return nil
    }
    @discardableResult func check() async -> Bool {
        guard #available(iOS 26, *) else { return false }
        let speech = (try? await Interpret.prepareSpeech(download: false)) ?? false
        let missing = await missingPair()
        ready = speech && missing == nil
        return ready!
    }
    func downloadSpeech() async {
        guard #available(iOS 26, *) else { return }
        problem = nil
        do { if try await !Interpret.prepareSpeech(download: true) { problem = String(localized: "This iPhone cannot transcribe Chinese.") } }
        catch { problem = error.localizedDescription; RingLog.add("interprete: descarga fallida: \(error)") }
    }

    // MARK: Conversacion

    func handle(_ rec: Recording) async {
        guard #available(iOS 26, *) else { return }
        guard active, !isCovered(rec) else { RingLog.add("interprete: grabacion de \(rec.duration) s ya traducida o descartada"); return }
        let bg = UIApplication.shared.beginBackgroundTask()
        defer { UIApplication.shared.endBackgroundTask(bg) }
        touch(); translating = true; problem = nil
        defer { translating = false }
        let began = Date()
        let late = began.timeIntervalSince(rec.startedAt) > rec.duration + 60
        do {
            // El mismo almacen que las notas, pero en una carpeta temporal y borrandolo al momento.
            if scratch == nil { scratch = try Outbox(directory: FileManager.default.temporaryDirectory.appending(path: "interprete")) }
            guard let box = scratch else { return }
            let n = try await box.add(rec)
            let all = await Interpret.hear(box.audioURL(n.id))
            try? await box.remove(n.id)
            if all.contains(where: { $0.tongue != .zh && Recall.interpreter(in: $0.text) == false }) {
                stop(); _ = await Voice.shared.say(String(localized: "Chinese mode off.")); return
            }
            guard active else { return }
            guard let heard = Interpret.pick(all) else {
                RingLog.add("interprete: no se entiende (\(all.map { "\($0.tongue.rawValue) \(Int($0.confidence * 100))" }.joined(separator: ", ")))")
                fail(String(localized: "I didn't catch that. Try again.")); return
            }
            if heard.tongue != .zh { mine = heard.tongue }
            let target = heard.tongue == .zh ? mine : .zh
            let text = try await Self.translate(heard.text, from: heard.tongue, to: target)
            guard active else { return }
            turns.append(Turn(original: heard.text, translated: text, tongue: target, pinyin: Pinyin.of(target == .zh ? text : heard.text)))
            let spoken = late ? false : await Voice.shared.say(text, language: target.speech)
            RingLog.add("interprete: \(heard.tongue.rawValue) a \(target.rawValue) en \(String(format: "%.1f", Date().timeIntervalSince(began))) s, voz \(spoken ? "si" : "no"), app \(UIApplication.shared.applicationState == .active ? "abierta" : "en segundo plano")")
            if !spoken, !late { notify(text) }
        } catch {
            RingLog.add("interprete: fallo: \(error)")
            await check()
            fail(ready == false ? String(localized: "Open Narval to download Chinese.") : String(localized: "Could not translate that. Try again."))
        }
    }

    func `repeat`(_ t: Turn) {
        Voice.shared.stop()
        ear?.mute(true)
        Task { if await !Voice.shared.say(t.translated, language: t.tongue.speech) { ear?.mute(!listening) } }
    }

    // MARK: 4 toques: micro del iPhone

    /// iOS solo deja abrir el micro con la app en pantalla. Por eso se abre al entrar en el modo y se deja sin escuchar:
    /// asi los 4 toques funcionan tambien con el iPhone bloqueado.
    func openMic() async {
        guard active, ear == nil, UIApplication.shared.applicationState == .active, await check(), await Ear.permission(), active, ear == nil else { return }
        let e = Ear()
        do {
            e.mute(true)
            try e.start { [weak self] event in Task { @MainActor in self?.heard(event) } }
            ear = e
            Voice.shared.sharing = true
            Voice.shared.onFinish = { [weak self] in
                Task {
                    try? await Task.sleep(for: .milliseconds(250))  // el eco
                    if let self, !Voice.shared.speaking { self.ear?.mute(!self.listening) }
                }
            }
            RingLog.add("interprete: micro preparado")
        } catch { e.stop(); RingLog.add("interprete: sin micro: \(error)") }
    }

    func closeMic() {
        guard let e = ear else { return }
        e.stop(); ear = nil; listening = false
        Voice.shared.sharing = false; Voice.shared.onFinish = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        RingLog.add("interprete: micro cerrado")
    }

    /// `start`: cuando ha empezado a grabar el anillo con 4 toques; nil al parar.
    func fourTaps(_ start: Date?) async {
        guard let start else {
            if listening { listening = false; ear?.mute(true); RingLog.add("interprete: deja de escuchar") }
            return
        }
        guard active, !listening else { return }
        await openMic()
        // Sin micro, se traduce la grabacion del anillo al parar.
        guard let ear else { RingLog.add("interprete: 4 toques sin micro preparado"); return }
        listening = true; problem = nil
        ear.mute(false)
        covered.append(start)
        RingLog.add("interprete: escuchando, app \(UIApplication.shared.applicationState == .active ? "abierta" : "en segundo plano")")
    }

    private func heard(_ e: Phrases.Event) {
        guard active else { return }
        switch e { case .draft(let s): if UIApplication.shared.applicationState == .active { draft = s }; case .phrase(let s): finals.append(s); draft = nil }
        guard !pumping else { return }
        pumping = true
        Task {
            while true {
                if !finals.isEmpty { await phrase(finals.removeFirst(), draft: false) }
                else if let d = draft { draft = nil; await phrase(d, draft: true) }
                else { break }
            }
            pumping = false
        }
    }

    /// Lee las frases en voz alta en cuanto hay una pausa. Mientras suena no se escucha, o se traduciria a si mismo.
    private func speak() {
        guard !speaking else { return }
        speaking = true
        Task {
            while let first = toSay.first, active {
                if ear?.talking == true || Voice.shared.speaking { try? await Task.sleep(for: .milliseconds(100)); continue }
                // Lo acumulado mientras seguias hablando va de una vez.
                let run = toSay.prefix { $0.tongue == first.tongue }
                toSay.removeFirst(run.count)
                ear?.mute(true)
                if await !Voice.shared.say(run.map(\.text).joined(separator: " "), language: first.tongue.speech) { ear?.mute(!listening) }
                while Voice.shared.speaking { try? await Task.sleep(for: .milliseconds(100)) }
            }
            speaking = false
        }
    }

    /// El borrador se va reescribiendo en el mismo sitio hasta que la frase acaba.
    private func phrase(_ samples: [Float], draft isDraft: Bool) async {
        guard #available(iOS 26, *), let url = try? Ear.write(samples) else { return }
        keepAlive()
        let began = Date()
        let all = await Interpret.hear(url)
        try? FileManager.default.removeItem(at: url)
        guard active else { return }
        if !isDraft, all.contains(where: { $0.tongue != .zh && Recall.interpreter(in: $0.text) == false }) { stop(); return }
        let open = turns.last?.draft == true ? turns.last : nil
        guard let h = Interpret.pick(all) else { if !isDraft, open != nil { turns.removeLast() }; return }
        if h.tongue != .zh, !isDraft { mine = h.tongue }
        let target = h.tongue == .zh ? mine : .zh
        do {
            let text = try await Self.translate(h.text, from: h.tongue, to: target)
            guard active else { return }
            var t = Turn(original: h.text, translated: text, tongue: target, pinyin: Pinyin.of(target == .zh ? text : h.text), draft: isDraft)
            if let open { t.id = open.id; turns[turns.count - 1] = t } else { turns.append(t) }
            if !isDraft { RingLog.add("interprete: al momento, \(h.tongue.rawValue) a \(target.rawValue), \(String(format: "%.1f", Double(samples.count) / Double(Phrases.rate))) s de voz en \(String(format: "%.1f", Date().timeIntervalSince(began))) s") }
            if !isDraft { toSay.append((text, target)); speak() }
        } catch {
            RingLog.add("interprete: fallo al momento: \(error)")
            if !isDraft { if open != nil { turns.removeLast() }; problem = String(localized: "Could not translate that. Try again.") }
        }
    }

    private func fail(_ text: String) {
        problem = text
        Task { if await !Voice.shared.say(text) { notify(text) } }
    }

    private func notify(_ text: String) {
        guard UIApplication.shared.applicationState != .active else { return }
        let c = UNMutableNotificationContent()
        c.title = String(localized: "Chinese mode"); c.body = text; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "interprete", content: c, trigger: nil))
    }

    @available(iOS 26, *)
    private nonisolated static func translate(_ text: String, from: Interpret.Tongue, to: Interpret.Tongue) async throws -> String {
        let s = TranslationSession(installedSource: .init(identifier: from.translation), target: .init(identifier: to.translation))
        return try await s.translate(text).targetText
    }
}

struct InterpreterView: View {
    @EnvironmentObject private var ring: RingClient
    @ObservedObject private var it = Interpreter.shared
    @State private var pair: TranslationSession.Configuration?
    @State private var downloading = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            Group {
                switch it.ready {
                case nil: ProgressView()
                case false?: download
                case true?: conversation
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Chinese mode").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("End") { it.stop() }.bold() } }
        }
        .task { await it.check(); await it.openMic() }
        .onChange(of: it.ready) { Task { await it.openMic() } }
        .onChange(of: phase) { _, p in if p == .active { Task { await it.openMic() } } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { n in
            if n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue { Task { @MainActor in it.closeMic() } }
        }
        .translationTask(pair) { session in
            do { try await session.prepareTranslation(); await next() }
            catch { RingLog.add("interprete: idioma sin descargar: \(error)"); await MainActor.run { downloading = false }; await it.check() }
        }
    }

    private var download: some View {
        ContentUnavailableView {
            Label("Download Chinese", systemImage: "arrow.down.circle")
        } description: {
            Text(it.problem ?? String(localized: "Only once, over Wi-Fi. After that it works without internet."))
        } actions: {
            if downloading { ProgressView() }
            else { Button("Download") { downloading = true; Task { await it.downloadSpeech(); await next() } }.buttonStyle(.borderedProminent) }
        }
    }

    /// iOS pide permiso para cada idioma que falte, uno detras de otro.
    private func next() async {
        guard it.problem == nil, let p = await it.missingPair() else { downloading = false; await it.check(); return }
        let c = TranslationSession.Configuration(source: p.from, target: p.to)
        if c == pair { downloading = false; await it.check() } else { pair = c }  // no repetir el mismo sin fin
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 34) {
                        ForEach(it.turns) { t in
                            let last = t.id == it.turns.last?.id
                            Button { it.repeat(t) } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(t.original).font(.subheadline).foregroundStyle(.secondary)
                                    Text(t.pinyin).font(.subheadline).foregroundStyle(last ? Color.accentColor : .secondary)
                                    Text(t.translated).font(.system(size: last ? 40 : 22, weight: .semibold)).foregroundStyle(last ? .primary : .secondary)
                                }
                                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                            }
                            .buttonStyle(.plain).accessibilityHint("Plays it again").id(t.id)
                        }
                    }
                    .padding(24)
                }
                .onChange(of: it.turns.last?.translated) { withAnimation { proxy.scrollTo(it.turns.last?.id, anchor: .bottom) } }
            }
            .overlay {
                if it.turns.isEmpty {
                    ContentUnavailableView("Hold the ring and speak", systemImage: "character.bubble",
                                           description: Text("In Spanish or English, and it says it in Chinese.\n\nWhen they answer, hold it close to them.\n\nOr tap 4 times and talk hands-free: your iPhone listens and translates as you go, even locked.\n\nNothing is saved."))
                        .allowsHitTesting(false)
                }
            }
            Text(status).font(.headline).foregroundStyle(ring.recordingSince == nil ? Color.secondary : Color.red).padding().frame(maxWidth: .infinity).background(.bar)
        }
    }

    private var status: String {
        if it.speaking { return String(localized: "Speaking…") }
        if it.listening { return String(localized: "Your iPhone is listening…") }
        if ring.recordingSince != nil { return String(localized: "Listening…") }
        if it.translating { return String(localized: "Translating…") }
        return it.problem ?? (it.turns.isEmpty ? String(localized: "Ready") : String(localized: "Tap a phrase to hear it again"))
    }
}
