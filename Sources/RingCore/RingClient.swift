import CoreBluetooth
import Foundation

/// Conexion con el anillo. iOS puede despertar la app por Bluetooth aunque este bloqueado o cerrada por el sistema.
@MainActor
public final class RingClient: NSObject, ObservableObject {
    public enum Status: Equatable { case bluetoothOff, unauthorized, paused, searching, connecting, ready, recording, syncing }
    @Published public private(set) var status = Status.searching { didSet { if status != oldValue { RingLog.add("estado \(status)") } } }
    @Published public private(set) var battery: Int?
    @Published public private(set) var charging = false {
        didSet { if charging != oldValue { chargingSince = charging ? Date() : nil } }
    }
    @Published public private(set) var chargingSince: Date?
    private var batteryTimer: Timer?
    @Published public private(set) var holding = false
    @Published public private(set) var firmware: Int?
    /// El ultimo anillo visto permite mantener pulsado para hablar. Se recuerda para explicar el gesto correcto sin conexion.
    public static let holdKey = "ringHoldToTalk"
    @Published public private(set) var holdToTalk = UserDefaults.standard.bool(forKey: holdKey)
    /// Grabando en directo mientras se mantiene pulsado: termina al soltar.
    @Published public private(set) var liveHold = false
    private var live: LiveNote?
    private var liveProgress = Date()
    @Published public private(set) var lastError: String?
    @Published public private(set) var recordingSince: Date?
    @Published public private(set) var download: Download?
    /// Duracion en segundos de una nota larga que espera tu decision, o nil.
    @Published public private(set) var waitingLongNote: Double?

    public struct Download: Equatable {
        public let received, total: Int
        public let startedAt: Date
        public let discarding: Bool
        public var fraction: Double { Double(received) / Double(total) }
        /// 12 tramas de 20 ms por paquete.
        public var audioSeconds: Double { Double(total) * 0.24 }
        public var secondsLeft: Double? {
            let t = Date().timeIntervalSince(startedAt)
            return t > 3 && received > 0 ? t / Double(received) * Double(total - received) : nil
        }
    }

    public func toggleDiscard() {
        sync.toggleDiscard()
        RingLog.add("descartar la nota en curso: \(sync.discarding)")
        run([])
    }

    /// Decidir que hacer con una nota larga parada a la espera.
    public func setLongNoteMinutes(_ m: Double) { sync.setLongNoteThreshold(m * 60) }
    public func downloadLongNote() { RingLog.add("nota larga: descargar"); run(sync.decideLong(.download)) }
    public func discardLongNote() { RingLog.add("nota larga: borrar sin guardar"); run(sync.decideLong(.discard)) }
    public func laterLongNote() { RingLog.add("nota larga: dejar en el anillo"); run(sync.decideLong(.later)) }

    // Salud
    public var health: HealthStore?
    @Published public private(set) var measuring: HealthKind?
    @Published public private(set) var measureError: String?
    private var measureTimer: Timer?
    private var historyStep: Int?
    private var historyBuffer = Data()
    private var historyTimer: Timer?
    private var lastHistory = Date.distantPast

    /// Debe devolver true solo cuando la nota ya este escrita en disco.
    public var onRecording: ((Recording) async -> Bool)?

    private static let service = CBUUID(string: "56FF"), hid = CBUUID(string: "1812")
    private static let write = CBUUID(string: "33F3"), notify = CBUUID(string: "33F4")
    private static let savedID = "ringPeripheralID"
    private var central: CBCentralManager!
    private var ring: CBPeripheral?
    private var writer: CBCharacteristic?
    private var parser = RingParser()
    private var sync: RingSync
    private var heartbeat: Timer?
    private var progress = Date()  // ultimo avance real: numero de notas o audio
    private var retries = 0
    private var generation = 0  // invalida acciones retrasadas de una conexion anterior

    public init(clearsRing: Bool, demo: Bool = false, longNoteMinutes: Double = 0) {
        sync = RingSync(clearsRing: clearsRing, longNoteThreshold: longNoteMinutes * 60)
        super.init()
        if demo { status = .ready; battery = 64; return }  // sin Bluetooth
        var options: [String: Any] = [:]
        #if os(iOS)
        options[CBCentralManagerOptionRestoreIdentifierKey] = "ring-central"
        #endif
        central = CBCentralManager(delegate: self, queue: .main, options: options)
    }

    /// Pide que 1 y 2 toques no manden ordenes de mando. El firmware 152 lo confirma, pero enlazado sigue moviendo el volumen.
    private func sendTapRemote() {
        guard writer != nil else { return }
        send(RingPacket(cmd: RingCommand.tapRemote, data: Data([0])))
    }

    /// Mantener = hablar y soltar = terminar (V132-V139). Si ya graba con 4 toques, mantener lo para.
    private func holdChanged(_ down: Bool) {
        guard writer != nil else { return }  // avisos atrasados de antes de conectar
        guard down else { endLive(after: 0.6); return }  // las ultimas tramas pueden llegar tras soltar
        if live != nil { return }
        if recordingSince != nil { stopRecording(); return }
        guard LiveNote.supported(firmware: firmware) else { return }
        guard !sync.isBusy else { RingLog.add("mantener pulsado: ocupado con una descarga"); return }
        send(LiveNote.useRingMic)
        live = LiveNote(); liveProgress = Date()
        startHeartbeat()  // sin latidos, el anillo corta el audio
    }

    private func receiveLive(_ p: RingPacket) {
        guard live != nil else { return }
        live?.receive(p); liveProgress = Date()
        guard !liveHold, live?.frames.isEmpty == false else { return }
        RingLog.add("en directo: primer audio a los \(Int(Date().timeIntervalSince(live!.startedAt) * 1000)) ms")
        liveHold = true; status = .recording; recordingSince = live?.startedAt
    }

    private func endLive(after delay: TimeInterval) {
        guard let start = live?.startedAt else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.live?.startedAt == start else { return }
            self.finishLive()
            self.run([])  // apaga los latidos y repone el estado
        }
    }

    /// Guarda lo que haya llegado, tambien si se corta la conexion: esta nota no queda en el anillo.
    private func finishLive() {
        guard let note = live else { return }
        live = nil
        RingLog.add("en directo: \(note.duration) s, perdidos \(note.lost) paquetes")
        if liveHold { recordingSince = nil; liveHold = false; status = .ready }
        guard let rec = note.recording else { return }
        Task { [weak self] in
            let ok = await self?.onRecording?(rec) ?? false
            RingLog.add("nota en directo guardada: \(ok)")
            if !ok { self?.lastError = String(localized: "The note could not be saved") }
        }
    }

    /// Mantener pulsado mientras graba termina la nota. Un toque suelto no sirve: el anillo no avisa de el.
    private func stopRecording() {
        guard let start = recordingSince else { return }
        RingLog.add("parar al mantener pulsado")
        send(RingPacket(cmd: 0x3F))
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, g == self.generation, self.recordingSince == start else { return }
            RingLog.add("3f no ha parado; pruebo 30 [10]")
            self.send(RingPacket(cmd: 0x30, data: Data([10, 0])))
        }
    }

    /// Suelta el anillo para usarlo con otro aparato. Se recuerda hasta pulsar "Conectar".
    public private(set) var paused: Bool {
        get { UserDefaults.standard.bool(forKey: "ringPaused") }
        set { UserDefaults.standard.set(newValue, forKey: "ringPaused") }
    }

    public func disconnect() {
        guard !sync.isBusy, recordingSince == nil, live == nil else { return }
        RingLog.add("desconectado a mano")
        paused = true
        release()
    }

    /// Una app no puede encender el Bluetooth: esto hace que iOS ensene su propia ventana para activarlo.
    private var powerPrompt: CBCentralManager?
    public func askForBluetooth() {
        RingLog.add("pedir Bluetooth")
        powerPrompt = CBCentralManager(delegate: nil, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: true])
    }

    public func reconnect() {
        RingLog.add("conectar a mano")
        paused = false; lastError = nil; retries = 0
        connect()
    }

    private func release() {
        if central.state == .poweredOn {
            central.stopScan()
            if let ring { central.cancelPeripheralConnection(ring) }
        }
        dropped()
        lastError = nil; status = .paused
    }

    public func syncNow() {
        guard live == nil else { return }
        lastError = nil; retries = 0
        if writer != nil { run(sync.start()) } else { connect() }
    }

    private func connect() {
        guard central?.state == .poweredOn, !paused else { return }
        if let ring {
            if ring.state == .connected { ring.delegate = self; ring.discoverServices([Self.service]) }
            else { status = .connecting; central.connect(ring) }  // sin caducidad: iOS conecta al reaparecer
            return
        }
        let known = UserDefaults.standard.string(forKey: Self.savedID).flatMap(UUID.init)
            .map { central.retrievePeripherals(withIdentifiers: [$0]) } ?? []
        let connected = central.retrieveConnectedPeripherals(withServices: [Self.service, Self.hid])
        if let p = known.first ?? connected.first(where: { Self.isRing($0.name) }) { use(p); return }
        status = .searching
        central.scanForPeripherals(withServices: nil)
    }

    private static func isRing(_ name: String?) -> Bool {
        // Con el firmware V132 y derivados el mismo anillo pasa a llamarse "Joty".
        // Tambien vale cualquier nombre propio que lleve "Narval".
        guard let n = name?.uppercased() else { return false }
        return n.hasPrefix("SR116") || n.hasPrefix("JOTY") || n.contains("NARVAL")
    }

    private func use(_ p: CBPeripheral) {
        central.stopScan()
        ring = p
        p.delegate = self
        UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.savedID)
        connect()
    }

    private func send(_ p: RingPacket) {
        guard let ring, let writer else { RingLog.add("no enviado \(String(p.cmd, radix: 16))"); return }
        if p.cmd != RingCommand.heartbeat { RingLog.add("-> \(String(p.cmd, radix: 16)) \(p.data.map { String($0, radix: 16) })") }
        ring.writeValue(p.encoded, for: writer, type: .withoutResponse)
    }

    private func run(_ actions: [RingSync.Action]) {
        for a in actions {
            switch a {
            case .send(let p): send(p)
            case .after(let delay, let step):
                let g = generation
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, g == self.generation else { return }
                    self.run(self.sync.step(step))
                }
            case .save:
                guard let rec = sync.finished else { continue }
                let g = generation
                retries = 0
                Task { [weak self] in
                    guard let self else { return }
                    let ok = await self.onRecording?(rec) ?? false
                    RingLog.add("nota de \(rec.duration) s guardada: \(ok)")
                    guard g == self.generation else { return }  // desconectado: no borrar a ciegas
                    self.run(self.sync.saved(ok: ok))
                }
            case .recording(let on): status = on ? .recording : .ready; recordingSince = on ? Date() : nil
            case .button(let down):
                holding = down
                holdChanged(down)
            case .failed(let why): failed(why)
            case .idle: DispatchQueue.main.async { [weak self] in self?.refreshHealth() }
            }
        }
        if let p = sync.progress {
            let start = (download?.total == p.total && p.received > 1) ? download?.startedAt : nil
            download = Download(received: p.received, total: p.total, startedAt: start ?? Date(), discarding: sync.discarding)
            if p.received % 500 == 0 { RingLog.add("bajando \(p.received)/\(p.total)") }
        } else if download != nil { download = nil }
        waitingLongNote = sync.waitingSeconds
        if sync.isBusy { status = .syncing; startHeartbeat() }
        else if live == nil {
            heartbeat?.invalidate(); heartbeat = nil
            if status == .syncing { status = .ready }
        }
    }

    /// El anillo cancela la descarga si deja de recibir latidos; si calla 20 s, se abandona sin borrar.
    private func startHeartbeat() {
        guard heartbeat == nil else { return }
        progress = Date()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.send(RingPacket(cmd: RingCommand.heartbeat))
                if self.live != nil {
                    // Se perdio el aviso de soltar, o el anillo no llego a mandar audio.
                    if Date().timeIntervalSince(self.liveProgress) > 4 { self.finishLive(); self.run([]) }
                    return
                }
                if self.sync.isWaiting { self.progress = Date(); return }  // esperando tu decision: no abortar
                if Date().timeIntervalSince(self.progress) > 10 {
                    self.run(self.sync.abort(String(localized: "The ring stopped responding; the note is still stored on it")))
                }
            }
        }
    }

    private func failed(_ why: String) {
        RingLog.add("fallo: \(why)")
        guard retries < 3 else { lastError = why; return }
        retries += 1
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, g == self.generation, self.live == nil else { return }
            self.run(self.sync.start())
        }
    }

    // MARK: Salud

    /// Pasos de hoy y los 7 dias de pulso y oxigeno que guarda el anillo. Las notas tienen prioridad.
    public func refreshHealth(force: Bool = false) {
        guard writer != nil, !sync.isBusy, recordingSince == nil, live == nil, measuring == nil else { return }
        send(RingPacket(cmd: 0x1D))
        guard historyStep == nil, force || Date().timeIntervalSince(lastHistory) > 900 else { return }
        lastHistory = Date()
        requestHistory(step: 0)
    }

    /// Pasos 0-6: pulso y oxigeno (0x24). 7-13: sueno (0x22). Cada grupo, de hace 6 dias a hoy.
    private func requestHistory(step: Int) {
        historyTimer?.invalidate()
        guard step < 14, writer != nil, !sync.isBusy, recordingSince == nil, measuring == nil else {
            if step < 14 { lastHistory = .distantPast }  // interrumpido: se repetira
            historyStep = nil
            return
        }
        historyStep = step; historyBuffer = Data()
        send(RingPacket(cmd: step < 7 ? 0x24 : 0x22, data: Data([UInt8(6 - step % 7)])))
        historyWait(5)
    }

    private func historyWait(_ t: TimeInterval) {
        historyTimer?.invalidate()
        historyTimer = Timer.scheduledTimer(withTimeInterval: t, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.historyStepDone() }
        }
    }

    private func historyStepDone() {
        guard let step = historyStep else { return }
        if !historyBuffer.isEmpty { RingLog.add("historial \(step < 7 ? "salud" : "sueno") dia -\(6 - step % 7): \(historyBuffer.count) bytes") }
        if step < 7 { health?.merge(HealthParser.records(historyBuffer)) } else { health?.merge(HealthParser.sleep(historyBuffer)) }
        requestHistory(step: step + 1)
    }

    public func measure(_ kind: HealthKind) {
        guard writer != nil, !sync.isBusy, recordingSince == nil else { measureError = String(localized: "The ring is busy or disconnected"); return }
        guard measuring == nil else { return }
        measureError = nil; measuring = kind
        send(kind == .heart ? RingPacket(cmd: 0x07) : RingPacket(cmd: 0x17, data: Data([1])))
        measureTimer = Timer.scheduledTimer(withTimeInterval: 80, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopMeasuring(error: String(localized: "Could not measure. Adjust the ring and keep your hand still.")) }
        }
    }

    public func stopMeasuring(error: String? = nil) {
        guard measuring != nil else { return }
        measureTimer?.invalidate(); measuring = nil; measureError = error
        send(RingPacket(cmd: 0x08))
    }

    /// Cada cuantos minutos mide solo el anillo; 0 lo apaga. De fabrica se ha visto cada 5.
    public func setAutoMeasure(minutes: Int) {
        UserDefaults.standard.set(minutes, forKey: "autoMinutes")
        sendAutoMeasure()
    }

    private func sendAutoMeasure() {
        guard let m = UserDefaults.standard.object(forKey: "autoMinutes") as? Int else { return }  // sin elegir, no se toca
        send(RingPacket(cmd: 0x1E, data: Data([0, 0, 23, 59, m > 0 ? 1 : 0, UInt8(m > 0 ? min(m, 60) : 5)])))
    }

    private func receiveHealth(_ p: RingPacket) {
        switch p.cmd {
        case 0x1D: if let s = HealthParser.steps(p.data) { health?.merge(s) }
        case 0x24 where (historyStep ?? 99) < 7, 0x22 where (historyStep ?? 0) >= 7: historyBuffer.append(p.data); historyWait(1)
        case 0x2B, 0x2C, 0x2D where historyStep != nil: historyStepDone()
        case 0x0B, 0x18:
            let kind: HealthKind = p.cmd == 0x0B ? .heart : .oxygen
            guard let v = p.data.last.map(Int.init), kind.valid.contains(v) else { return }
            health?.merge([Reading(kind: kind, date: Date(), value: v)])
            if measuring == kind { stopMeasuring() }
        default: break
        }
    }

    private func dropped() {
        finishLive()
        if measuring != nil { measureTimer?.invalidate(); measuring = nil; measureError = String(localized: "Lost connection to the ring") }
        historyTimer?.invalidate(); historyStep = nil
        generation += 1
        writer = nil; holding = false; firmware = nil; recordingSince = nil; download = nil; charging = false
        batteryTimer?.invalidate(); batteryTimer = nil
        parser = RingParser()
        sync.disconnected()
        heartbeat?.invalidate(); heartbeat = nil
    }
}

extension RingClient: @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    #if os(iOS)
    public func centralManager(_ c: CBCentralManager, willRestoreState dict: [String: Any]) {
        if let p = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first { ring = p; p.delegate = self }
    }
    #endif

    public func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn: if paused { release() } else { connect() }
        case .unauthorized: status = .unauthorized
        default: dropped(); status = .bluetoothOff
        }
    }

    public func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        if Self.isRing(ad[CBAdvertisementDataLocalNameKey] as? String ?? p.name) { use(p) }
    }

    public func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        if paused { c.cancelPeripheralConnection(p); return }
        p.delegate = self
        p.discoverServices([Self.service])
    }

    public func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        if paused { return }
        lastError = error?.localizedDescription
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.connect() }
    }

    public func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        dropped()
        connect()
    }

    public func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        // Solo el canal propio: tocar los servicios estandar puede hacer que iOS pida enlazar el anillo.
        guard let s = p.services?.first(where: { $0.uuid == Self.service }) else { return }
        p.discoverCharacteristics([Self.write, Self.notify], for: s)
    }

    public func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        writer = s.characteristics?.first { $0.uuid == Self.write }
        if let n = s.characteristics?.first(where: { $0.uuid == Self.notify }) {
            if n.isNotifying { ready() } else { p.setNotifyValue(true, for: n) }  // ya activo si iOS restauro la app
        }
    }

    private func ready() {
        guard writer != nil else { return }
        status = .ready; lastError = nil; retries = 0
        RingLog.add("conectado, MTU \(ring?.maximumWriteValueLength(for: .withoutResponse) ?? 0)")
        RingClock.noteSet()
        send(RingClock.packet())  // sin la app del fabricante, nadie mas le pone la hora
        sendAutoMeasure()
        sendTapRemote()
        send(RingPacket(cmd: RingCommand.info))
        send(RingPacket(cmd: RingCommand.battery, data: Data([0, 0])))
        batteryTimer?.invalidate()
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.sync.isBusy else { return }
                self.send(RingPacket(cmd: RingCommand.battery, data: Data([0, 0])))
            }
        }
        run(sync.start())  // recoge lo que se grabo lejos del movil
    }

    public func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
        guard ch.uuid == Self.notify else { return }
        if ch.isNotifying { ready() } else { lastError = error?.localizedDescription }
    }

    public func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard ch.uuid == Self.notify, let v = ch.value else { return }
        for packet in parser.feed(v) {
            switch packet.cmd {
            case RingCommand.fileCount, RingCommand.pullAudio: progress = Date()
            default: break
            }
            if packet.cmd == RingCommand.pullAudio {
                if packet.current == 1 || packet.current >= packet.total { RingLog.add("<- audio \(packet.current)/\(packet.total)") }
            } else if packet.cmd == RingCommand.liveAudio {
                receiveLive(packet)
                continue
            } else if packet.cmd != RingCommand.heartbeat {
                RingLog.add("<- \(String(packet.cmd, radix: 16)) \(packet.data.prefix(16).map { String($0, radix: 16) })")
            }
            if packet.cmd == RingCommand.battery, let b = packet.data.first, b <= 100 {
                battery = Int(b)
                if packet.data.count > 1 { charging = packet.data[packet.data.startIndex + 1] == 1 }
            }
            if packet.cmd == RingCommand.info, packet.data.count >= 2 {
                firmware = Int(packet.data[0]) | Int(packet.data[1]) << 8
                let can = LiveNote.supported(firmware: firmware)
                if can != holdToTalk { UserDefaults.standard.set(can, forKey: Self.holdKey); holdToTalk = can }
            }
            receiveHealth(packet)
            run(sync.receive(packet))
        }
    }
}
