import AVFoundation

public enum AudioError: Error { case format, decode(String) }

/// Decodifica el Opus del anillo (16 kHz mono, 20 ms) con el codec de Apple: sin librerias externas.
public enum RingAudio {
    public static func wav(from frames: [Data]) throws -> Data {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 16000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: 320, mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        guard !frames.isEmpty, let input = AVAudioFormat(streamDescription: &asbd),
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: input, to: output),
              let pcm = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 16000)
        else { throw AudioError.format }
        var next = 0, samples = Data()
        while true {
            var failure: NSError?
            let status = converter.convert(to: pcm, error: &failure) { _, state in
                guard next < frames.count else { state.pointee = .endOfStream; return nil }
                let f = frames[next]; next += 1
                let b = AVAudioCompressedBuffer(format: input, packetCapacity: 1, maximumPacketSize: f.count)
                f.copyBytes(to: b.data.assumingMemoryBound(to: UInt8.self), count: f.count)
                b.byteLength = UInt32(f.count); b.packetCount = 1
                b.packetDescriptions?.pointee = AudioStreamPacketDescription(
                    mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(f.count))
                state.pointee = .haveData
                return b
            }
            if let failure { throw AudioError.decode(failure.localizedDescription) }
            if pcm.frameLength > 0, let p = pcm.int16ChannelData {
                samples.append(Data(bytes: p[0], count: Int(pcm.frameLength) * 2))
            }
            if status == .endOfStream || status == .error || pcm.frameLength == 0 { break }
        }
        return header(samples.count) + samples
    }

    private static func header(_ n: Int) -> Data {
        var d = Data("RIFF".utf8)
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        u32(36 + n); d += Data("WAVEfmt ".utf8); u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        d += Data("data".utf8); u32(n)
        return d
    }
}
