import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct NewProjectView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var item: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var name = ""
    @State private var importingFile = false
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    ZStack {
                        CheckerboardBackground()
                        if let image {
                            Image(uiImage: image).resizable().scaledToFit().transition(.scale(scale: 0.9).combined(with: .opacity))
                        } else {
                            VStack(spacing: 10) {
                                Image(systemName: "photo.badge.plus").font(.system(size: 44, weight: .light)).foregroundStyle(ML.signalGradient)
                                Text("Escolha uma ilustração").font(ML.Typo.headline)
                                Text("PNG, JPEG, HEIC ou WEBP • o original é preservado").font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
                            }
                        }
                    }
                    .frame(height: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(ML.Palette.strokeStrong, style: StrokeStyle(lineWidth: 1, dash: image == nil ? [6] : [])))
                    .animation(ML.spring, value: image)

                    HStack(spacing: 12) {
                        PhotosPicker(selection: $item, matching: .images) {
                            Label("Fotos", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(PressableStyle())
                        .background(ML.Palette.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        Button { importingFile = true } label: {
                            Label("Arquivos", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(PressableStyle())
                        .background(ML.Palette.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    TextField("Nome do projeto", text: $name)
                        .padding(14)
                        .background(ML.Palette.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    if let error { Text(error).font(ML.Typo.caption).foregroundStyle(ML.Palette.danger) }

                    PrimaryButton(title: "Criar projeto", icon: "sparkles", busy: working) { create() }
                        .disabled(image == nil)
                        .opacity(image == nil ? 0.5 : 1)
                }
                .padding(ML.Metric.pad)
            }
            .mlScreen()
            .navigationTitle("Novo projeto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
            .onChange(of: item) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                        withAnimation(ML.spring) { image = img }
                    } else { error = "Não foi possível abrir a imagem." }
                }
            }
            .fileImporter(isPresented: $importingFile, allowedContentTypes: [.png, .jpeg, .heic, .webP, .image]) { result in
                if case .success(let url) = result {
                    let ok = url.startAccessingSecurityScopedResource()
                    defer { if ok { url.stopAccessingSecurityScopedResource() } }
                    if let d = try? Data(contentsOf: url), let img = UIImage(data: d) {
                        withAnimation(ML.spring) { image = img }
                        if name.isEmpty { name = url.deletingPathExtension().lastPathComponent }
                    } else { error = "Arquivo inválido." }
                }
            }
        }
        .presentationDetents([.large])
    }

    private func create() {
        guard let image else { return }
        working = true
        let n = name
        Task {
            // working copy is capped at 4096 px; the imported file itself is never modified
            let rgba = await Task.detached { RGBAImage(uiImage: image, maxSide: 4096)?.flattened() }.value
            guard let rgba else { error = "Imagem inválida."; working = false; return }
            do {
                let rec = try app.store.create(name: n.isEmpty ? "Ilustração \(app.store.projects.count + 1)" : n, image: rgba)
                working = false
                dismiss()
                app.show("Projeto criado", .success)
                try? await Task.sleep(for: .milliseconds(350))
                app.openProject = rec
            } catch {
                self.error = error.localizedDescription
                working = false
            }
        }
    }
}
