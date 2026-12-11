import SwiftUI

/// Loads the project and hosts the editor.
struct EditorContainer: View {
    @Environment(AppState.self) private var app
    let record: ProjectRecord
    @State private var model: EditorModel?

    var body: some View {
        Group {
            if let model {
                EditorView(model: model)
            } else {
                VStack(spacing: 16) {
                    ProgressView().tint(ML.Palette.signal)
                    Text("Abrindo projeto…").font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .mlScreen()
            }
        }
        .task {
            let store = app.store
            let rec = record
            let orig = await Task.detached { store.original(rec.id) }.value
            if let orig { model = EditorModel(project: rec, original: orig, store: store) } else { app.openProject = nil }
        }
    }
}

enum EditorSheet: String, Identifiable {
    case analysis, reconstruction, assistant, export, status
    var id: String { rawValue }
}

struct EditorView: View {
    @Environment(AppState.self) private var app
    @Bindable var model: EditorModel
    @State private var sheet: EditorSheet?
    @State private var showLayers = true
    @State private var extractName = ""
    @State private var askExtract = false
    @State private var reconstructBehind = true

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ZStack(alignment: .bottom) {
                CanvasView(model: model)
                if model.busy { ProcessingOverlay(model: model).transition(.opacity.combined(with: .scale(scale: 0.95))) }
                if !model.selection.isEmpty && !model.busy { selectionBar.transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .animation(ML.spring, value: model.busy)
            .animation(ML.spring, value: model.selection.isEmpty)
            ToolStrip(model: model)
            if showLayers {
                LayerPanel(model: model)
                    .frame(height: 250)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .mlScreen()
        .sheet(item: $sheet) { s in
            Group {
                switch s {
                case .analysis: AnalysisView(model: model)
                case .reconstruction: ReconstructionView(model: model)
                case .assistant: AssistantView(model: model)
                case .export: ExportView(model: model)
                case .status: NavigationStack { ModelStatusView() }
                }
            }
            .environment(app)
            .presentationDetents([.medium, .large])
            .presentationBackground(ML.Palette.graphite)
        }
        .alert("Extrair seleção", isPresented: $askExtract) {
            TextField("Nome da camada", text: $extractName)
            Button("Extrair e reconstruir o fundo") { extract(reconstruct: true) }
            Button("Só extrair") { extract(reconstruct: false) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("A nova camada mantém as coordenadas originais.")
        }
        .onChange(of: model.lastError) { _, e in if let e { app.show(e, .error) } }
        .onAppear { if model.layers.count <= 1 { sheet = .analysis } }
    }

    private func extract(reconstruct: Bool) {
        let name = extractName.isEmpty ? "Seleção \(model.layers.count)" : extractName
        model.extractSelection(name: name, category: .other, reconstructBehind: reconstruct)
        app.show("Camada “\(name)” criada", .success)
        extractName = ""
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            IconButton(icon: "xmark", a11y: "Fechar editor") {
                model.save()
                app.store.reload()
                app.openProject = nil
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.project.name).font(ML.Typo.headline).lineLimit(1).minimumScaleFactor(0.8)
                Text("\(model.layers.count) camadas • \(model.width)×\(model.height)").font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .layoutPriority(1)
            Spacer(minLength: 4)
            IconButton(icon: "arrow.uturn.backward", a11y: "Desfazer") { model.undo() }.disabled(!model.canUndo).opacity(model.canUndo ? 1 : 0.4)
            IconButton(icon: "arrow.uturn.forward", a11y: "Refazer") { model.redo() }.disabled(!model.canRedo).opacity(model.canRedo ? 1 : 0.4)
            Menu {
                Button { sheet = .analysis } label: { Label("Analisar e decompor", systemImage: "sparkles") }
                Button { sheet = .assistant } label: { Label("Assistente de IA", systemImage: "text.bubble") }
                Button { sheet = .reconstruction } label: { Label("Redesenhar / reconstruir", systemImage: "wand.and.stars") }
                Button { sheet = .status } label: { Label("Status dos modelos", systemImage: "cpu") }
                Divider()
                Button { withAnimation(ML.spring) { showLayers.toggle() } } label: { Label(showLayers ? "Ocultar camadas" : "Mostrar camadas", systemImage: "sidebar.squares.left") }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 40)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.04)))
            }
            Button { sheet = .export } label: {
                Image(systemName: "square.and.arrow.up").font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 40)
                    .background(ML.accentGradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Exportar")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(ML.Palette.graphite)
    }

    private var selectionBar: some View {
        VStack(spacing: 6) {
            Text("Seleção: \(model.selection.count) px").font(ML.Typo.mono).foregroundStyle(ML.Palette.textDim)
            HStack(spacing: 4) {
                IconButton(icon: "minus.circle", label: "Contrair") { model.adjustSelection(-1) }
                IconButton(icon: "plus.circle", label: "Expandir") { model.adjustSelection(1) }
                IconButton(icon: "wand.and.stars", label: "Redesenhar", tint: ML.Palette.signal) { sheet = .reconstruction }
                IconButton(icon: "square.on.square.dashed", label: "Extrair", active: true) { askExtract = true }
                IconButton(icon: "xmark.circle", label: "Limpar") { model.clearSelection() }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(10)
    }
}

struct ProcessingOverlay: View {
    @Bindable var model: EditorModel
    var body: some View {
        VStack(spacing: 14) {
            AIProgressRing(progress: model.progress, size: 96)
            Text(model.progressMessage).font(ML.Typo.headline).multilineTextAlignment(.center)
                .contentTransition(.opacity).animation(ML.snappy, value: model.progressMessage)
            Button("Cancelar") { model.cancelJob() }.font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.35))
    }
}

struct ToolStrip: View {
    @Bindable var model: EditorModel
    var body: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(EditorTool.allCases) { t in
                        IconButton(icon: t.icon, label: t.title, active: model.tool == t) { withAnimation(ML.snappy) { model.tool = t } }
                    }
                    Divider().frame(height: 36)
                    Menu {
                        ForEach(ViewMode.allCases) { v in Button(v.title) { withAnimation(ML.snappy) { model.viewMode = v } } }
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "eye.square").font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 40)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.04)))
                            Text(model.viewMode.title).font(.system(size: 10, weight: .medium)).foregroundStyle(ML.Palette.textDim)
                        }
                    }
                    IconButton(icon: "rectangle.split.2x1", label: "Comparar", active: model.comparing, tint: ML.Palette.signal) {
                        withAnimation(ML.spring) { model.comparing.toggle() }
                    }
                    IconButton(icon: "scope", label: "Isolar", active: model.isolate) { withAnimation(ML.snappy) { model.isolate.toggle() } }
                }
                .padding(.horizontal, 12)
            }
            if model.tool == .brush || model.tool == .eraser {
                HStack {
                    Image(systemName: "circle.fill").font(.system(size: 6))
                    Slider(value: $model.brushRadius, in: 2...60)
                    Image(systemName: "circle.fill").font(.system(size: 16))
                }
                .padding(.horizontal, 20).foregroundStyle(ML.Palette.textDim)
                .transition(.opacity)
            } else if model.tool == .tap {
                HStack {
                    Text("Tolerância").font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
                    Slider(value: $model.tolerance, in: 6...90)
                    Text("\(Int(model.tolerance))").font(ML.Typo.mono).frame(width: 28)
                }
                .padding(.horizontal, 20)
                .transition(.opacity)
            }
        }
        .padding(.vertical, 8)
        .background(ML.Palette.graphite)
        .animation(ML.snappy, value: model.tool)
    }
}
