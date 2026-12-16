import RingCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("seal") private var seal = true
    @AppStorage("sealReady") private var sealReady = true
    @AppStorage("longNoteMinutes") private var longNoteMinutes = 10.0
    @State private var grok = BotDraft(.grok)
    @State private var maus = BotDraft(.mausbot)

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Foca en la Dynamic Island", isOn: $seal)
                    if seal { Toggle("Con el iPhone bloqueado", isOn: $sealReady); Button("Probar la foca") { model.island.preview() } }
                } footer: { Text("Solo aparece mientras hablas al anillo y mientras llega la nota. Para probarla, toca el botón y sal al inicio: dura 20 segundos.\n\nCon el iPhone bloqueado, iOS obliga a dejar una tarjeta pequeña en la pantalla. Si lo apagas, desaparece, pero la foca solo saldrá si empiezas a grabar con Narval abierta.\n\niOS la desactiva a las 8 horas. Abre Narval para volver a activarla.") }
                Section {
                    Toggle("Grok Bot", isOn: $grok.on)
                    Toggle("MausBot", isOn: $maus.on)
                } header: { Text("Enviar mis notas a") } footer: {
                    Text(grok.on || maus.on ? "Cada nota nueva se envía sola a los que enciendas. Va solo el texto: el audio se queda en el iPhone." : "Las notas se quedan solo en este iPhone.")
                }
                Section {
                    Stepper("Preguntar si pasa de \(Int(longNoteMinutes)) min", value: $longNoteMinutes, in: 1...30)
                } header: { Text("Notas largas") } footer: {
                    Text("Las notas más cortas se bajan solas. Las más largas (grabadas sin querer) se paran y te dejan elegir: descargar, dejarla en el anillo o borrar.") }
                if grok.on { BotSection(draft: $grok, help: "Pega la URL y la clave del webhook de tu rutina.") }
                if maus.on { BotSection(draft: $maus, help: "En MausBot: ajustes del bot → Avanzado → Acceso → Bot API. Enciéndela y pega aquí el comando entero: Narval saca la dirección y la clave.\n\nSi tu MausBot está en Tailscale, el iPhone también tiene que estar conectado.") }
                Section {} footer: {
                    VStack(spacing: 4) {
                        Text("Narval · by Nacho Márquez").font(.footnote.weight(.semibold))
                        Link("ignacio@ruralhackers.com", destination: URL(string: "mailto:ignacio@ruralhackers.com")!).font(.footnote)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .onChange(of: longNoteMinutes) { model.ring.setLongNoteMinutes(longNoteMinutes) }
            .onChange(of: seal) { model.island.appActive() }
            .onChange(of: sealReady) { model.island.appActive() }
            .navigationTitle("Ajustes").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        grok.save(); maus.save()
                        dismiss()
                        Task { await model.retryFailed() }
                    }.disabled(!grok.valid || !maus.valid)
                }
            }
        }
    }
}

struct BotDraft {
    let bot: Destination
    var on: Bool, url: String, secret: String
    init(_ d: Destination) { bot = d; on = d.isOn; url = Keychain.get(d.urlKey) ?? ""; secret = Keychain.get(d.secretKey) ?? "" }

    private func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    var webhook: Webhook? { Webhook(url: clean(url), secret: clean(secret), kind: bot) }
    var valid: Bool { !on || clean(url).isEmpty || webhook != nil }
    func save() { bot.save(on: on, url: clean(url), secret: clean(secret)) }
}

private struct BotSection: View {
    @Binding var draft: BotDraft
    let help: String
    @State private var testing = false
    @State private var result: String?

    var body: some View {
        Section {
            TextField(draft.bot == .mausbot ? "Comando o https://…" : "https://…", text: $draft.url)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .onChange(of: draft.url) { _, new in
                    if let c = Webhook.parse(command: new) { draft.url = c.url; draft.secret = c.secret }
                }
            SecureField("Clave", text: $draft.secret)
            Button { Task { await test() } } label: { HStack { Text("Enviar prueba"); Spacer(); if testing { ProgressView() } } }
                .disabled(testing || draft.webhook == nil)
            if let result { Text(result).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text(draft.bot.name) } footer: {
            Text(draft.valid ? help : "La dirección tiene que empezar por https://").foregroundStyle(draft.valid ? Color.secondary : .red)
        }
    }

    private func test() async {
        guard let w = draft.webhook else { return }
        testing = true; result = nil
        do {
            let reply = try await AppModel.post(Webhook.test(), to: w, wait: 40)
            if let reply { result = "MausBot ha contestado: «\(reply)»\nPulsa Guardar." }
            else { result = "Recibida por \(draft.bot.name). Mira su respuesta allí y pulsa Guardar." }
        } catch { result = error.localizedDescription }
        testing = false
    }
}
