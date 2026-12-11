import SwiftUI

struct ProjectsView: View {
    @Environment(AppState.self) private var app
    @State private var showImport = false
    @State private var pendingDelete: ProjectRecord?
    @State private var renaming: ProjectRecord?
    @State private var newName = ""
    @State private var query = ""

    private var filtered: [ProjectRecord] {
        query.isEmpty ? app.store.projects : app.store.projects.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ScrollView {
                if app.store.projects.isEmpty {
                    EmptyState(icon: "square.stack.3d.up.slash", title: "Biblioteca vazia",
                               message: "Toque em + para importar sua primeira ilustração.")
                        .padding(.top, 80)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 14)], spacing: 14) {
                        ForEach(filtered) { p in
                            card(p)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .padding(ML.Metric.pad)
                    .animation(ML.spring, value: filtered.map(\.id))
                }
            }
            FloatingActionMenu(items: [
                FloatingMenuItem(icon: "photo.on.rectangle", title: "Importar ilustração") { showImport = true },
            ])
            .padding(22)
        }
        .mlScreen()
        .navigationTitle("Projetos")
        .searchable(text: $query, prompt: "Buscar projetos")
        .sheet(isPresented: $showImport) { NewProjectView().environment(app) }
        .overlay {
            if let p = pendingDelete {
                ConfirmCard(title: "Excluir “\(p.name)”?", message: "O projeto, a arte original e todas as camadas serão apagados deste aparelho.",
                            confirmTitle: "Excluir", destructive: true,
                            onConfirm: {
                                if let sid = p.serverProjectID { Task { await APIClient.shared.deleteProject(sid) } }
                                withAnimation(ML.spring) { app.store.delete(p.id) }
                                pendingDelete = nil
                                app.show("Projeto excluído", .success)
                            },
                            onCancel: { pendingDelete = nil })
            }
        }
        .alert("Renomear projeto", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nome", text: $newName)
            Button("Salvar") { if let r = renaming { app.store.rename(r.id, to: newName) }; renaming = nil }
            Button("Cancelar", role: .cancel) { renaming = nil }
        }
    }

    private func card(_ p: ProjectRecord) -> some View {
        Button { app.openProject = p } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    CheckerboardBackground(square: 8)
                    if let img = app.store.thumbnail(p.id) { Image(uiImage: img).resizable().scaledToFit() }
                }
                .frame(height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                Text(p.name).font(ML.Typo.headline).lineLimit(1)
                Text("\(p.layerCount) camadas").font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
            }
            .mlCard(padding: 10)
        }
        .buttonStyle(PressableStyle(scale: 0.97))
        .contextMenu {
            Button { newName = p.name; renaming = p } label: { Label("Renomear", systemImage: "pencil") }
            Button(role: .destructive) { pendingDelete = p } label: { Label("Excluir", systemImage: "trash") }
        }
    }
}
