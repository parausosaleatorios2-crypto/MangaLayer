import Foundation
import Observation
import UIKit

/// Local, private project storage in the app's Documents folder.
/// The imported original is written once and never overwritten.
@Observable
final class ProjectStore {
    private(set) var projects: [ProjectRecord] = []
    private let fm = FileManager.default
    let root: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("Projects", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
    }

    func reload() {
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        projects = dirs.compactMap { dir in
            guard let d = try? Data(contentsOf: dir.appendingPathComponent("project.json")) else { return nil }
            return try? JSONDecoder.ml.decode(ProjectRecord.self, from: d)
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    func dir(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    func create(name: String, image: RGBAImage) throws -> ProjectRecord {
        let id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let d = dir(id)
        try fm.createDirectory(at: d.appendingPathComponent("layers"), withIntermediateDirectories: true)
        guard let png = image.pngData() else { throw EngineError.invalidImage }
        let orig = d.appendingPathComponent("original.png")
        try png.write(to: orig, options: [.atomic, .completeFileProtection])
        try? fm.setAttributes([.immutable: true], ofItemAtPath: orig.path)  // protect the original
        let rec = ProjectRecord(id: id, name: name.isEmpty ? "Projeto" : name, width: image.width, height: image.height,
                                createdAt: Date(), updatedAt: Date())
        try save(record: rec)
        reload()
        return rec
    }

    func save(record: ProjectRecord) throws {
        try JSONEncoder.ml.encode(record).write(to: dir(record.id).appendingPathComponent("project.json"), options: .atomic)
    }

    func original(_ id: String) -> RGBAImage? {
        guard let d = try? Data(contentsOf: dir(id).appendingPathComponent("original.png")) else { return nil }
        return RGBAImage(pngData: d)
    }

    func thumbnail(_ id: String) -> UIImage? {
        let d = dir(id)
        let preview = d.appendingPathComponent("preview.png")
        if let data = try? Data(contentsOf: preview), let img = UIImage(data: data) { return img }
        return UIImage(contentsOfFile: d.appendingPathComponent("original.png").path)
    }

    func saveLayers(_ layers: [LayerItem], project: inout ProjectRecord) throws {
        let d = dir(project.id).appendingPathComponent("layers")
        if fm.fileExists(atPath: d.path) {
            for f in (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: f) }
        } else {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        var recs: [LayerRecord] = []
        for l in layers {
            let file = "\(l.id).png"
            try l.image.pngData()?.write(to: d.appendingPathComponent(file), options: .atomic)
            recs.append(LayerRecord(id: l.id, name: l.name, category: l.category.rawValue, z: l.z, visible: l.visible, locked: l.locked,
                                    reconstruction: l.reconstruction.rawValue, group: l.group, parentID: l.parentID,
                                    maskEdited: l.maskEdited, source: l.source, file: file))
        }
        try JSONEncoder.ml.encode(recs).write(to: d.appendingPathComponent("layers.json"), options: .atomic)
        let visible = layers.filter(\.visible).sorted { $0.z < $1.z }.map(\.image)
        if let first = visible.first {
            let comp = RGBAImage.composite(visible, width: first.width, height: first.height)
            if let thumbImg = comp.uiImage() {
                let target = CGSize(width: 480, height: 480 * CGFloat(comp.height) / CGFloat(max(1, comp.width)))
                let thumb = UIGraphicsImageRenderer(size: target).image { _ in thumbImg.draw(in: CGRect(origin: .zero, size: target)) }
                try? thumb.pngData()?.write(to: dir(project.id).appendingPathComponent("preview.png"))
            }
        }
        project.updatedAt = Date()
        project.layerCount = layers.count
        try save(record: project)
        reload()
    }

    func loadLayers(_ id: String) -> [LayerItem] {
        let d = dir(id).appendingPathComponent("layers")
        guard let data = try? Data(contentsOf: d.appendingPathComponent("layers.json")),
              let recs = try? JSONDecoder.ml.decode([LayerRecord].self, from: data) else { return [] }
        return recs.compactMap { r in
            guard let png = try? Data(contentsOf: d.appendingPathComponent(r.file)), let img = RGBAImage(pngData: png) else { return nil }
            return LayerItem(id: r.id, name: r.name, category: LayerCategory(server: r.category), image: img, z: r.z, visible: r.visible,
                             locked: r.locked, reconstruction: ReconstructionStatus(rawValue: r.reconstruction) ?? .original,
                             group: r.group, parentID: r.parentID, maskEdited: r.maskEdited, source: r.source)
        }
    }

    func rename(_ id: String, to name: String) {
        guard var rec = projects.first(where: { $0.id == id }) else { return }
        rec.name = name
        try? save(record: rec)
        reload()
    }

    /// User-controlled deletion (removes everything, including the protected original).
    func delete(_ id: String) {
        let d = dir(id)
        try? fm.setAttributes([.immutable: false], ofItemAtPath: d.appendingPathComponent("original.png").path)
        try? fm.removeItem(at: d)
        reload()
    }
}

extension JSONEncoder {
    static var ml: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}

extension JSONDecoder {
    static var ml: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
