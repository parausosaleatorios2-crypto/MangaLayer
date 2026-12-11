import SwiftUI

/// Redraw & reconstruction: strength, line preservation, regenerate, before/after.
struct ReconstructionView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: EditorModel
    @State private var preserveLines = true
    @State private var before: UIImage?
    @State private var after: UIImage?
    @State private var split: CGFloat = 0.5

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if model.selection.isEmpty {
                        EmptyState(icon: "lasso.badge.sparkles", title: "Selecione uma área",
                                   message: "Use Toque IA, Pincel ou Laço no canvas para marcar o que deve ser redesenhado. Selecione uma camada para reconstruir dentro dela.")
                    } else {
                        Text(model.selected.map { "Camada: \($0.name)" } ?? "Imagem visível (cria uma nova camada)")
                            .font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
                        if let before, let after {
                            ZStack {
                                CheckerboardBackground()
                                Image(uiImage: after).resizable().scaledToFit()
                                Image(uiImage: before).resizable().scaledToFit()
                                    .mask(GeometryReader { g in Rectangle().frame(width: g.size.width * split) })
                            }
                            .frame(height: 260)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(alignment: .bottom) {
                                Slider(value: $split, in: 0...1).padding(10).background(.ultraThinMaterial, in: Capsule()).padding(10)
                            }
                            HStack { Text("Antes").font(ML.Typo.caption); Spacer(); Text("Depois").font(ML.Typo.caption) }
                                .foregroundStyle(ML.Palette.textDim)
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Força da reconstrução").font(ML.Typo.body)
                                Spacer()
                                Text("\(Int(model.strength * 100))%").font(ML.Typo.mono)
                            }
                            Slider(value: $model.strength, in: 0...1)
                            Toggle("Continuar o lineart através da área", isOn: $preserveLines)
                            Text("Variação \(model.variant + 1)").font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
                        }
                        .mlCard()

                        HStack(spacing: 12) {
                            PrimaryButton(title: "Prévia", icon: "eye", style: .quiet) { preview() }
                            PrimaryButton(title: "Regenerar", icon: "arrow.triangle.2.circlepath", style: .quiet) {
                                model.variant += 1
                                preview()
                            }
                        }
                        PrimaryButton(title: app.effectiveMode == .server ? "Reconstruir com IA" : "Aplicar reconstrução", icon: "wand.and.stars", style: .signal) { apply() }
                    }
                }
                .padding(ML.Metric.pad)
            }
            .mlScreen()
            .navigationTitle("Redesenhar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
            .task { if !model.selection.isEmpty { preview() } }
        }
    }

    private func source() -> RGBAImage { model.selected?.image ?? model.renderComposite().flattened() }

    private func preview() {
        let src = source(), sel = model.selection, s = Float(model.strength), v = model.variant, pl = preserveLines
        let ctx: Mask? = model.selected.map { Mask(alphaOf: $0.image).subtracting(sel) }
        let crop = sel.adjusted(40)
        Task {
            let (a, b) = await Task.detached { () -> (UIImage?, UIImage?) in
                let out = LocalEngine.reconstruct(src, hole: sel, context: ctx, strength: s, preserveLines: pl, variant: v)
                let r = RGBAImage.cutout(src, mask: crop).bounds()
                return (src.crop(r).uiImage(), out.crop(r).uiImage())
            }.value
            withAnimation(ML.spring) { before = a; after = b }
        }
    }

    private func apply() {
        if app.effectiveMode == .server, let mask = model.selectionMaskPNGBase64() {
            var params: [String: Any] = ["mask": mask, "strength": model.strength, "seed": model.variant, "preserve_lines": preserveLines]
            if let s = model.selected, let png = s.image.pngData() { params["image"] = png.base64EncodedString() }
            let target = model.selected?.id
            model.runServer(operation: "reconstruct", params: params, replaceLayers: false, label: "Reconstrução por IA") { job in
                guard let url = job.result?["result_url"]?.string, let pid = model.project.serverProjectID else { return }
                Task { @MainActor in
                    guard let data = try? await APIClient.shared.file(project: pid, path: url), let img = RGBAImage(pngData: data) else { return }
                    model.checkpoint("Reconstrução por IA")
                    if let target {
                        model.update(target) { $0.image = img; $0.reconstruction = .reconstructed }
                    } else {
                        model.layers.append(LayerItem(name: "Reconstrução (IA)", category: .background, image: img,
                                                      z: (model.layers.map(\.z).max() ?? 0) + 10, reconstruction: .reconstructed, group: "Reconstruções"))
                    }
                    model.clearSelection()
                    model.save()
                    app.show("Área reconstruída", .success)
                }
            }
        } else {
            model.reconstructLocally()
            model.clearSelection()
            app.show("Área reconstruída", .success)
        }
        dismiss()
    }
}
