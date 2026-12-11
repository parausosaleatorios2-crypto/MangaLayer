import SwiftUI

/// AI analysis & decomposition: choose presets / detail, run on the GPU server or on device.
struct AnalysisView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: EditorModel

    @State private var targets: Set<String> = ["all"]
    @State private var detailed = true
    @State private var reconstruct = true
    @State private var faceVariants = true
    @State private var hairStrands = false
    @State private var strength = 1.0
    @State private var parts: [PartSummary] = []
    @State private var analyzing = false

    struct PartSummary: Identifiable, Decodable {
        var id: String { key }
        let key: String, label: String, category: String, pixels: Int, confidence: Double
    }

    private let presetList: [(String, String, String)] = [
        ("all", "Tudo", "square.3.layers.3d"), ("face", "Rosto", "face.smiling"), ("eyes", "Olhos", "eye"),
        ("hair", "Cabelo", "comb"), ("body", "Corpo", "figure.stand"), ("arms", "Braços e mãos", "hand.raised"),
        ("clothing", "Roupas", "tshirt"), ("objects", "Objetos", "wand.and.rays"),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    modeBanner
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "O que separar", subtitle: "Escolha uma ou mais predefinições")
                        FlowLayout(spacing: 8) {
                            ForEach(presetList, id: \.0) { item in
                                Chip(text: item.1, icon: item.2, selected: targets.contains(item.0)) { toggle(item.0) }
                            }
                        }
                    }
                    .mlCard()

                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "Detalhamento")
                        Toggle("Separar íris, pupilas, brilhos e cílios", isOn: $detailed)
                        Toggle("Gerar variações do rosto (sem olhos, sem boca…)", isOn: $faceVariants)
                        Toggle("Separar mechas de cabelo individualmente", isOn: $hairStrands)
                        Toggle("Reconstruir áreas escondidas", isOn: $reconstruct)
                        if reconstruct {
                            HStack {
                                Text("Força").font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
                                Slider(value: $strength, in: 0...1)
                                Text("\(Int(strength * 100))%").font(ML.Typo.mono).frame(width: 40)
                            }
                        }
                    }
                    .font(ML.Typo.body)
                    .tint(ML.Palette.accent)
                    .mlCard()

                    if !parts.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionHeader(title: "Mapa semântico", subtitle: "\(parts.count) elementos reconhecidos")
                            ForEach(parts) { p in
                                HStack {
                                    Image(systemName: LayerCategory(server: p.category).icon).foregroundStyle(LayerCategory(server: p.category).tint)
                                    Text(p.label).font(ML.Typo.body)
                                    Spacer()
                                    Text("\(Int(p.confidence * 100))%").font(ML.Typo.mono).foregroundStyle(ML.Palette.textDim)
                                }
                                .transition(.move(edge: .leading).combined(with: .opacity))
                            }
                        }
                        .mlCard()
                    }

                    if app.effectiveMode == .server {
                        PrimaryButton(title: "Somente analisar", icon: "viewfinder", busy: analyzing, style: .quiet) { analyze() }
                    }
                    PrimaryButton(title: app.effectiveMode == .server ? "Decompor com IA" : "Separar no aparelho", icon: "sparkles", style: .signal) { run() }
                }
                .padding(ML.Metric.pad)
            }
            .mlScreen()
            .navigationTitle("Análise de IA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
        }
    }

    private var modeBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: app.effectiveMode == .server ? "server.rack" : "iphone").font(.title2).foregroundStyle(ML.signalGradient)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.effectiveMode.title).font(ML.Typo.headline)
                Text(app.effectiveMode.detail).font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
            }
        }
        .mlCard()
    }

    private func toggle(_ key: String) {
        if key == "all" { targets = ["all"]; return }
        targets.remove("all")
        if targets.contains(key) { targets.remove(key) } else { targets.insert(key) }
        if targets.isEmpty { targets = ["all"] }
    }

    private func run() {
        if app.effectiveMode == .device {
            model.runOnDeviceQuick()
            dismiss()
            return
        }
        let params: [String: Any] = [
            "targets": Array(targets), "detail": detailed ? "detailed" : "basic", "reconstruct": reconstruct,
            "strength": strength, "face_variants": faceVariants, "hair_strands": hairStrands,
        ]
        model.runServer(operation: "decompose", params: params, replaceLayers: true, label: "Decomposição por IA") { job in
            let n = job.result?["stats"]?["layer_count"]?.double.map { Int($0) } ?? model.layers.count
            app.show("\(n) camadas geradas", .success)
        }
        dismiss()
    }

    private func analyze() {
        analyzing = true
        model.runServer(operation: "analyze", params: [:], replaceLayers: false, label: "Análise") { job in
            analyzing = false
            if let list = job.result?["semantic"]?["parts"]?.decode([PartSummary].self) {
                withAnimation(ML.spring) { parts = list.filter { $0.category != "background" } }
            }
        }
    }
}

/// Simple wrapping layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, width: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > maxW && x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing
            rowH = max(rowH, s.height)
            width = max(width, x)
        }
        return CGSize(width: min(width, maxW), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX && x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}
