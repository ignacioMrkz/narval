import RingCore
import SwiftUI

struct NotesView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var ring: RingClient
    @State private var path: [UUID] = []
    @State private var query = ""
    @State private var editMode = EditMode.inactive
    @State private var selected = Set<UUID>()
    @State private var sheet: Sheet?
    @State private var undo: [UUID] = []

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
                    ContentUnavailableView("Aún no hay notas", systemImage: "waveform",
                                           description: Text("Da 4 toques al anillo, habla y da otros 4 toques."))
                        .allowsHitTesting(false)
                }
            }
            .navigationTitle(editing ? (selected.isEmpty ? "Seleccionar" : "\(selected.count) seleccionadas") : "Notas")
            .navigationBarTitleDisplayMode(editing ? .inline : .automatic)
            .navigationDestination(for: UUID.self) { id in NoteDetail(id: id) { bin([id]) } }
            .searchable(text: $query, prompt: "Buscar")
            .refreshable { ring.syncNow(); await model.process() }
            .toolbar { toolbar }
            .toolbar(editing ? .hidden : .automatic, for: .tabBar)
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
            ForEach(groups, id: \.day) { group in
                Section(dayTitle(group.day)) {
                    ForEach(group.notes) { note in
                        NavigationLink(value: note.id) { NoteRow(note: note, failed: model.failed.contains { $0.id == note.id }, sending: model.sending.contains(note.id)) { Task { await model.resend([note.id]) } } }
                            .swipeActions(edge: .trailing) {
                                Button("Eliminar", systemImage: "trash", role: .destructive) { bin([note.id]) }
                            }
                            .contextMenu {
                                if let t = note.text, !t.isEmpty {
                                    Button("Copiar", systemImage: "doc.on.doc") { UIPasteboard.general.string = t }
                                    ShareLink(item: t)
                                }
                                Button("Eliminar", systemImage: "trash", role: .destructive) { bin([note.id]) }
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
                Button(selected == all ? "Ninguna" : "Todas") { selected = selected == all ? [] : all }
            }
            ToolbarItem(placement: .topBarTrailing) { Button("Listo") { stopEditing() }.bold() }
            ToolbarItem(placement: .bottomBar) {
                Button("Eliminar", systemImage: "trash", role: .destructive) { let ids = Array(selected); stopEditing(); bin(ids) }
                    .labelStyle(.titleAndIcon).tint(.red).disabled(selected.isEmpty)
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Seleccionar") { selected = []; withAnimation { editMode = .active } }.disabled(model.notes.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Más", systemImage: "ellipsis") {
                    Button("Eliminadas", systemImage: "trash") { sheet = .trash }
                    Button("Ajustes", systemImage: "gearshape") { sheet = .settings }
                }
            }
        }
    }

    private var undoBar: some View {
        HStack {
            Text(undo.count == 1 ? "Nota eliminada" : "\(undo.count) notas eliminadas")
            Spacer()
            Button("Deshacer") { let ids = undo; undo = []; Task { await model.restore(ids) } }.bold()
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
        if Calendar.current.isDateInToday(d) { return "Hoy" }
        if Calendar.current.isDateInYesterday(d) { return "Ayer" }
        return d.formatted(.dateTime.weekday(.wide).day().month(.wide)).capitalized(with: .current)
    }
}

struct NoteRow: View {
    let note: Note
    var failed = false, sending = false
    var resend: () -> Void = {}

    private var preview: String? {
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
                    .buttonStyle(.borderless).accessibilityLabel("No enviada. Enviar de nuevo")
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(note.displayTitle).font(.headline).lineLimit(2)
                .foregroundStyle(note.isSilent ? .secondary : .primary)
            if let preview { Text(preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
            HStack(spacing: 5) {
                Text(note.recordedAt, format: .dateTime.hour().minute())
                Text("·")
                Text(Duration.seconds(note.duration.rounded()), format: .time(pattern: .minuteSecond))
                if note.text == nil && !note.isSilent { Text(note.lastError == nil ? "· Transcribiendo…" : "· Sin transcribir") }
                if failed { Text("· No enviada").foregroundStyle(.red) }
                else if note.status == .sent { Image(systemName: "paperplane.fill").accessibilityLabel("Enviada") }
            }
            .font(.caption).foregroundStyle(.secondary)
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
                            .swipeActions(edge: .trailing) { Button("Eliminar", systemImage: "trash", role: .destructive) { Task { await model.erase([note.id]) } } }
                            .swipeActions(edge: .leading) { Button("Recuperar", systemImage: "arrow.uturn.backward") { Task { await model.restore([note.id]) } }.tint(.blue) }
                            .contextMenu { Button("Recuperar", systemImage: "arrow.uturn.backward") { Task { await model.restore([note.id]) } } }
                    }
                } footer: { if !model.trash.isEmpty { Text("Se borran solas a los 30 días. Desliza a la derecha para recuperar una nota.") } }
            }
            .overlay { if model.trash.isEmpty { ContentUnavailableView("No hay notas eliminadas", systemImage: "trash") } }
            .navigationTitle("Eliminadas").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Listo") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) { Button("Vaciar", role: .destructive) { confirm = true }.disabled(model.trash.isEmpty) }
            }
            .confirmationDialog("¿Vaciar las notas eliminadas?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Borrar para siempre", role: .destructive) { Task { await model.erase(model.trash.map(\.id)) } }
            } message: { Text("Esta acción no se puede deshacer.") }
        }
    }
}
