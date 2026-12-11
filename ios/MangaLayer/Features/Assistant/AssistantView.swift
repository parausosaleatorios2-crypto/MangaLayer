import SwiftUI

/// Natural-language controller: instruction -> reviewable plan -> execution on the backend.
struct AssistantView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: EditorModel
    @State private var text = ""
    @State private var plan: ServerPlan?
    @State private var loading = false
    @State private var error: String?
    @State private var confirm = false
    @FocusState private var focused: Bool

    private let examples = [
        "Separe os olhos do personagem",
        "Remova os dois olhos e reconstrua o rosto",
        "Separe cada mecha de cabelo individualmente",
        "Extraia a mão esquerda, incluindo os dedos",
        "Separe a espada da mão",
        "Separate the character's arms and legs",
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .bottom, spacing: 10) {
                        TextField("Diga o que fazer (português ou inglês)…", text: $text, axis: .vertical)
                            .lineLimit(1...4)
                            .focused($focused)
                            .padding(14)
                            .background(ML.Palette.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        Button { makePlan() } label: {
                            Image(systemName: loading ? "hourglass" : "arrow.up.circle.fill").font(.system(size: 34))
                                .foregroundStyle(text.isEmpty ? AnyShapeStyle(ML.Palette.textFaint) : AnyShapeStyle(ML.accentGradient))
                                .symbolEffect(.pulse, isActive: loading)
                        }
                        .buttonStyle(PressableStyle())
                        .disabled(text.isEmpty || loading)
                    }
                    FlowLayout(spacing: 8) {
                        ForEach(examples, id: \.self) { e in Chip(text: e) { text = e } }
                    }
                    if let error { Text(error).font(ML.Typo.caption).foregroundStyle(ML.Palette.danger) }
                    if let plan { planCard(plan).transition(.move(edge: .bottom).combined(with: .opacity)) }
                }
                .padding(ML.Metric.pad)
                .animation(ML.spring, value: plan?.instruction)
            }
            .mlScreen()
            .navigationTitle("Assistente de IA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
            .overlay {
                if confirm {
                    ConfirmCard(title: "Executar o plano?", message: "O original é preservado. As camadas atuais podem ser restauradas com Desfazer.",
                                confirmTitle: "Executar", onConfirm: { confirm = false; execute() }, onCancel: { confirm = false })
                }
            }
        }
    }

    private func planCard(_ p: ServerPlan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Plano de execução", subtitle: "Revise antes de aplicar")
            ForEach(Array(p.steps.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(i + 1)").font(ML.Typo.mono).frame(width: 22, height: 22)
                        .background(Circle().fill(s.destructive ? ML.Palette.warning.opacity(0.2) : ML.Palette.accent.opacity(0.2)))
                    Text(s.description).font(ML.Typo.body)
                    Spacer()
                    if s.destructive { Image(systemName: "wand.and.stars").foregroundStyle(ML.Palette.signal) }
                }
            }
            ForEach(p.warnings, id: \.self) { w in
                Label(w, systemImage: "info.circle").font(ML.Typo.caption).foregroundStyle(ML.Palette.warning)
            }
            PrimaryButton(title: "Executar plano", icon: "play.fill", style: .signal) {
                if p.requires_confirmation { confirm = true } else { execute() }
            }
        }
        .mlCard()
    }

    private func makePlan() {
        guard app.effectiveMode == .server else {
            error = "O assistente usa o servidor de IA. Configure-o em Ajustes, ou use as ferramentas de toque e pincel no aparelho."
            return
        }
        focused = false
        loading = true
        error = nil
        Task {
            do { let p = try await APIClient.shared.plan(text); withAnimation(ML.spring) { plan = p } } catch { self.error = error.localizedDescription }
            loading = false
        }
    }

    private func execute() {
        model.runServer(operation: "instruct", params: ["text": text, "execute": true], replaceLayers: true, label: "Assistente: \(text)") { _ in
            app.show("Plano executado", .success)
        }
        dismiss()
    }
}
