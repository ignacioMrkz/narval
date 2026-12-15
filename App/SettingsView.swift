import RingCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("seal") private var seal = true
    @AppStorage("sealReady") private var sealReady = true
    @State private var url = Keychain.get("webhookURL") ?? ""
    @State private var secret = Keychain.get("webhookSecret") ?? ""

    @State private var testing = false
    @State private var result: String?

    private func test() async {
        guard let w = Webhook(url: url.trimmingCharacters(in: .whitespacesAndNewlines), secret: secret.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        testing = true; result = nil
        do { try await AppModel.post(Webhook.test(), to: w); result = "Recibida por Grok Bot. Pulsa Guardar." }
        catch { result = error.localizedDescription }
        testing = false
    }

    private var valid: Bool { url.isEmpty || Webhook(url: url.trimmingCharacters(in: .whitespacesAndNewlines), secret: nil) != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Foca en la Dynamic Island", isOn: $seal)
                    if seal { Toggle("Con el iPhone bloqueado", isOn: $sealReady); Button("Probar la foca") { model.island.preview() } }
                } footer: { Text("Solo aparece mientras hablas al anillo y mientras llega la nota. Para probarla, toca el botón y sal al inicio: dura 20 segundos.\n\nCon el iPhone bloqueado, iOS obliga a dejar una tarjeta pequeña en la pantalla. Si lo apagas, desaparece, pero la foca solo saldrá si empiezas a grabar con Narval abierta.\n\niOS la desactiva a las 8 horas. Abre Narval para volver a activarla.") }
                Section {
                    TextField("https://…", text: $url).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Clave", text: $secret)
                    Button { Task { await test() } } label: {
                        HStack { Text("Enviar prueba"); Spacer(); if testing { ProgressView() } }
                    }
                    .disabled(testing || url.isEmpty || !valid)
                    if let result { Text(result).font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("Conectar con Grok Bot") } footer: {
                    Text(valid ? "Pega la URL y la clave del webhook de tu rutina. Desde entonces, cada nota nueva se envía sola. Va solo el texto: el audio se queda en el iPhone." : "La dirección tiene que empezar por https://")
                        .foregroundStyle(valid ? Color.secondary : .red)
                }
                Section {} footer: {
                    VStack(spacing: 4) {
                        Text("Narval · by Nacho Márquez").font(.footnote.weight(.semibold))
                        Link("ignacio@ruralhackers.com", destination: URL(string: "mailto:ignacio@ruralhackers.com")!).font(.footnote)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .onChange(of: seal) { model.island.appActive() }
            .onChange(of: sealReady) { model.island.appActive() }
            .navigationTitle("Ajustes").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        let clean = url.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !clean.isEmpty, clean != Keychain.get("webhookURL") { UserDefaults.standard.set(Date(), forKey: "webhookSince") }
                        Keychain.set("webhookURL", url.trimmingCharacters(in: .whitespacesAndNewlines))
                        Keychain.set("webhookSecret", secret.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                        Task { await model.process() }
                    }.disabled(!valid)
                }
            }
        }
    }
}
