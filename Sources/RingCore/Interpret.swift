import AVFoundation
import Foundation
import NaturalLanguage
import Speech

/// Modo interprete: tu hablas en español o ingles, la otra persona en chino. Aqui se decide quien ha hablado y en que.
public enum Interpret {
    public enum Tongue: String, CaseIterable, Sendable {
        case es, en, zh
        public var speech: String { switch self { case .es: "es-ES"; case .en: "en-US"; case .zh: "zh-CN" } }
        public var translation: String { self == .zh ? "zh-Hans" : rawValue }
        var natural: NLLanguage { switch self { case .es: .spanish; case .en: .english; case .zh: .simplifiedChinese } }
    }
    public struct Heard: Sendable {
        public let tongue: Tongue, text: String, confidence: Double
        public init(_ tongue: Tongue, _ text: String, _ confidence: Double) { self.tongue = tongue; self.text = text; self.confidence = confidence }
    }

    /// Los tres dictados escuchan lo mismo: gana el que esta seguro y ademas ha escrito algo que parece de su idioma.
    public static func pick(_ all: [Heard]) -> Heard? {
        func score(_ h: Heard) -> Double {
            let letters = h.text.filter(\.isLetter)
            guard !letters.isEmpty else { return 0 }
            let han = Double(letters.unicodeScalars.filter { (0x3400...0x9FFF).contains($0.value) }.count) / Double(letters.unicodeScalars.count)
            if h.tongue == .zh { return han > 0.5 ? h.confidence : 0 }
            let r = NLLanguageRecognizer()
            r.languageConstraints = [.spanish, .english]
            r.processString(h.text)
            return h.confidence * (0.3 + 0.7 * (r.languageHypotheses(withMaximum: 2)[h.tongue.natural] ?? 0))
        }
        return all.map { ($0, score($0)) }.filter { $0.1 >= 0.35 }.max { $0.1 < $1.1 }?.0
    }

    @available(iOS 26, macOS 26, *)
    private static func transcriber(_ t: Tongue) async -> SpeechTranscriber? {
        guard SpeechTranscriber.isAvailable, let l = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: t.speech)) else { return nil }
        return SpeechTranscriber(locale: l, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.transcriptionConfidence])
    }

    /// Deja los tres dictados en el dispositivo. true si ya estan.
    @available(iOS 26, macOS 26, *)
    public static func prepareSpeech(download: Bool) async throws -> Bool {
        for t in Tongue.allCases {
            guard let m = await transcriber(t) else { return false }
            if await AssetInventory.status(forModules: [m]) == .installed { continue }
            guard download else { return false }
            try await AssetInventory.assetInstallationRequest(supporting: [m])?.downloadAndInstall()
        }
        return true
    }

    @available(iOS 26, macOS 26, *)
    public static func hear(_ url: URL) async -> [Heard] {
        await withTaskGroup(of: Heard?.self) { g in
            for t in Tongue.allCases { g.addTask { try? await hear(url, t) } }
            var out: [Heard] = []
            for await h in g { if let h { out.append(h) } }
            return out
        }
    }

    @available(iOS 26, macOS 26, *)
    private static func hear(_ url: URL, _ t: Tongue) async throws -> Heard? {
        guard let m = await transcriber(t), await AssetInventory.status(forModules: [m]) == .installed else { return nil }
        let analyzer = SpeechAnalyzer(modules: [m])
        async let result: (String, Double) = {
            var text = "", sum = 0.0, n = 0.0
            for try await r in m.results where r.isFinal {
                text += String(r.text.characters)
                for run in r.text.runs { if let c = run.transcriptionConfidence { let k = Double(r.text[run.range].characters.count); sum += c * k; n += k } }
            }
            return (text.trimmingCharacters(in: .whitespacesAndNewlines), n > 0 ? sum / n : 0)
        }()
        if let end = try await analyzer.analyzeSequence(from: AVAudioFile(forReading: url)) { try await analyzer.finalizeAndFinish(through: end) }
        else { await analyzer.cancelAndFinishNow() }
        let (text, confidence) = try await result
        return Heard(t, text, confidence)
    }
}
