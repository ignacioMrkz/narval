import RingCore
import SwiftUI

struct NotesView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var ring: RingClient
    @State private var path: [UUID] = []
    @State private var query = ""
    /// Desaparece al cerrarlo o al hacer la primera pregunta.
    @AppStorage("askTipDone") private var askTipDone = false
    @State private var editMode = EditMode.inactive
    @State private var selected = Set<UUID>()
    @State private var sheet: Sheet?
    @State private var undo: [UUID] = []
    @ObservedObject private var interpreter = Interpreter.shared

    private enum Sheet: String, Identifiable { case settings, trash; var id: String { rawValue } }
    private var editing: Bool { editMode == .active }
    private var shown: [Note] {
        query.isEmpty ? model.notes : model.notes.filter { "\($0.title ?? "") \($0.text ?? "")".localizedStandardContains(query) }
    }
    private var groups: [(day: Date, notes: [Note])] {
        Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.recordedAt) }
            .map { ($0.key, $0.value) }.sorted { $0.0 > $1.0 }
    }

    var body: some View {
        NavigationStack(path: $path) {
            // Dos listas: con seleccion multiple activa, la lista se queda el toque y no abre la nota.
            Group {
                if editing {
                    List(selection: $selected) {
                        ForEach(groups, id: \.day) { group in
                            Section(dayTitle(group.day)) { ForEach(group.notes) { NoteRow(note: $0) } }
                        }
                    }
                    .environment(\.editMode, $editMode)
                } else { browseList }
            }
            .overlay {
                if !query.isEmpty && shown.isEmpty { ContentUnavailableView.search(text: query) }
                else if model.notes.isEmpty {
                    EmptyNotes(hold: ring.holdToTalk)
                        .allowsHitTesting(false)
                }
            }
            .navigationTitle(editing ? (selected.isEmpty ? "Select" : "\(selected.count) selected") : "Notes")
            .navigationBarTitleDisplayMode(editing ? .inline : .automatic)
            .navigationDestination(for: UUID.self) { id in NoteDetail(id: id) { bin([id]) } }
            .searchable(text: $query, prompt: "Search")
            .refreshable { ring.syncNow(); await model.process() }
            .toolbar { toolbar }
            .toolbar(editing ? .hidden : .automatic, for: .tabBar)
            .fullScreenCover(isPresented: .init(get: { interpreter.until != nil }, set: { if !$0 { interpreter.stop() } })) { InterpreterView() }
            .sheet(item: $sheet) { s in if s == .settings { SettingsView() } else { TrashView() } }
            .safeAreaInset(edge: .bottom) { if !undo.isEmpty { undoBar } }
            .animation(.snappy, value: undo)
        }
        .onChange(of: path) { _, p in RingLog.add("notas: abiertas \(p.count)") }
        .onReceive(NotificationCenter.default.publisher(for: .demo)) { n in
            path = n.object as? String == "nota" ? model.notes.prefix(1).map(\.id) : []
            editMode = n.object as? String == "seleccionar" ? .active : .inactive
            if editing { selected = Set(model.notes.prefix(2).map(\.id)) }
        }
    }

    private var browseList: some View {
        List {
            if query.isEmpty { Section { RingCard() } }
            if query.isEmpty, !askTipDone, ring.holdToTalk, !model.notes.isEmpty {
                Section {
                    HStack {
                        Label("Hold the ring and ask: “Hey Narval, what did I say today?”", systemImage: "sparkles").font(.subheadline)
                        Spacer()
                        Button("Close", systemImage: "xmark") { withAnimation { askTipDone = true } }.labelStyle(.iconOnly).font(.caption.bold()).foregroundStyle(.secondary).buttonStyle(.borderless)
                    }
                }
            }
            ForEach(groups, id: \.day) { group in
                Section(dayTitle(group.day)) {
                    ForEach(group.notes) { note in
                        NavigationLink(value: note.id) { NoteRow(note: note, failed: model.failed.contains { $0.id == note.id }, sending: model.sending.contains(note.id), resend: { Task { await model.resend([note.id]) } },
                                                                        long: note.awaitsDecision(model.active) ? .init(send: { Task { await model.sendLong(note) } }, delete: { bin([note.id]) }) : nil) }
                            .swipeActions(edge: .trailing) {
                                Button("Delete", systemImage: "trash", role: .destructive) { bin([note.id]) }
                            }
                            .contextMenu {
                                if let t = note.text, !t.isEmpty {
                                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = t }
                                    ShareLink(item: t)
                                }
                                Button("Delete", systemImage: "trash", role: .destructive) { bin([note.id]) }
                            }
                    }
                }
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if editing {
            ToolbarItem(placement: .topBarLeading) {
                let all = Set(shown.map(\.id))
                Button(selected == all ? "None" : "All") { selected = selected == all ? [] : all }
            }
            ToolbarItem(placement: .topBarTrailing) { Button("Done") { stopEditing() }.bold() }
            ToolbarItem(placement: .bottomBar) {
                Button("Delete", systemImage: "trash", role: .destructive) { let ids = Array(selected); stopEditing(); bin(ids) }
                    .labelStyle(.titleAndIcon).tint(.red).disabled(selected.isEmpty)
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Select") { selected = []; withAnimation { editMode = .active } }.disabled(model.notes.isEmpty)
            }
            if Interpreter.supported {
                ToolbarItem(placement: .topBarTrailing) { Button("Chinese mode", systemImage: "character.bubble") { interpreter.start() } }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    Button("Deleted", systemImage: "trash") { sheet = .trash }
                    Button("Settings", systemImage: "gearshape") { sheet = .settings }
                }
            }
        }
    }

    private var undoBar: some View {
        HStack {
            Text(undo.count == 1 ? "Note deleted" : "\(undo.count) notes deleted")
            Spacer()
            Button("Undo") { let ids = undo; undo = []; Task { await model.restore(ids) } }.bold()
        }
        .font(.subheadline).padding(.horizontal, 18).padding(.vertical, 14)
        .background(.regularMaterial, in: .capsule).padding(.horizontal).padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .task(id: undo) { try? await Task.sleep(for: .seconds(6)); if !Task.isCancelled { undo = [] } }
    }

    private func stopEditing() { withAnimation { editMode = .inactive }; selected = [] }

    private func bin(_ ids: [UUID]) {
        path = []
        Task { await model.bin(ids); undo = ids }
    }

    private func dayTitle(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return String(localized: "Today") }
        if Calendar.current.isDateInYesterday(d) { return String(localized: "Yesterday") }
        return d.formatted(.dateTime.weekday(.wide).day().month(.wide)).capitalized(with: .current)
    }
}

struct NoteRow: View {
    let note: Note
    var failed = false, sending = false
    var resend: () -> Void = {}
    /// Solo en notas largas que esperan decision.
    var long: LongActions?
    struct LongActions { let send, delete: () -> Void }

    private var preview: String? {
        if note.isQuestion == true { return note.answer }
        if let s = note.summary, !s.isEmpty { return s }
        return note.text.flatMap { $0.isEmpty ? nil : $0 }
    }

    var body: some View {
        HStack(spacing: 8) {
            details.frame(maxWidth: .infinity, alignment: .leading)
            if sending { ProgressView().frame(width: 44, height: 44) }
            else if failed {
                // Como en WhatsApp: exclamacion roja, y al tocarla se envia otra vez.
                Button(action: resend) { Image(systemName: "exclamationmark.circle.fill").font(.title2).foregroundStyle(.red).frame(width: 44, height: 44).contentShape(.rect) }
                    .buttonStyle(.borderless).accessibilityLabel("Not sent. Send again")
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(note.displayTitle).font(.headline).lineLimit(2)
                .foregroundStyle(note.isSilent ? .secondary : .primary)
            if let preview { Text(preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
            HStack(spacing: 5) {
                if note.isQuestion == true { Image(systemName: "sparkles").accessibilityLabel("Question") }
                Text(note.recordedAt, format: .dateTime.hour().minute())
                Text("·")
                Text(Duration.seconds(note.duration.rounded()), format: .time(pattern: .minuteSecond))
                if note.text == nil && !note.isSilent { Text(note.lastError == nil ? "· Transcribing…" : "· Not transcribed") }
                if failed { Text("· Not sent").foregroundStyle(.red) }
                else if note.status == .sent { Image(systemName: "paperplane.fill").accessibilityLabel("Sent") }
            }
            .font(.caption).foregroundStyle(.secondary)
            if let long, !sending {
                HStack(spacing: 8) {
                    Label("Long note", systemImage: "hourglass").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    Spacer()
                    Button("Send", action: long.send).buttonStyle(.borderedProminent)
                    Button("Delete", role: .destructive, action: long.delete).buttonStyle(.bordered)
                }
                .font(.subheadline).controlSize(.small).lineLimit(1).padding(.top, 4)
            }
        }
        .padding(.vertical, 3)
    }
}

struct TrashView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.trash) { note in
                        NoteRow(note: note)
                            .swipeActions(edge: .trailing) { Button("Delete", systemImage: "trash", role: .destructive) { Task { await model.erase([note.id]) } } }
                            .swipeActions(edge: .leading) { Button("Restore", systemImage: "arrow.uturn.backward") { Task { await model.restore([note.id]) } }.tint(.blue) }
                            .contextMenu { Button("Restore", systemImage: "arrow.uturn.backward") { Task { await model.restore([note.id]) } } }
                    }
                } footer: { if !model.trash.isEmpty { Text("They are erased after 30 days. Swipe right to restore a note.") } }
            }
            .overlay { if model.trash.isEmpty { ContentUnavailableView("No deleted notes", systemImage: "trash") } }
            .navigationTitle("Deleted").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) { Button("Empty", role: .destructive) { confirm = true }.disabled(model.trash.isEmpty) }
            }
            .confirmationDialog("Empty deleted notes?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Delete forever", role: .destructive) { Task { await model.erase(model.trash.map(\.id)) } }
            } message: { Text("This can't be undone.") }
        }
    }
}

/// Solo se lee: nada de tarjetas ni iconos de color, que parecen botones.
private struct EmptyNotes: View {
    let hold: Bool

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "waveform").font(.system(size: 38, weight: .light)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text("No notes yet").font(.title2.weight(.semibold)).padding(.top, 16).padding(.bottom, 32)
            VStack(spacing: 22) {
                if hold {
                    line("Hold the ring", "and speak to send a creative idea.")
                    line("Say “Hey Narval”", "first to ask your notes:\n“Hey Narval, what did I say today?”")
                    line("Tap 4 times", "to record a meeting, and 4 more to stop.")
                } else { line("Tap the ring 4 times", "speak, then tap 4 more times.") }
            }
        }
        .multilineTextAlignment(.center).padding(.horizontal, 32)
        .padding(.top, 96)  // centrado en el hueco que deja la tarjeta del anillo
    }

    private func line(_ gesture: LocalizedStringKey, _ result: LocalizedStringKey) -> some View {
        VStack(spacing: 4) {
            Text(gesture).font(.subheadline.weight(.semibold))
            Text(result).font(.subheadline).foregroundStyle(.secondary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
