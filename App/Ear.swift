import AVFoundation
import RingCore

/// El micro del iPhone, en frases. Sin actor: el audio llega por su propio hilo.
final class Ear: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "ear")
    private var phrases = Phrases(), muted = false
    private var onEvent: (@Sendable (Phrases.Event) -> Void)?

    static func permission() async -> Bool { await AVAudioApplication.requestRecordPermission() }

    func start(_ event: @escaping @Sendable (Phrases.Event) -> Void) throws {
        onEvent = event
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers])  // la musica sigue mientras no se use
        try session.setActive(true)
        let input = engine.inputNode, from = input.outputFormat(forBus: 0)
        guard from.sampleRate > 0, from.channelCount > 0,
              let to = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Phrases.rate), channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: from, to: to) else { throw CocoaError(.featureUnsupported) }
        input.installTap(onBus: 0, bufferSize: 4096, format: from, block: Self.tap(converter, to) { [weak self] s in self?.heard(s) })
        engine.prepare()
        try engine.start()
    }

    private static func tap(_ converter: AVAudioConverter, _ to: AVAudioFormat, _ out: @escaping @Sendable ([Float]) -> Void) -> AVAudioNodeTapBlock {
        { buffer, _ in
            let size = AVAudioFrameCount(Double(buffer.frameLength) * to.sampleRate / buffer.format.sampleRate) + 32
            guard let b = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: size) else { return }
            var given = false
            converter.convert(to: b, error: nil) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true; status.pointee = .haveData; return buffer
            }
            if let p = b.floatChannelData?[0], b.frameLength > 0 { out(Array(UnsafeBufferPointer(start: p, count: Int(b.frameLength)))) }
        }
    }

    private func heard(_ s: [Float]) {
        queue.async { [self] in if !muted { phrases.feed(s).forEach { onEvent?($0) } } }
    }

    /// Hay alguien a mitad de una frase.
    var talking: Bool { queue.sync { phrases.talking } }

    /// Mientras Narval habla, no se escucha a si mismo.
    func mute(_ on: Bool) {
        queue.async { [self] in
            if on, let e = phrases.finish() { onEvent?(e) }
            if on { phrases = Phrases() }
            muted = on
        }
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0); engine.stop()
        queue.async { [self] in if let e = phrases.finish() { onEvent?(e) }; onEvent = nil }
    }

    static func write(_ s: [Float]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "frase-\(UUID().uuidString).wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(Phrases.rate), channels: 1)!
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(s.count))!
        b.frameLength = b.frameCapacity
        s.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: s.count) }
        try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Phrases.rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16]).write(from: b)
        return url
    }
}
