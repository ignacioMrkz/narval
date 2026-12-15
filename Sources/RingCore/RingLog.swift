import Foundation

/// Registro local para diagnosticar. Guarda ordenes y estados, nunca el audio.
@MainActor
public enum RingLog {
    public static let url = URL.applicationSupportDirectory.appending(path: "anillo.log")
    private static let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "dd HH:mm:ss.SSS"; return f }()

    public static func add(_ text: String) {
        let line = Data("\(stamp.string(from: Date())) \(text)\n".utf8)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 500_000 { try? FileManager.default.removeItem(at: url) }
        if let h = try? FileHandle(forWritingTo: url) { _ = try? h.seekToEnd(); try? h.write(contentsOf: line); try? h.close() }
        else {
            #if os(iOS)
            try? line.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
            #else
            try? line.write(to: url)
            #endif
        }
    }
}
