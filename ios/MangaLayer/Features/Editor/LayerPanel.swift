import SwiftUI

/// Layer hierarchy: tap to select (highlights on canvas), toggle visibility / lock,
/// reorder, rename, duplicate, group, delete. Reconstructed and manually edited layers are marked.
struct LayerPanel: View {
    @Bindable var model: EditorModel
    @State private var renaming: LayerItem?
    @State private var newName = ""
    @State private var grouping: LayerItem?
    @State private var groupName = ""
    @State private var confirmDelete: LayerItem?
    @State private var editMode: EditMode = .inactive

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Camadas").font(ML.Typo.headline)
                Text("\(model.layers.count)").font(ML.Typo.mono).foregroundStyle(ML.Palette.textDim)
                Spacer()
                Button(editMode == .active ? "Concluir" : "Ordenar") {
                    withAnimation(ML.snappy) { editMode = editMode == .active ? .inactive : .active }
                }
                .font(ML.Typo.caption)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            List {
                ForEach(model.ordered) { layer in
                    LayerRow(layer: layer, selected: model.selectedID == layer.id, model: model)
                        .listRowBackground(model.selectedID == layer.id ? ML.Palette.accent.opacity(0.14) : Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
                        .contentShape(Rectangle())
                        .onTapGesture { model.select(model.selectedID == layer.id ? nil : layer.id); Haptics.tap() }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { confirmDelete = layer } label: { Label("Excluir", systemImage: "trash") }
                            Button { model.duplicate(layer.id) } label: { Label("Duplicar", systemImage: "plus.square.on.square") }.tint(.indigo)
                        }
                        .contextMenu {
                            Button { newName = layer.name; renaming = layer } label: { Label("Renomear", systemImage: "pencil") }
                            Button { model.duplicate(layer.id) } label: { Label("Duplicar", systemImage: "plus.square.on.square") }
                            Button { groupName = layer.group ?? ""; grouping = layer } label: { Label("Agrupar…", systemImage: "folder") }
                            Button { model.bump(layer.id, up: true) } label: { Label("Trazer para frente", systemImage: "square.2.layers.3d.top.filled") }
                            Button { model.bump(layer.id, up: false) } label: { Label("Enviar para trás", systemImage: "square.2.layers.3d.bottom.filled") }
                            Button { model.toggleLock(layer.id) } label: { Label(layer.locked ? "Desbloquear" : "Bloquear", systemImage: layer.locked ? "lock.open" : "lock") }
                            Divider()
                            Button(role: .destructive) { confirmDelete = layer } label: { Label("Excluir", systemImage: "trash") }
                        }
                }
                .onMove { from, to in model.move(fromOffsets: from, toOffset: to) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, $editMode)
        }
        .background(ML.Palette.graphite)
        .alert("Renomear camada", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nome", text: $newName)
            Button("Salvar") { if let r = renaming { model.rename(r.id, newName); model.save() }; renaming = nil }
            Button("Cancelar", role: .cancel) { renaming = nil }
        }
        .alert("Grupo da camada", isPresented: Binding(get: { grouping != nil }, set: { if !$0 { grouping = nil } })) {
            TextField("Nome do grupo (vazio = sem grupo)", text: $groupName)
            Button("Aplicar") { if let g = grouping { model.setGroup(g.id, groupName.isEmpty ? nil : groupName); model.save() }; grouping = nil }
            Button("Cancelar", role: .cancel) { grouping = nil }
        }
        .confirmationDialog("Excluir camada?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Excluir “\(confirmDelete?.name ?? "")”", role: .destructive) {
                if let d = confirmDelete { model.delete(d.id); model.save() }
                confirmDelete = nil
            }
        } message: { Text("Você pode desfazer depois.") }
    }
}

struct LayerRow: View {
    let layer: LayerItem
    let selected: Bool
    @Bindable var model: EditorModel
    @State private var thumb: UIImage?

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                CheckerboardBackground(square: 5)
                if let thumb { Image(uiImage: thumb).resizable().scaledToFit() }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(selected ? ML.Palette.accent : ML.Palette.stroke, lineWidth: selected ? 2 : 1))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: layer.category.icon).font(.system(size: 10)).foregroundStyle(layer.category.tint)
                    Text(layer.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let g = layer.group { tag(g, ML.Palette.textFaint) }
                    if layer.reconstruction != .original { tag(layer.reconstruction.label, ML.Palette.signal) }
                    if layer.maskEdited { tag("Máscara editada", ML.Palette.warning) }
                    Text("z \(layer.z)").font(ML.Typo.mono).foregroundStyle(ML.Palette.textFaint)
                }
            }
            Spacer(minLength: 4)
            Button { model.toggleLock(layer.id) } label: {
                Image(systemName: layer.locked ? "lock.fill" : "lock.open").font(.system(size: 13))
                    .foregroundStyle(layer.locked ? ML.Palette.warning : ML.Palette.textFaint)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            Button { withAnimation(ML.snappy) { model.toggleVisible(layer.id) }; model.save() } label: {
                Image(systemName: layer.visible ? "eye" : "eye.slash").font(.system(size: 14))
                    .foregroundStyle(layer.visible ? ML.Palette.text : ML.Palette.textFaint)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
        }
        .opacity(layer.visible ? 1 : 0.55)
        .task(id: layer.image.pixels.count &+ layer.z &+ (layer.reconstruction == .original ? 0 : 1) &+ model.revision) {
            let img = layer.image
            thumb = await Task.detached { () -> UIImage? in
                let b = img.bounds()
                return (b.isEmpty ? img : img.crop(b)).uiImage()
            }.value
        }
    }

    private func tag(_ s: String, _ c: Color) -> some View {
        Text(s).font(.system(size: 9, weight: .semibold)).padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(c.opacity(0.15))).foregroundStyle(c)
    }
}
