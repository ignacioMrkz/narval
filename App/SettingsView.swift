import RingCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject fileprivate var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("seal") private var seal = true
    @AppStorage("sealReady") private var sealReady = true
    @AppStorage("answerAloud") private var answerAloud = true
    @State fileprivate var grok = BotDraft(.grok)
    @State fileprivate var maus = BotDraft(.mausbot)
    @State private var invalid = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Seal in the Dynamic Island", isOn: $seal)
                    if seal { Toggle("When the iPhone is locked", isOn: $sealReady); Button("Preview the seal") { model.island.preview() } }
                } footer: { Text("It only appears while you talk to the ring and while the note arrives. To preview it, tap the button and go to the Home Screen: it lasts 20 seconds.\n\nWhen the iPhone is locked, iOS requires a small card to stay on the screen. If you turn this off the card goes away, but the seal will only show if you start recording with Narval open.\n\niOS turns it off after 8 hours. Open Narval to turn it back on.") }
                Section {
                    Toggle("Grok Bot", isOn: $grok.on)
                    Toggle("MausBot", isOn: $maus.on)
                } header: { Text("Send my notes to") } footer: {
                    Text(grok.on || maus.on ? "Each new note is sent automatically to the bots you turn on. Notes longer than 5 minutes wait for you to send or delete them. Only the text is sent: the audio stays on your iPhone." : "Notes stay on this iPhone only.")
                }
                if grok.on { BotSection(draft: $grok, help: String(localized: "Paste the webhook URL and key from your routine.")) }
                if maus.on { BotSection(draft: $maus, help: String(localized: "In MausBot: bot settings → Advanced → Access → Bot API. Turn it on and paste the whole command here: Narval extracts the address and the key.\n\nIf your MausBot is on Tailscale, the iPhone must be connected to it too.")) }
                Section {
                    Toggle("Answer out loud", isOn: $answerAloud)
                } header: { Text("Ask your notes") } footer: { Text("Hold the ring and start with “Hey Narval”:\n“Hey Narval, what did I think about the trip?”\n\nIt searches your notes on this iPhone. Questions are never sent to your bots.") }
                BodySection(health: model.health)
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
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { if valid { dismiss() } else { invalid = true } }
                        .alert("The bot address is not valid", isPresented: $invalid) {
                            Button("Keep editing", role: .cancel) {}
                            Button("Discard change", role: .destructive) {
                                if !grok.valid { grok = BotDraft(.grok) }
                                if !maus.valid { maus = BotDraft(.mausbot) }
                                dismiss()
                            }
                        } message: { Text("The address must start with https://") }
                }
            }
            .interactiveDismissDisabled(!valid)
            .onDisappear(perform: saveBots)
        }
    }
}

private extension SettingsView {
    var valid: Bool { grok.valid && maus.valid }
    /// Los bots se guardan al salir, no letra a letra: a medias, una nota se enviaria a una direccion incompleta.
    func saveBots() {
        let edited = [grok, maus].filter { $0.valid && $0.changed }
        guard !edited.isEmpty else { return }
        edited.forEach { $0.save() }
        Task { await model.retryFailed() }
    }
}

private struct BodySection: View {
    @ObservedObject var health: HealthStore
    var body: some View {
        Section {
            Stepper("Height: \(health.profile.height) cm", value: $health.profile.height, in: 120...220)
            Stepper("Weight: \(health.profile.weight) kg", value: $health.profile.weight, in: 30...200)
        } footer: { Text("Used to work out distance and calories from your steps.") }
    }
}

struct BotDraft {
    let bot: Destination
    var on: Bool, url: String, secret: String
    init(_ d: Destination) { bot = d; on = d.isOn; url = Keychain.get(d.urlKey) ?? ""; secret = Keychain.get(d.secretKey) ?? "" }

    private func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    var webhook: Webhook? { Webhook(url: clean(url), secret: clean(secret), kind: bot) }
    var valid: Bool { !on || clean(url).isEmpty || webhook != nil }
    var changed: Bool { on != bot.isOn || clean(url) != Keychain.get(bot.urlKey) ?? "" || clean(secret) != Keychain.get(bot.secretKey) ?? "" }
    func save() { bot.save(on: on, url: clean(url), secret: clean(secret)) }
}

private struct BotSection: View {
    @Binding var draft: BotDraft
    let help: String
    @State private var testing = false
    @State private var result: String?

    var body: some View {
        Section {
            TextField(draft.bot == .mausbot ? "Command or https://…" : "https://…", text: $draft.url)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .onChange(of: draft.url) { _, new in
                    if let c = Webhook.parse(command: new) { draft.url = c.url; draft.secret = c.secret }
                }
            SecureField("Key", text: $draft.secret)
            Button { Task { await test() } } label: { HStack { Text("Send test"); Spacer(); if testing { ProgressView() } } }
                .disabled(testing || draft.webhook == nil)
            if let result { Text(result).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text(draft.bot.name) } footer: {
            Text(draft.valid ? help : String(localized: "The address must start with https://")).foregroundStyle(draft.valid ? Color.secondary : .red)
        }
    }

    private func test() async {
        guard let w = draft.webhook else { return }
        testing = true; result = nil
        do {
            let reply = try await AppModel.post(Webhook.test(), to: w, wait: 40)
            if let reply { result = String(localized: "MausBot replied: “\(reply)”") }
            else { result = String(localized: "Received by \(draft.bot.name). Check its reply there.") }
        } catch { result = error.localizedDescription }
        testing = false
    }
}
