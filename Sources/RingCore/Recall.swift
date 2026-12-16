import Foundation
import NaturalLanguage

/// "Narval, ¿que pense sobre...?": reconoce la pregunta y busca en las notas, sin salir del dispositivo.
public enum Recall {
    private static func fold(_ s: some StringProtocol) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es")) }
    private static func words(_ s: String) -> [String] { fold(s).split { !$0.isLetter && !$0.isNumber }.map(String.init) }

    private static let asking = Set(words("""
        que cual cuales cuando cuanto cuanta cuantos cuantas como donde quien quienes por de con a sobre dime busca buscame encuentra resume resumeme recuerdas sabes hay he tengo \
        what which when where who how why did do does tell find search summarize have is are
        """))

    /// Palabras cortas que, delante de Narval, indican una nota sobre la app: "Idea para Narval, que vibre".
    private static let about = Set(words("para idea ideas app con sobre de del en la mi tu que y o si no es un una los las for about the app with my"))
    /// Como suena, no como se escribe: b = v, sin h y sin letras dobles. "Einnarbol" queda en "einarvol".
    private static func sound(_ w: String) -> String {
        w.reduce(into: "") { out, c in
            let c: Character = c == "b" ? "v" : c
            if c != "h", out.last != c { out.append(c) }
        }
    }
    private static func isName(_ w: String) -> Bool { distance(sound(w), "narval") <= 1 }
    /// "einarvol": el saludo y el nombre pegados.
    private static func isGlued(_ w: String) -> Bool { let s = sound(w); return (1...3).contains(s.count - 6) && distance(String(s.suffix(6)), "narval") <= 1 }

    /// "Hey Narval, modo chino" (true), "Hey Narval, para" (false), o nil si no es ninguna de las dos.
    public static func interpreter(in text: String) -> Bool? {
        guard let rest = addressed(text) else { return nil }
        let w = Set(words(rest))
        guard (1...6).contains(w.count) else { return nil }
        if !w.isDisjoint(with: words("para parar termina terminar apaga apagar sal salir quita fin acaba stop off exit end finish")) { return false }
        let mode = !w.isDisjoint(with: words("modo mode activa pon empieza traductor interprete translator interpreter"))
        return mode && !w.isDisjoint(with: words("chino china chinese traductor interprete translator interpreter")) ? true : nil
    }

    /// La pregunta sin el "Narval" del principio, o nil si es una nota normal.
    public static func question(in text: String) -> String? {
        guard let rest = addressed(text) else { return nil }
        // "Narval necesita un icono" es una nota sobre Narval, no una pregunta.
        let after = words(rest)
        guard after.count >= 2, rest.hasPrefix("¿") || rest.hasSuffix("?") || asking.contains(after[0]) else { return nil }
        return rest.hasPrefix("¿") ? "¿" + rest.dropFirst().prefix(1).uppercased() + rest.dropFirst(2) : rest.prefix(1).uppercased() + rest.dropFirst()
    }

    /// Lo que va detras de "Hey Narval", o nil si no empieza asi.
    private static func addressed(_ text: String) -> String? {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        func next() -> String {
            let raw = rest.prefix { !$0.isWhitespace }
            rest = rest[raw.endIndex...].drop { $0.isWhitespace }
            return fold(raw).filter(\.isLetter)
        }
        // El dictado escribe "Hey Narval" de mil maneras: "Heri Narval", "Kevin Narval", "Hoy en Narval", "einarvar", "naval"...
        let first = next()
        if !isName(first), !isGlued(first) {
            guard (1...5).contains(first.count), first == "en" || !about.contains(first) else { return nil }
            var second = next()
            if first == "hoy", second == "en" { second = next() }
            // "en arbol", "einar vol": el dictado parte el nombre en dos.
            if second == "nar" { second += next() }
            guard isName(second) && first != "en" || isGlued(first + second) || isName(first + second) else { return nil }
        }
        return String(rest)
    }

    private static func distance(_ a: String, _ b: String) -> Int {
        let b = Array(b); var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var last = row[0]; row[0] = i + 1
            for j in b.indices { (last, row[j + 1]) = (row[j + 1], min(row[j + 1] + 1, row[j] + 1, last + (x == b[j] ? 0 : 1))) }
        }
        return row[b.count]
    }

    /// "ayer", "esta semana"...: el tramo del que se pregunta.
    public static func period(in question: String, now: Date = Date(), calendar c: Calendar = .current) -> DateInterval? {
        let q = " " + words(question).joined(separator: " ") + " ", day = c.startOfDay(for: now)
        func has(_ s: String...) -> Bool { s.contains { q.contains(" \($0) ") } }
        func days(_ from: Int, _ to: Int) -> DateInterval { DateInterval(start: c.date(byAdding: .day, value: from, to: day)!, end: c.date(byAdding: .day, value: to, to: day)!) }
        func previous(_ u: Calendar.Component) -> DateInterval? { c.date(byAdding: u, value: -1, to: now).flatMap { c.dateInterval(of: u, for: $0) } }
        if has("anteayer", "antes de ayer") { return days(-2, -1) }
        if has("ayer", "anoche", "yesterday", "last night") { return days(-1, 0) }
        if has("hoy", "today", "esta manana", "this morning") { return days(0, 1) }
        if has("semana pasada", "last week") { return previous(.weekOfYear) }
        if has("esta semana", "this week") { return c.dateInterval(of: .weekOfYear, for: now) }
        if has("mes pasado", "last month") { return previous(.month) }
        if has("este mes", "this month") { return c.dateInterval(of: .month, for: now) }
        return nil
    }

    /// Pregunta por el momento: solo entonces se dice la fecha.
    public static func asksWhen(_ q: String) -> Bool { let w = words(q); return !Set(w).isDisjoint(with: ["cuando", "fecha", "when", "date"]) || " \(w.joined(separator: " ")) ".contains(" que dia ") }
    /// "manana viene Marta" no se entiende sin saber el dia de la nota.
    public static func isRelative(_ t: String) -> Bool {
        !Set(words(t)).isDisjoint(with: ["hoy", "manana", "ayer", "semana", "mes", "lunes", "martes", "miercoles", "jueves", "viernes", "sabado", "domingo", "today", "tomorrow", "yesterday", "week", "month"])
    }

    public struct Hit: Sendable {
        public let note: Note; public let score: Double; public let sentence: String
        /// Coincidencia clara: vale para responder sin que la IA lo confirme.
        public var sure: Bool { score >= 0.24 }
    }

    private static let empty = Set(words("""
        que de la el los las un una unos unas y o a en con por para sobre del al me mi mis se lo le les es son fue era hay he ha han habia como cuando donde cual cuales quien \
        dije digo dicho pense pienso pensado pensaba apunte anote hable hablo comente conte sabes dime recuerdas recuerdame tenia tengo algo acerca nota notas idea ideas ultima ultimo vez \
        hoy ayer anteayer anoche semana pasada pasado mes este esta esto eso ese esa \
        what did i the a an of about on in to and or my me is was were are when where who which say said think thought note notes idea ideas last today yesterday week month this that tell do have
        """))
    /// Raiz aproximada: "calefaccion" y "calefacciones", "proveedor" y "proveedores".
    static func stems(_ s: String) -> Set<String> { Set(words(s).filter { $0.count > 2 && !empty.contains($0) }.map { String($0.prefix(6)) }) }

    static func sentences(_ t: String) -> [String] {
        var out: [String] = []
        t.enumerateSubstrings(in: t.startIndex..., options: .bySentences) { s, _, _, _ in
            if let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { out.append(s) }
        }
        return out.isEmpty ? [t] : out
    }
}

/// Busca las notas que mejor responden: palabras en comun (pesan mas las raras) y parecido de significado.
public actor RecallIndex {
    public static let shared = RecallIndex()
    private let model = NLContextualEmbedding(language: .spanish)  // el modelo latino sirve tambien para ingles
    private var ready = false
    private var cache: [String: [Double]] = [:]

    /// Sin el modelo se busca solo por palabras. Descargarlo se pide al abrir la app, nunca a mitad de una pregunta.
    @discardableResult public func prepare(download: Bool = false) async -> Bool {
        guard !ready, let model else { return ready }
        if download, !model.hasAvailableAssets { _ = try? await model.requestAssets() }
        ready = model.hasAvailableAssets && (try? model.load()) != nil
        return ready
    }

    private func vector(_ s: String) -> [Double]? {
        if let v = cache[s] { return v }
        guard ready, let model, let r = try? model.embeddingResult(for: s, language: nil) else { return nil }
        var sum = [Double](repeating: 0, count: model.dimension), n = 0.0
        r.enumerateTokenVectors(in: s.startIndex..<s.endIndex) { v, _ in for i in v.indices { sum[i] += v[i] }; n += 1; return true }
        guard n > 0 else { return nil }
        let v = sum.map { $0 / n }
        cache[s] = v
        return v
    }

    /// De mas a menos. `score` por encima de `sure` es una coincidencia clara.
    public func search(_ question: String, in notes: [Note], limit: Int = 5, now: Date = Date()) async -> [Recall.Hit] {
        await prepare()
        let when = Recall.period(in: question, now: now)
        let pool = notes.filter { n in n.deletedAt == nil && n.isQuestion != true && n.text?.isEmpty == false && when.map { $0.start <= n.recordedAt && n.recordedAt < $0.end } != false }
        let wanted = Recall.stems(question)
        if wanted.isEmpty {  // "¿que dije ayer?": todo lo de ese dia
            guard when != nil else { return [] }
            return pool.sorted { $0.recordedAt > $1.recordedAt }.prefix(limit).map { .init(note: $0, score: 1, sentence: Recall.sentences($0.text!)[0]) }
        }
        let stems = pool.map { Recall.stems("\($0.title ?? "") \($0.text!)") }
        let weight = Dictionary(uniqueKeysWithValues: wanted.map { w in (w, log(1 + Double(pool.count + 1) / Double(1 + stems.filter { $0.contains(w) }.count))) })
        let total = weight.values.reduce(0, +)
        let parts = pool.map { Array(Recall.sentences($0.text!).prefix(40)) }
        let vectors = parts.map { $0.map(vector) }
        // Sin restar la media, todas las frases se parecen demasiado entre si.
        let all = vectors.flatMap { $0 }.compactMap { $0 }
        let mean = all.first.map { f in f.indices.map { i in all.reduce(0) { $0 + $1[i] } / Double(all.count) } } ?? []
        let asked = all.count > 3 ? vector(question) : nil
        func near(_ v: [Double]?) -> Double {
            guard let v, let asked else { return 0 }
            var ab = 0.0, aa = 0.0, bb = 0.0
            for i in mean.indices { let a = asked[i] - mean[i], b = v[i] - mean[i]; ab += a * b; aa += a * a; bb += b * b }
            return aa * bb > 0 ? max(0, ab / (aa * bb).squareRoot()) : 0
        }
        return pool.indices.map { i -> Recall.Hit in
            let common = wanted.intersection(stems[i]).reduce(0) { $0 + weight[$1]! } / total
            let best = zip(parts[i], vectors[i]).map { s, v in (s, near(v), Double(Recall.stems(s).intersection(wanted).count)) }.max { $0.1 + $0.2 < $1.1 + $1.2 }!
            return .init(note: pool[i], score: common + best.1, sentence: best.0)
        }
        .filter { $0.score >= 0.12 }.sorted { $0.score > $1.score }.prefix(limit).map { $0 }
    }
}
