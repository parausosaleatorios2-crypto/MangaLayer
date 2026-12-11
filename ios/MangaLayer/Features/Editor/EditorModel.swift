import Observation
import SwiftUI

enum EditorTool: String, CaseIterable, Identifiable {
    case move, tap, brush, eraser, lasso
    var id: String { rawValue }
    var title: String {
        switch self { case .move: "Mover"; case .tap: "Toque IA"; case .brush: "Pincel"; case .eraser: "Borracha"; case .lasso: "Laço" }
    }
    var icon: String {
        switch self {
        case .move: "hand.draw"; case .tap: "hand.tap"; case .brush: "paintbrush.pointed"; case .eraser: "eraser"; case .lasso: "lasso"
        }
    }
}

enum ViewMode: String, CaseIterable, Identifiable {
    case composite, original, layers, plates, masks
    var id: String { rawValue }
    var title: String {
        switch self {
        case .composite: "Composição"; case .original: "Original"; case .layers: "Camadas"; case .plates: "Reconstruídas"; case .masks: "Máscaras"
        }
    }
}

/// Editor state: layers, selection, tools, undo/redo and AI jobs.
@MainActor
@Observable
final class EditorModel {
    var project: ProjectRecord
    let original: RGBAImage
    var layers: [LayerItem] = [] { didSet { revision &+= 1 } }
    private(set) var revision = 0
    var selectedID: String?
    var tool: EditorTool = .move
    var viewMode: ViewMode = .composite
    var isolate = false
    var compareSplit: CGFloat = 0.5
    var comparing = false

    // selection being built
    var selection: Mask { didSet { selectionRevision &+= 1 } }
    private(set) var selectionRevision = 0
    var tapPoints: [LocalEngine.TapPoint] = []
    var brushRadius: CGFloat = 14
    var tolerance: Float = 28
    var lassoPath: [CGPoint] = []

    // reconstruction
    var strength: Double = 1
    var variant = 0

    // jobs
    var busy = false
    var progress: Double = 0
    var progressMessage = ""
    var lastError: String?
    private var jobTask: Task<Void, Never>?
    private var serverProjectID: String?
    var lastServerJobID: String?

    private(set) var undoStack: [EditorSnapshot] = []
    private(set) var redoStack: [EditorSnapshot] = []
    private var linesCache: Mask?

    let store: ProjectStore

    init(project: ProjectRecord, original: RGBAImage, store: ProjectStore) {
        self.project = project
        self.original = original
        self.store = store
        self.selection = Mask(width: original.width, height: original.height)
        self.serverProjectID = project.serverProjectID
        self.layers = store.loadLayers(project.id)
        if layers.isEmpty {
            layers = [LayerItem(name: "Original", category: .other, image: original, z: 0, reconstruction: .original, group: "Original")]
        }
    }

    var width: Int { original.width }
    var height: Int { original.height }
    var selected: LayerItem? { layers.first { $0.id == selectedID } }
    var ordered: [LayerItem] { layers.sorted { $0.z > $1.z } } // top first (for the panel)
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var lines: Mask {
        if let l = linesCache { return l }
        let l = LocalEngine.lineart(original)
        linesCache = l
        return l
    }

    // MARK: Rendering

    func renderComposite() -> RGBAImage {
        switch viewMode {
        case .original:
            return original
        case .plates:
            return RGBAImage.composite(layers.filter { $0.visible && $0.reconstruction != .original }.sorted { $0.z < $1.z }.map(\.image),
                                       width: width, height: height)
        default:
            if isolate, let s = selected { return s.image }
            return RGBAImage.composite(layers.filter(\.visible).sorted { $0.z < $1.z }.map(\.image), width: width, height: height)
        }
    }

    func reconstructedOverlay() -> RGBAImage? {
        guard viewMode == .plates || viewMode == .masks else { return nil }
        var m = Mask(width: width, height: height)
        for l in layers where l.visible && (viewMode == .masks ? true : l.reconstruction != .original) {
            let a = Mask(alphaOf: l.image)
            if viewMode == .masks && l.id == selectedID { m = m | a }
            if viewMode == .plates { m = m | a.subtracting(Mask(alphaOf: original)) }
        }
        return m.isEmpty ? nil : m.overlay(color: (64, 200, 224), alpha: 110)
    }

    // MARK: Undo

    func checkpoint(_ label: String) {
        undoStack.append(EditorSnapshot(layers: layers, label: label))
        if undoStack.count > 30 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(EditorSnapshot(layers: layers, label: s.label))
        withAnimation(ML.spring) { layers = s.layers }
        Haptics.tap()
    }

    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(EditorSnapshot(layers: layers, label: s.label))
        withAnimation(ML.spring) { layers = s.layers }
        Haptics.tap()
    }

    func save() {
        try? store.saveLayers(layers, project: &project)
    }

    // MARK: Layer management

    func select(_ id: String?) { withAnimation(ML.snappy) { selectedID = id } }

    func update(_ id: String, _ change: (inout LayerItem) -> Void) {
        guard let i = layers.firstIndex(where: { $0.id == id }) else { return }
        change(&layers[i])
    }

    func toggleVisible(_ id: String) { checkpoint("Visibilidade"); update(id) { $0.visible.toggle() } }
    func toggleLock(_ id: String) { update(id) { $0.locked.toggle() } }
    func rename(_ id: String, _ name: String) { checkpoint("Renomear"); update(id) { $0.name = name } }

    func delete(_ id: String) {
        checkpoint("Excluir camada")
        withAnimation(ML.spring) { layers.removeAll { $0.id == id } }
        if selectedID == id { selectedID = nil }
    }

    func duplicate(_ id: String) {
        guard let l = layers.first(where: { $0.id == id }) else { return }
        checkpoint("Duplicar")
        var copy = l
        copy.id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12).description
        copy.name = l.name + " (cópia)"
        copy.z = l.z + 1
        for i in layers.indices where layers[i].z > l.z { layers[i].z += 1 }
        withAnimation(ML.spring) { layers.append(copy) }
        normalizeZ()
        selectedID = copy.id
    }

    func setGroup(_ id: String, _ group: String?) { checkpoint("Agrupar"); update(id) { $0.group = group } }

    /// Reorder from the panel (top-first list indices).
    func move(fromOffsets: IndexSet, toOffset: Int) {
        checkpoint("Reordenar")
        var top = ordered
        top.move(fromOffsets: fromOffsets, toOffset: toOffset)
        for (rank, l) in top.reversed().enumerated() { update(l.id) { $0.z = rank * 10 } }
    }

    func bump(_ id: String, up: Bool) {
        var top = ordered
        guard let i = top.firstIndex(where: { $0.id == id }) else { return }
        let j = up ? i - 1 : i + 1
        guard j >= 0, j < top.count else { return }
        checkpoint("Reordenar")
        top.swapAt(i, j)
        withAnimation(ML.spring) { for (rank, l) in top.reversed().enumerated() { update(l.id) { $0.z = rank * 10 } } }
    }

    func normalizeZ() {
        for (rank, l) in layers.sorted(by: { $0.z < $1.z }).enumerated() { update(l.id) { $0.z = rank * 10 } }
    }

    // MARK: Selection tools (on-device)

    func tap(at p: CGPoint, positive: Bool) {
        let x = Int(p.x), y = Int(p.y)
        guard x >= 0, y >= 0, x < width, y < height else { return }
        tapPoints.append(.init(x: x, y: y, positive: positive))
        let src = selected.map { $0.image.isEmpty ? original : composite(of: $0) } ?? renderComposite().flattened()
        let pts = tapPoints
        let tol = tolerance
        let ln = lines
        Task.detached(priority: .userInitiated) {
            let m = LocalEngine.select(src, points: pts, tolerance: tol, lines: ln)
            await MainActor.run { withAnimation(ML.snappy) { self.selection = m } }
        }
        Haptics.tap()
    }

    private func composite(of layer: LayerItem) -> RGBAImage {
        RGBAImage.composite([layer.image], width: width, height: height).flattened()
    }

    func paint(from a: CGPoint, to b: CGPoint, erase: Bool) {
        selection.stroke(from: a, to: b, radius: brushRadius, value: !erase)
    }

    func finishLasso() {
        guard lassoPath.count > 2 else { lassoPath = []; return }
        let path = Path { p in p.addLines(lassoPath); p.closeSubpath() }
        var m = selection
        let b = path.boundingRect.integral
        let x0 = max(0, Int(b.minX)), x1 = min(width - 1, Int(b.maxX)), y0 = max(0, Int(b.minY)), y1 = min(height - 1, Int(b.maxY))
        if x0 <= x1 && y0 <= y1 {
            for y in y0...y1 { for x in x0...x1 where path.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) { m[x, y] = true } }
        }
        selection = m
        lassoPath = []
    }

    func clearSelection() {
        withAnimation(ML.snappy) {
            selection = Mask(width: width, height: height)
            tapPoints = []
        }
    }

    func adjustSelection(_ px: Int) { selection = selection.adjusted(px) }

    /// Selection -> new layer (cut from the selected layer or the visible image) with original coordinates.
    func extractSelection(name: String, category: LayerCategory, reconstructBehind: Bool) {
        guard !selection.isEmpty else { return }
        checkpoint("Extrair seleção")
        let sel = selection
        let sourceLayer = selected
        let src = sourceLayer?.image ?? renderComposite()
        var newLayer = LayerItem(name: name, category: category, image: RGBAImage.cutout(src, mask: sel), z: 0,
                                 reconstruction: .original, group: nil, maskEdited: tool == .brush || tool == .eraser || tool == .lasso)
        if let s = sourceLayer {
            newLayer.z = s.z + 5
            newLayer.parentID = s.id
            let strengthF = Float(strength), v = variant
            var remainder = s.image
            for i in 0..<sel.bits.count where sel.bits[i] { remainder.pixels[i * 4 + 3] = 0 }
            if reconstructBehind {
                let ctx = Mask(alphaOf: remainder)
                let filled = LocalEngine.reconstruct(s.image, hole: sel & ctx.adjusted(3), context: ctx, strength: strengthF, variant: v)
                for i in 0..<sel.bits.count where sel.bits[i] && filled.pixels[i * 4 + 3] > 0 && ctx.adjusted(3).bits[i] {
                    for c in 0..<4 { remainder.pixels[i * 4 + c] = filled.pixels[i * 4 + c] }
                }
                update(s.id) { $0.reconstruction = .reconstructed }
            }
            update(s.id) { $0.image = remainder }
        } else {
            newLayer.z = (layers.map(\.z).max() ?? 0) + 10
        }
        withAnimation(ML.spring) { layers.append(newLayer) }
        normalizeZ()
        selectedID = newLayer.id
        clearSelection()
        save()
    }

    /// Redraw the selected area of the selected layer (or of a new plate) on device.
    func reconstructLocally() {
        guard !selection.isEmpty else { return }
        checkpoint("Reconstruir")
        let sel = selection
        if let s = selected {
            let ctx = Mask(alphaOf: s.image).subtracting(sel)
            let out = LocalEngine.reconstruct(s.image, hole: sel, context: ctx, strength: Float(strength), variant: variant)
            update(s.id) { $0.image = out; $0.reconstruction = .reconstructed }
        } else {
            let base = renderComposite().flattened()
            let out = LocalEngine.reconstruct(base, hole: sel, strength: Float(strength), variant: variant)
            let plate = LayerItem(name: "Reconstrução", category: .background, image: out, z: (layers.map(\.z).max() ?? 0) + 10,
                                  reconstruction: .reconstructed, group: "Reconstruções")
            layers.append(plate)
            selectedID = plate.id
        }
        save()
    }

    // MARK: Server AI

    private func ensureServerProject() async throws -> String {
        if let id = serverProjectID { return id }
        guard let png = original.pngData() else { throw EngineError.invalidImage }
        let p = try await APIClient.shared.uploadProject(png: png, name: project.name)
        serverProjectID = p.id
        project.serverProjectID = p.id
        try? store.save(record: project)
        return p.id
    }

    func runServer(operation: String, params: [String: Any], replaceLayers: Bool, label: String,
                   onDone: @escaping (ServerJob) -> Void = { _ in }) {
        jobTask?.cancel()
        busy = true
        progress = 0.02
        progressMessage = "Enviando para o servidor de IA"
        lastError = nil
        jobTask = Task { @MainActor in
            do {
                let pid = try await ensureServerProject()
                let job = try await APIClient.shared.createJob(project: pid, operation: operation, params: params)
                lastServerJobID = job.id
                let done = try await APIClient.shared.waitFor(job) { j in
                    self.progress = max(0.05, j.progress)
                    self.progressMessage = j.message
                }
                lastServerJobID = done.id
                if done.result?["manifest"] != nil {
                    progressMessage = "Baixando camadas"
                    let newLayers = try await APIClient.shared.downloadLayers(project: pid, job: done)
                    checkpoint(label)
                    withAnimation(ML.spring) {
                        if replaceLayers {
                            layers = newLayers
                        } else {
                            let base = (layers.map(\.z).max() ?? 0) + 10
                            layers += newLayers.enumerated().map { i, l in var c = l; c.z = base + i * 10; return c }
                        }
                    }
                    save()
                }
                onDone(done)
                busy = false
                progress = 1
                Haptics.success()
            } catch {
                busy = false
                lastError = error.localizedDescription
                Haptics.error()
            }
        }
    }

    func cancelJob() {
        jobTask?.cancel()
        if let id = lastServerJobID { Task { await APIClient.shared.cancel(id) } }
        busy = false
        progressMessage = "Cancelado"
    }

    func runOnDeviceQuick() {
        busy = true
        progress = 0.1
        progressMessage = "Separando personagem e fundo (Visão da Apple)"
        let img = original
        Task { @MainActor in
            do {
                let result = try await Task.detached(priority: .userInitiated) { try await LocalEngine.quickDecompose(img) }.value
                checkpoint("Decomposição no aparelho")
                withAnimation(ML.spring) { layers = result }
                save()
                progress = 1
                busy = false
                Haptics.success()
            } catch {
                busy = false
                lastError = error.localizedDescription
            }
        }
    }

    func selectionMaskPNGBase64() -> String? { selection.pngData()?.base64EncodedString() }
}
