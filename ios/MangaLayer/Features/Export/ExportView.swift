import SwiftUI

struct ExportView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: EditorModel
    @State private var formats: Set<ExportFormat> = [.psd, .png, .manifest, .preview]
    @State private var asZip = true
    @State private var includeHidden = false
    @State private var working = false
    @State private var files: [URL] = []
    @State private var showShare = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "Formatos", subtitle: "Camadas em tamanho de canvas: posições preservadas")
                        ForEach(ExportFormat.allCases) { f in
                            Button {
                                withAnimation(ML.snappy) { if formats.contains(f) { formats.remove(f) } else { formats.insert(f) } }
                            } label: {
                                HStack {
                                    Image(systemName: f.icon).frame(width: 26).foregroundStyle(ML.Palette.signal)
                                    Text(f.title).font(ML.Typo.body)
                                    Spacer()
                                    Image(systemName: formats.contains(f) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(formats.contains(f) ? ML.Palette.accent : ML.Palette.textFaint)
                                        .contentTransition(.symbolEffect(.replace))
                                }
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(PressableStyle(scale: 0.98))
                        }
                    }
                    .mlCard()
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Empacotar tudo em um ZIP", isOn: $asZip)
                        Toggle("Incluir camadas ocultas (variações)", isOn: $includeHidden)
                    }
                    .tint(ML.Palette.accent)
                    .mlCard()
                    if let error { Text(error).font(ML.Typo.caption).foregroundStyle(ML.Palette.danger) }
                    PrimaryButton(title: "Exportar \(layersToExport.count) camadas", icon: "square.and.arrow.up", busy: working) { export() }
                        .disabled(formats.isEmpty)
                }
                .padding(ML.Metric.pad)
            }
            .mlScreen()
            .navigationTitle("Exportar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
            .sheet(isPresented: $showShare) { ShareSheet(items: files) }
        }
    }

    private var layersToExport: [LayerItem] { includeHidden ? model.layers : model.layers.filter(\.visible) }

    private func export() {
        working = true
        error = nil
        let layers = layersToExport, w = model.width, h = model.height, name = model.project.name, f = formats, z = asZip
        Task {
            do {
                let urls = try await Task.detached { try Exporter.export(layers: layers, width: w, height: h, name: name, formats: f, zip: z) }.value
                files = urls
                working = false
                Haptics.success()
                showShare = true
            } catch {
                self.error = error.localizedDescription
                working = false
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
