import AVFoundation
import RingCore
import SwiftUI

struct NoteDetail: View {
    let id: UUID
    let delete: () -> Void
    @EnvironmentObject private var model: AppModel
    @StateObject private var player = Player()
    @State private var editing = false

    var body: some View {
        if let note = model.notes.first(where: { $0.id == id }) { content(note) }
        else { ContentUnavailableView("Note deleted", systemImage: "trash") }
    }

    private func content(_ note: Note) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(note.displayTitle).font(.title.bold())
                    Text(note.recordedAt, format: .dateTime.weekday(.wide).day().month(.wide).hour().minute())
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if let s = note.summary, !s.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Summary", systemImage: "sparkles").font(.caption.bold()).foregroundStyle(.secondary)
                        Text(s).font(.body)
                    }
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
                }
                if note.isQuestion == true { answer(note) }
                else if let t = note.text, !t.isEmpty {
                    ForEach(Array(paragraphs(t).enumerated()), id: \.offset) { _, p in
                        Text(p).font(.system(.title3, design: .serif)).lineSpacing(7).textSelection(.enabled)
                    }
                } else {
                    Text(note.isSilent ? String(localized: "No speech was detected in this recording.") : note.lastError ?? String(localized: "Transcribing…")).foregroundStyle(.secondary)
                    if note.lastError != nil || note.isSilent { Button("Transcribe again", systemImage: "arrow.clockwise") { Task { await model.retry(note) } } }
                }
                if note.isQuestion != true { delivery(note) }
            }
            .padding(.horizontal, 22).padding(.vertical, 12)
            .frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if let t = note.text, !t.isEmpty {
                if note.isQuestion != true { ToolbarItem(placement: .topBarTrailing) { Button("Edit", systemImage: "pencil") { editing = true } } }
                ToolbarItem(placement: .topBarTrailing) { ShareLink(item: t) }
                ToolbarItem(placement: .topBarTrailing) { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = t } }
            }
            ToolbarItem(placement: .topBarTrailing) { Button("Delete", systemImage: "trash", role: .destructive, action: delete) }
        }
        .safeAreaInset(edge: .bottom) { PlayerBar(player: player) }
        .sheet(isPresented: $editing) { NoteEditor(note: note, player: player) }
        .task { do { try player.load(model.outbox.audioURL(id)) } catch { model.error = error.localizedDescription } }
        .onAppear { RingLog.add("detalle visible") }
        .onDisappear { player.stop(); RingLog.add("detalle cerrado") }
    }

    @ViewBuilder private func answer(_ note: Note) -> some View {
        Text(note.answer ?? String(localized: "Looking through your notes…")).font(.system(.title3, design: .serif)).lineSpacing(7).textSelection(.enabled)
        let sources = (note.sources ?? []).compactMap { id in model.notes.first { $0.id == id } }
        if !sources.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("From your notes").font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(sources) { s in NavigationLink(value: s.id) { Label(s.displayTitle, systemImage: "waveform").multilineTextAlignment(.leading) } }
            }
        }
    }

    @ViewBuilder private func delivery(_ note: Note) -> some View {
        if note.text?.isEmpty == false {
            let bots = Destination.allCases.filter { $0.webhook != nil || note.deliveredTo.contains($0) }
            VStack(alignment: .leading, spacing: 12) {
                if bots.isEmpty { Label("Saved on this iPhone only", systemImage: "iphone") }
                ForEach(bots) { d in
                    if note.deliveredTo.contains(d) { Label("Sent to \(d.name)", systemImage: "paperplane.fill") }
                    else {
                        HStack {
                            Label("Not sent to \(d.name)", systemImage: "paperplane")
                            Spacer()
                            Button(note.lastError == nil ? String(localized: "Send") : String(localized: "Try again")) { Task { await model.send(note, to: d) } }
                        }
                    }
                }
                if let e = note.lastError { Label(e, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red) }
            }
            .font(.footnote).foregroundStyle(.secondary).padding(.top, 8)
        }
    }

    /// El dictado llega como un bloque: se parte cada tres frases para leerlo comodo.
    private func paragraphs(_ t: String) -> [String] {
        guard t.count > 280 else { return [t] }
        var sentences: [String] = []
        t.enumerateSubstrings(in: t.startIndex..., options: .bySentences) { s, _, _, _ in if let s { sentences.append(s) } }
        return stride(from: 0, to: sentences.count, by: 3).map {
            sentences[$0..<min($0 + 3, sentences.count)].joined().trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

/// Corregir la transcripcion, con el audio a mano para comprobar lo que se dijo.
private struct NoteEditor: View {
    let note: Note
    @ObservedObject var player: Player
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var asking = false
    @FocusState private var focused: Bool

    init(note: Note, player: Player) { self.note = note; self.player = player; _text = State(initialValue: note.text ?? "") }

    private var clean: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var changed: Bool { !clean.isEmpty && clean != note.text }
    /// Bots que tienen el texto anterior y siguen conectados.
    private var bots: [Destination] { note.deliveredTo.filter { $0.webhook != nil } }

    var body: some View {
        NavigationStack {
            TextEditor(text: $text).font(.system(.title3, design: .serif)).lineSpacing(5).focused($focused)
                .padding(.horizontal, 16)
                .safeAreaInset(edge: .bottom) { PlayerBar(player: player) }
                .navigationTitle("Edit note").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { if bots.isEmpty { save([]) } else { focused = false; asking = true } }.disabled(!changed)
                            .confirmationDialog("Send the corrected note again?", isPresented: $asking, titleVisibility: .visible) {
                                Button("Save and send again") { save(bots) }
                                Button("Save only") { save([]) }
                            } message: { Text("\(bots.map(\.name).formatted(.list(type: .and))) already has the previous text.") }
                    }
                }
        }
        .interactiveDismissDisabled(changed)
        .onAppear { focused = true }
    }

    private func save(_ to: [Destination]) {
        let new = clean
        Task { await model.correct(note, new, resendTo: to) }
        dismiss()
    }
}

@MainActor
final class Player: ObservableObject {
    @Published var time: TimeInterval = 0
    @Published private(set) var playing = false
    @Published private(set) var duration: TimeInterval = 0
    @Published var rate: Float = 1 { didSet { audio?.rate = rate } }
    private var audio: AVAudioPlayer?
    private var timer: Timer?

    func load(_ url: URL) throws {
        guard audio == nil else { return }
        let a = try AVAudioPlayer(contentsOf: url)
        a.enableRate = true; a.prepareToPlay()
        audio = a; duration = a.duration
    }

    func toggle() {
        guard let audio else { return }
        if playing { audio.pause(); end(); return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        audio.rate = rate
        playing = audio.play()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let a = self.audio else { return }
                if a.isPlaying { self.time = a.currentTime } else { self.time = 0; self.end() }
            }
        }
    }

    func seek(_ t: TimeInterval) { audio?.currentTime = t; time = t }
    func stop() { audio?.stop(); end() }
    private func end() { playing = false; timer?.invalidate(); timer = nil }
}

private struct PlayerBar: View {
    @ObservedObject var player: Player

    var body: some View {
        HStack(spacing: 14) {
            Button(player.playing ? "Pause" : "Play", systemImage: player.playing ? "pause.fill" : "play.fill") { player.toggle() }
                .labelStyle(.iconOnly).font(.title2).frame(width: 44, height: 44).contentTransition(.symbolEffect(.replace))
            Slider(value: .init(get: { player.time }, set: { player.seek($0) }), in: 0...max(player.duration, 0.1))
                .accessibilityLabel("Position")
            Text(Duration.seconds((player.duration - player.time).rounded()), format: .time(pattern: .minuteSecond))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Button(player.rate == 1 ? "1×" : player.rate == 1.5 ? "1.5×" : "2×") { player.rate = player.rate == 1 ? 1.5 : player.rate == 1.5 ? 2 : 1 }
                .font(.subheadline.bold().monospacedDigit()).frame(minWidth: 44, minHeight: 44).accessibilityLabel("Speed")
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
        .background(.regularMaterial, in: .capsule).padding(.horizontal, 16).padding(.bottom, 4)
    }
}
