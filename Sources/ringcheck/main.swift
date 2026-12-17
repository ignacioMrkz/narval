import Foundation
import RingCore

// swift run ringcheck <captura.raw> <salida.wav>: prueba el nucleo con una captura real.
func check(_ ok: Bool, _ name: String) { print(ok ? "  ok   \(name)" : "  FALLO \(name)"); if !ok { exit(1) } }
func pkt(_ c: UInt16, _ d: [UInt8]) -> RingPacket { RingPacket(cmd: c, data: Data(d)) }

let raw = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
func parse(_ size: Int) -> [RingPacket] {
    var p = RingParser(), out: [RingPacket] = [], i = 0
    while i < raw.count { out += p.feed(raw.subdata(in: i..<min(i + size, raw.count))); i += size }
    return out
}
let packets = parse(raw.count)
check([1, 7, 97, 244, 509].allSatisfy { parse($0) == packets }, "mismo resultado con notificaciones de cualquier tamano")
let audio = packets.filter { $0.cmd == RingCommand.pullAudio }
check(audio.count == 115, "115 paquetes de audio")

let clear = { (a: [RingSync.Action]) in a.contains { if case .send(let p) = $0 { return p.cmd == RingCommand.clearAudio }; return false } }
func pulling(clears: Bool = true, count: UInt8 = 1) -> RingSync {
    var s = RingSync(clearsRing: clears)
    _ = s.receive(pkt(RingCommand.audioState, [0x10, 0]))
    _ = s.receive(pkt(RingCommand.audioState, [0x40, 0]))
    _ = s.step(.askCount)
    _ = s.receive(pkt(RingCommand.fileCount, [count, 0]))
    return s
}

var s = pulling()
var acts = audio.flatMap { s.receive($0) }
check(acts == [.save], "pide guardar una vez al completarse, y todavia no borra")
let rec = s.finished!
check(rec.frames.count == 1380 && abs(rec.duration - 27.6) < 0.01, "1380 tramas, 27,6 s")
print("       grabada:", rec.startedAt.formatted(date: .numeric, time: .standard))

let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ringcheck-\(UUID())")
defer { try? FileManager.default.removeItem(at: dir) }
let box = try Outbox(directory: dir)
var note = try await box.add(rec)
try FileManager.default.copyItem(at: box.audioURL(note.id), to: URL(fileURLWithPath: CommandLine.arguments[2]))
check(!clear(s.saved(ok: true)), "tras guardar, vuelve a contar antes de borrar")
_ = s.step(.clear)
let clears = { (a: [RingSync.Action], left: UInt8) in a.contains(.send(pkt(RingCommand.clearAudio, [left, 0]))) }
check(clears(s.receive(pkt(RingCommand.fileCount, [4, 0])), 3), "borra una y conserva 3 grabadas durante la descarga")
_ = s.receive(pkt(RingCommand.fileCount, [3, 0]))
check(!audio.flatMap { s.receive($0) }.contains(.save), "si el anillo repite la nota, no la duplica")

s = pulling(); _ = audio.flatMap { s.receive($0) }
check(!clear(s.saved(ok: false)), "si falla el guardado, no borra")
s = pulling(); acts = audio.enumerated().filter { $0.offset != 50 }.flatMap { s.receive($0.element) }
check(!acts.contains(.save) && !clear(acts) && !s.isBusy, "si falta un paquete, ni guarda ni borra")
s = pulling(); _ = audio.prefix(60).flatMap { s.receive($0) }; s.disconnected()
check(!s.isBusy && !s.start().isEmpty, "tras un corte puede reintentar")
s = pulling(clears: false); _ = audio.flatMap { s.receive($0) }
check(!clear(s.saved(ok: true)), "en modo prueba nunca borra")
s = pulling(count: 2); _ = audio.flatMap { s.receive($0) }
_ = s.saved(ok: true); _ = s.step(.clear); _ = s.receive(pkt(RingCommand.fileCount, [2, 0])); _ = s.step(.askCount)
check(s.receive(pkt(RingCommand.fileCount, [1, 0])) == [.send(pkt(RingCommand.pullAudio, []))], "con dos notas, pasa a la segunda")
s = pulling(count: 2); _ = audio.flatMap { s.receive($0) }
_ = s.saved(ok: true); _ = s.step(.clear); _ = s.receive(pkt(RingCommand.fileCount, [2, 0])); _ = s.receive(audio[0])
check(s.step(.askCount).isEmpty && s.progress.map { $0 == (1, 115) } == true, "si el anillo manda solo la siguiente, no la corta")
check(s.receive(pkt(RingCommand.button, [1])) == [.button(true)], "detecta mantener pulsado")

s = pulling(); _ = audio.prefix(60).flatMap { s.receive($0) }
check(s.progress.map { $0 == (60, 115) } == true, "progreso 60/115")
check(s.receive(pkt(RingCommand.audioState, [0x30, 0])) == [.recording(true)], "detecta grabar durante una descarga")
s.toggleDiscard(); check(s.discarding, "descartar: marca la nota")
acts = audio.dropFirst(60).flatMap { s.receive($0) }
check(!acts.contains(.save) && !clear(acts), "descartar: termina de bajar y no la guarda")
check(s.step(.clear) == [.after(1, .clear)], "descartar: espera si se esta grabando")
_ = s.receive(pkt(RingCommand.audioState, [0x60, 0])); _ = s.step(.clear)
check(clears(s.receive(pkt(RingCommand.fileCount, [2, 0])), 1), "descartar: borra solo esa nota")
_ = s.receive(pkt(RingCommand.fileCount, [0, 0]))
s = RingSync(clearsRing: true); s.toggleDiscard(); check(!s.discarding, "sin descarga en curso, descartar no hace nada")

// Mantener pulsado: el audio real de la captura, reenviado como voz en directo
func live(_ seq: UInt16, _ d: Data) -> RingPacket { RingPacket(cmd: RingCommand.liveAudio, total: 0, current: seq, data: d) }
var l = LiveNote()
for (i, p) in audio.enumerated() { l.receive(live(UInt16(i + 1), p.data)) }
check(l.recording?.frames == rec.frames && l.lost == 0, "en directo: mismas tramas que la descarga")
check(try RingAudio.wav(from: l.frames).count > 800_000, "en directo: se decodifica")
l = LiveNote(); for i in [1, 2, 2, 5] { l.receive(live(UInt16(i), audio[i].data)) }
check(l.frames.count == 36 && l.lost == 2, "en directo: cuenta los perdidos y no repite")
l = LiveNote(); l.receive(live(.max, audio[0].data)); l.receive(live(1, audio[1].data))
check(l.lost == 0 && l.frames.count == 24, "en directo: la numeracion vuelve a 1")
l = LiveNote(); l.receive(live(1, audio[0].data)); l.receive(live(2, Data([1, 2, 3])))
check(l.recording == nil, "en directo: un roce no crea nota")
check(LiveNote.useRingMic.encoded == Data([0xFE, 0xFC, 0x28, 0, 1, 0, 1, 0, 2, 0, 1, 1]), "en directo: respuesta exacta al anillo")
check(LiveNote.supported(firmware: 134) && !LiveNote.supported(firmware: 152) && !LiveNote.supported(firmware: nil), "en directo: solo con V132-V139")
s = RingSync(clearsRing: true); _ = s.receive(pkt(RingCommand.audioState, [0x10, 0]))
check(s.receive(pkt(RingCommand.audioState, [0, 0])).first == .recording(false), "V134: fin de grabacion con estado 0")
s = RingSync(clearsRing: true); _ = s.receive(pkt(RingCommand.audioState, [0, 0]))
check(s.receive(pkt(RingCommand.fileCount, [1, 0])).contains(.send(pkt(RingCommand.stopTransfer, []))), "V134: sin aviso de inicio, va a por la nota al parar")
s = RingSync(clearsRing: true)
check(s.receive(pkt(RingCommand.fileCount, [0, 0])).isEmpty, "sin notas no baja nada")


// Salud: trama de pasos real del anillo y un registro de historial construido
let stepPkt = packets.first { $0.cmd == 0x1D }!
let day = HealthParser.steps(stepPkt.data, now: rec.startedAt)
check(day != nil, "pasos: \(day!.steps), \(day!.kcal) kcal, \(day!.meters) m")
let nowPkt = RingClock.packet(now: rec.startedAt)
let one = HealthParser.records(nowPkt.data.prefix(6) + Data([72, 97, 0, 0, 0, 0, 0, 0]), now: rec.startedAt)
check(one.map(\.value) == [72] && one[0].kind == .heart && one[0].date == rec.startedAt, "historial: pulso y hora, sin el oxigeno inventado")
let sample = Profile(height: 180, weight: 80)
check(sample.meters(10_000) == 7452 && sample.kcal(10_000) == 417, "pasos: distancia y calorias segun altura y peso")
let healthURL = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
let oldHealth = await HealthStore(url: healthURL)
await oldHealth.merge([Reading(kind: .oxygen, date: Date(timeIntervalSince1970: 1_790_000_000), value: 98), Reading(kind: .heart, date: Date(timeIntervalSince1970: 1_790_000_000), value: 60),
                 Reading(kind: .oxygen, date: Date(timeIntervalSince1970: 1_790_000_100.37), value: 96)])
let migrated = await HealthStore(url: healthURL).readings
check(migrated.map(\.value).sorted() == [60, 96], "historial antiguo: quita el oxigeno automatico, conserva el manual y el pulso")
let slot = { (min: Int, st: UInt8) -> Data in RingClock.packet(now: rec.startedAt.addingTimeInterval(Double(min * 60))).data.prefix(6) + Data([0, st]) }
let nights = Night.group(HealthParser.sleep(slot(0, 2) + slot(5, 0) + slot(10, 1) + slot(15, 2) + slot(20, 0) + slot(25, 2), now: rec.startedAt))
check(nights.count == 1 && nights[0].slots.count == 4 && nights[0].asleep == 900 && nights[0].awake == 300, "sueno: recorta los extremos y suma")
let noon = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_790_000_000)).addingTimeInterval(12 * 3600)
func sleeps(_ from: Double, _ n: Int) -> [SleepSlot] { (0..<n).map { SleepSlot(date: noon.addingTimeInterval(from * 3600 + Double($0) * 300), state: .asleep) } }
let mixed = sleeps(1, 8) + sleeps(11, 96)  // siesta a las 13:00 (40 min) y noche de 23:00 a 7:00
check(Night.group(mixed).count == 1 && Night.group(mixed)[0].asleep == 8 * 3600 && Night.group(mixed)[0].start == noon.addingTimeInterval(11 * 3600), "sueno: la siesta no se suma a la noche")
check(Night.naps(mixed).count == 1 && Night.naps(mixed)[0].asleep == 2400 && Night.naps(mixed)[0].day == Calendar.current.startOfDay(for: noon), "sueno: la siesta va aparte, en su dia")
let ud = UserDefaults(suiteName: "ringcheck-\(UUID())")!
let trip = Date(timeIntervalSince1970: 1_800_000_000)
RingClock.noteSet(now: trip.addingTimeInterval(-864000), offset: 28800, defaults: ud)
let before = Int(trip.timeIntervalSince1970) - 86400 + 28800
let inChina = RingClock.date(before, defaults: ud)
RingClock.noteSet(now: trip, offset: 3600, defaults: ud)
check(RingClock.date(before, defaults: ud) == inChina, "al cambiar de pais, los registros viejos no se mueven")
check(RingClock.date(Int(trip.timeIntervalSince1970) + 3600 + 60, defaults: ud) == trip.addingTimeInterval(60), "y los nuevos usan la hora nueva")
try await box.change(note.id) { $0.deletedAt = Date() }
let binned = await box.all()
check(binned[0].deletedAt != nil, "papelera"); try await box.change(note.id) { $0.deletedAt = nil }

note.text = "prueba"; note.status = .needsSend; try await box.update(note)
let again = try Outbox(directory: dir)
let stored = await again.all()
check(stored.count == 1 && stored[0].text == "prueba" && stored[0].status == .needsSend, "la cola sobrevive a cerrar la app")
check(Webhook(url: "http://x.com", secret: nil) == nil, "rechaza webhooks sin https")
let req = try Webhook(url: "https://example.com/h", secret: "k")!.request(for: note)
check(req.value(forHTTPHeaderField: "Authorization") == "Bearer k" && req.httpBody != nil, "peticion del webhook")

// Dos bots: uno, otro o los dos
let t0 = note.recordedAt, on = t0.addingTimeInterval(-60), late = t0.addingTimeInterval(60)
check(note.pending([:]).isEmpty, "sin bots no se envia")
check(note.pending([.grok: on]) == [.grok] && note.pending([.mausbot: on]) == [.mausbot], "solo al elegido")
check(note.pending([.grok: on, .mausbot: on]) == [.grok, .mausbot], "a los dos")
var half = note; half.markDelivered(.grok)
check(half.pending([.grok: on, .mausbot: on]) == [.mausbot], "si uno falla, solo se repite ese")
var old = note; old.status = .sent
check(old.pending([.grok: on, .mausbot: late]).isEmpty, "las enviadas antes a Grok no se repiten")
old.requested = [.mausbot]
check(old.pending([:]) == [.mausbot], "a mano se puede enviar una antigua")
old.markDelivered(.mausbot)
check(old.deliveredTo == [.grok, .mausbot] && old.pending([.grok: on, .mausbot: on]).isEmpty, "quedan apuntados los dos")
var bad = note; bad.lastError = "sin red"
check(bad.hasFailed([.grok: on]) && !bad.hasFailed([:]), "cuenta como fallida solo si el bot sigue activo")
bad.markDelivered(.grok)
check(!bad.hasFailed([.grok: on]) && bad.hasFailed([.grok: on, .mausbot: on]), "deja de contar cuando llega a todos")
var tries = note; var clock = t0
check(tries.isDue(clock), "una nota nueva sale ya")
for (i, wait) in [15.0, 900, 7200].enumerated() {
    tries.markFailed("sin red", now: clock)
    check(!tries.isDue(clock.addingTimeInterval(wait - 1)) && tries.isDue(clock.addingTimeInterval(wait)), "reintento \(i + 1) a los \(Int(wait)) s")
    clock = clock.addingTimeInterval(wait)
}
tries.markFailed("sin red", now: clock)
check(!tries.isDue(clock.addingTimeInterval(1e6)) && tries.hasFailed([.grok: on]), "despues solo a mano, sigue marcada")
tries.clearFailure()
check(tries.isDue(clock) && !tries.hasFailed([.grok: on]), "al llegar se quita la marca")
var gone = note; gone.deletedAt = Date()
check(gone.pending([.grok: on]).isEmpty, "lo borrado no se envia")
let legacy = try JSONDecoder().decode(Note.self, from: Data(#"{"id":"\#(UUID())","recordedAt":0,"duration":1,"text":"a","status":"sent","attempts":0,"sendAnyway":true}"#.utf8))
check(legacy.deliveredTo == [.grok], "lee las notas guardadas por versiones anteriores")
let cmd = """
curl -X POST "https://m.example.ts.net/hooks/api/bots/b1/messages" \\
  -H "Authorization: Bearer omb_K-1.x" \\
  -H "Content-Type: application/json" -d '{"message": "Hello"}'
"""
for c in [cmd, cmd.replacingOccurrences(of: "\n", with: " ")] {
    let p = Webhook.parse(command: c)
    check(p?.url == "https://m.example.ts.net/hooks/api/bots/b1/messages" && p?.secret == "omb_K-1.x", "saca direccion y clave del comando")
}
check(Webhook.parse(command: "https://example.com/h") == nil, "una URL sola se queda como esta")
let hook = Webhook(url: "https://example.com/h", secret: "k", kind: .mausbot)!
func body(_ n: Note) throws -> [String: Any] { try JSONSerialization.jsonObject(with: hook.request(for: n).httpBody!) as! [String: Any] }
let mb = try body(note)
check(mb["message"] as? String == "prueba" && mb["wait"] as? Int == 2 && mb.count == 2, "formato de MausBot")
var long = note; long.text = String(repeating: "a", count: 30_000)
check((try body(long)["message"] as! String).utf16.count <= 20_000, "respeta el limite de MausBot")
// Notas largas: se bajan como las demas, pero no salen solas
let longBox = try Outbox(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
func noteOf(_ secs: Int) async throws -> Note {
    var n = try await longBox.add(Recording(startedAt: Date(), frames: Array(repeating: audio[0].data.dropFirst(6).prefix(40), count: secs * 50)))
    n.text = "x"; n.status = .needsSend; return n
}
let five = try await noteOf(300)
var lq = RingSync(clearsRing: true)
_ = lq.start(); _ = lq.receive(pkt(RingCommand.fileCount, [3, 0]))
let firstOfLong = lq.receive(RingPacket(cmd: RingCommand.pullAudio, total: 7500, current: 1, data: audio[0].data))
check(firstOfLong.isEmpty && lq.progress?.total == 7500, "nota de 30 min: se baja sola, sin parar la cola")
let bots: [Destination: Date] = [.grok: .distantPast]
check(five.pending(bots) == [.grok] && !five.awaitsDecision(bots), "5 minutos justos: sale sola")
var big = try await noteOf(301)
check(big.pending(bots).isEmpty && big.awaitsDecision(bots) && !big.awaitsDecision([:]), "mas de 5 minutos: espera tu decision")
big.requested = [.grok]
check(big.pending(bots) == [.grok] && !big.awaitsDecision(bots), "nota larga: 'enviar' la manda")
big.markDelivered(.grok)
check(big.pending(bots).isEmpty && !big.awaitsDecision(bots), "nota larga: se envia una sola vez")
// Corregir el texto a mano
var sentNote = note; sentNote.title = "t"; sentNote.titleVersion = 2; sentNote.markDelivered(.grok)
var onlySaved = sentNote; onlySaved.correct("corregida")
check(onlySaved.text == "corregida" && onlySaved.titleVersion == nil && onlySaved.pending([.grok: .distantPast]).isEmpty && onlySaved.sendKey == note.sendKey, "corregir sin reenviar no manda nada")
var resent = sentNote; resent.correct("corregida", resendTo: [.grok])
check(resent.pending([:]) == [.grok] && resent.isDue(), "corregir y reenviar la deja lista solo para ese bot")
check(try hook.request(for: resent).value(forHTTPHeaderField: "Idempotency-Key") != hook.request(for: note).value(forHTTPHeaderField: "Idempotency-Key"), "la correccion no parece un duplicado")
resent.markDelivered(.grok)
check(resent.pending([.grok: .distantPast]).isEmpty, "la correccion se envia una sola vez")
// Preguntar a las notas
check(Recall.question(in: "Narval, ¿qué pensé de la casa?") == "¿Qué pensé de la casa?" && Recall.question(in: "Oye Naval qué dije ayer") == "Qué dije ayer", "pregunta: se reconoce, aunque el dictado escriba naval")
check(Recall.question(in: "Comprar pan y leche") == nil && Recall.question(in: "Narval.") == nil && Recall.question(in: "La app Narval funciona bien") == nil, "pregunta: una nota normal no lo es")
check(["Hey Narval, ¿qué dije hoy?", "Heri Narval, ¿qué dije hoy", "Hoy en Narval, qué pensé sobre la casa?", "Oye, Narval, ¿qué pensé sobre la casa?", "Einarvar qué dije hoy", "Heinarval, ¿qué dije hoy?", "Kevin Narval, qué dice hoy", "Heavy Narval, dime qué pensé del viaje", "E Narval, que dije ayer", "Narvel que dije ayer", "Einnarbol, dónde está Marta?", "Einarvol donde esta Marta", "Ey Nárbol dónde está Marta", "En árbol, ¿dónde está Marta?", "Einar vol qué dije ayer", "Hey nar val qué dije ayer", "El Narval que dije ayer"].allSatisfy { Recall.question(in: $0).map { !$0.lowercased().contains("nar") && !$0.lowercased().contains("rbol") } == true }, "pregunta: 'Hey Narval' como lo escribe el dictado")
check(["Narval necesita un icono nuevo", "Hoy en Narval hemos arreglado el sueño", "Esto es para Narval, ¿vale?", "Idea para Narval: que vibre al acabar", "Para Narval, que vibre al acabar", "Carnaval, qué hacemos este año", "Un árbol, ¿dónde lo planto?", "Con Arnaldo, qué hacemos", "Quedar con Marta, ¿dónde comemos?", "Ana va al médico, cuándo la llamo"].allSatisfy { Recall.question(in: $0) == nil }, "pregunta: una nota sobre Narval no lo es")
check(Recall.asksWhen("¿Cuándo sale mi vuelo?") && Recall.asksWhen("¿Qué día llega?") && !Recall.asksWhen("¿Dónde está Marta?"), "pregunta: la fecha, solo si se pide")
check(Recall.interpreter(in: "Hey Narval, modo chino") == true && Recall.interpreter(in: "Einnarbol, modo chino.") == true && Recall.interpreter(in: "Hey Narval, para") == false && Recall.interpreter(in: "Hey Narval, apaga el modo chino") == false, "interprete: se enciende y se apaga con la voz")
check(Recall.interpreter(in: "Hey Narval, ¿qué dije del viaje a China?") == nil && Recall.interpreter(in: "Modo chino para la app") == nil && Recall.interpreter(in: "Para mañana comprar pan") == nil, "interprete: ni preguntas ni notas lo encienden")
check(Interpret.pick([.init(.es, "Where is the nearest Subway Station", 0.83), .init(.en, "Where is the nearest subway station?", 0.93), .init(.zh, "Where is therors subastation.", 0.76)])?.tongue == .en
    && Interpret.pick([.init(.es, "En la cuenta, por favor", 0.93), .init(.en, "La Cuenta, por favor.", 0.54), .init(.zh, "Lauenta purtabor", 0.28)])?.tongue == .es
    && Interpret.pick([.init(.es, "", 0), .init(.en, "Mayo Hua Sheng.", 0.35), .init(.zh, "没有花生", 1)])?.tongue == .zh && Interpret.pick([.init(.es, "", 0), .init(.zh, "", 0)]) == nil, "interprete: sabe en que idioma se ha hablado")
check(Pinyin.of("我想去银行，行吗？") == "Wǒ xiǎng qù yínháng, xíng ma?" && Pinyin.of("音乐很好听") == "Yīnyuè hěn hǎotīng" && Pinyin.of("请问女厕所在哪里？").contains("nǚ") && Pinyin.of("多少钱？").hasSuffix("qián?") && Pinyin.of("你不能吃，不客气") == "Nǐ bù néng chī, bú kèqì", "pinyin: con tonos y la lectura correcta")
func tone(_ s: Double, _ a: Float) -> [Float] { (0..<Int(s * 16000)).map { a * sin(Float($0) * 0.08) + Float.random(in: -0.001...0.001) } }
var ph = Phrases(), got: [Double] = [], drafts = 0
for chunk in [tone(1, 0), tone(3, 0.1), tone(1, 0), tone(0.1, 0.3), tone(1, 0), tone(2, 0.1), tone(1.5, 0)] {
    for e in ph.feed(chunk) { if case .phrase(let s) = e { got.append(Double(s.count) / 16000) } else { drafts += 1 } }
}
check(got.count == 2 && abs(got[0] - 4.1) < 0.2 && abs(got[1] - 3.1) < 0.2 && drafts >= 2 && ph.finish() == nil, "micro: parte por silencios, da borradores y no cuenta un golpe")
let askBox = try Outbox(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
var memory: [Note] = []
for (i, t) in ["Los splits del salón no enfrían bien, hay que limpiar los filtros.", "La casa del pueblo necesita un tejado nuevo.", "Comprar leche, huevos y pan.", "Llamar al seguro del coche.", "El vuelo a Lisboa sale a las ocho."].enumerated() {
    var n = try await askBox.add(Recording(startedAt: Date().addingTimeInterval(Double(-i) * 86400), frames: Array(repeating: audio[0].data.dropFirst(6).prefix(40), count: 50)))
    n.text = t; memory.append(n)
}
let byWord = await RecallIndex.shared.search("¿Qué pensé de la casa del pueblo?", in: memory)
check(byWord.first?.note.id == memory[1].id && byWord[0].sure, "pregunta: encuentra la nota por palabras")
let yesterday = await RecallIndex.shared.search("¿Qué dije ayer?", in: memory)
check(yesterday.map(\.note.id) == [memory[1].id], "pregunta: 'ayer' trae solo lo de ayer")
if await RecallIndex.shared.prepare() {
    let byMeaning = await RecallIndex.shared.search("¿Qué dije de la calefacción y el aire acondicionado?", in: memory)
    check(byMeaning.first?.note.id == memory[0].id, "pregunta: encuentra la nota por significado")
}
let nothing = await RecallIndex.shared.search("¿Qué dije de los dinosaurios?", in: memory)
check(!nothing.contains(where: \.sure), "pregunta: si no hay nada, no se lo inventa")
var asked = memory[0]; asked.isQuestion = true
check(asked.pending([.grok: .distantPast]).isEmpty, "pregunta: no va a los bots")
print("TODO OK")
