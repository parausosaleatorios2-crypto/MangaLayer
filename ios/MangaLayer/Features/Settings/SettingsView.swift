import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var app
    @State private var apiKey = Keychain.get("apiKey") ?? ""
    @State private var testing = false
    @State private var result: (ok: Bool, text: String)?

    var body: some View {
        @Bindable var app = app
        Form {
            Section {
                Picker("Modo", selection: $app.mode) {
                    ForEach(ProcessingMode.allCases) { Text($0.title).tag($0) }
                }
                Text(app.mode.detail).font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
            } header: { Text("Processamento") }

            Section {
                TextField("https://seu-servidor.exemplo.com", text: $app.serverURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Chave de acesso (API key)", text: $apiKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: apiKey) { _, v in Keychain.set(v, for: "apiKey") }
                Button {
                    test()
                } label: {
                    HStack {
                        Text("Testar conexão")
                        Spacer()
                        if testing { ProgressView() }
                        else if let result {
                            Image(systemName: result.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(result.ok ? ML.Palette.success : ML.Palette.danger)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                }
                if let result { Text(result.text).font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim) }
                NavigationLink("Status dos modelos") { ModelStatusView() }
            } header: { Text("Servidor de IA") } footer: {
                Text("A chave fica no Keychain do aparelho e nunca é incluída no app. Use HTTPS; http só funciona na rede local.")
            }

            Section {
                LabeledContent("Projetos", value: "\(app.store.projects.count)")
                Button("Rever a introdução") { app.onboarded = false }
            } header: { Text("Aplicativo") } footer: {
                Text("MangaLayer \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") • Suas artes ficam privadas no aparelho; só são enviadas ao seu servidor quando você usa o modo servidor.")
            }
        }
        .scrollContentBackground(.hidden)
        .mlScreen()
        .navigationTitle("Ajustes")
        .animation(ML.spring, value: result?.text)
    }

    private func test() {
        testing = true
        result = nil
        Task {
            do {
                _ = try await APIClient.shared.health()
                let caps = try await APIClient.shared.capabilities()
                result = (true, "Conectado • v\(caps.version) • segmentação: \(caps.providers.segmenter) • reconstrução: \(caps.providers.inpainter)")
                Haptics.success()
            } catch {
                result = (false, error.localizedDescription)
                Haptics.error()
            }
            testing = false
        }
    }
}

struct ModelStatusView: View {
    @State private var caps: Capabilities?
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        List {
            Section("No aparelho") {
                row("Seleção por toque", "Crescimento de região + lineart", ok: true)
                row("Recorte de personagem", "Apple Vision (iOS 17)", ok: true)
                row("Reconstrução", "Push-pull + paleta cel + contornos", ok: true)
                row("Exportação", "PSD em camadas, PNG, ZIP, JSON, sprite sheet", ok: true)
            }
            Section("Servidor de IA") {
                if loading {
                    HStack { ProgressView(); Text("Consultando…").foregroundStyle(ML.Palette.textDim) }
                } else if let caps {
                    row("Análise / decomposição", caps.providers.analyzer, ok: status("analyzer"))
                    row("Segmentação", caps.providers.segmenter, ok: status("segmenter"))
                    row("Reconstrução", caps.providers.inpainter, ok: status("inpainter"))
                    row("Detecção por texto", caps.providers.detector ?? "desativada", ok: caps.providers.detector != nil)
                    LabeledContent("Versão", value: caps.version)
                    LabeledContent("Upload máximo", value: "\(caps.limits["max_upload_mb"] ?? 0) MB")
                } else {
                    Text(error ?? "Servidor não configurado").font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .mlScreen()
        .navigationTitle("Status dos modelos")
        .task {
            do { caps = try await APIClient.shared.capabilities() } catch { self.error = error.localizedDescription }
            loading = false
        }
    }

    private func status(_ k: String) -> Bool { caps?.providers.status[k]?["ok"]?.bool ?? false }

    private func row(_ title: String, _ detail: String, ok: Bool) -> some View {
        HStack {
            Circle().fill(ok ? ML.Palette.success : ML.Palette.warning).frame(width: 8, height: 8)
            VStack(alignment: .leading) {
                Text(title).font(ML.Typo.body)
                Text(detail).font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
            }
        }
    }
}
