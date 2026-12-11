import Foundation
import SwiftUI

enum LayerCategory: String, Codable, CaseIterable {
    case background, face, face_clean, eye, iris, pupil, eye_highlight, eyelash, eyebrow, mouth, nose, ear
    case hair_front, hair_back, neck, arm, hand, leg, torso, body, clothing, object, weapon, accessory, other

    init(server: String) { self = LayerCategory(rawValue: server) ?? .other }

    var label: String {
        switch self {
        case .background: "Fundo"; case .face: "Rosto"; case .face_clean: "Rosto limpo"; case .eye: "Olho"; case .iris: "Íris"
        case .pupil: "Pupila"; case .eye_highlight: "Brilho"; case .eyelash: "Cílios"; case .eyebrow: "Sobrancelha"
        case .mouth: "Boca"; case .nose: "Nariz"; case .ear: "Orelha"; case .hair_front: "Franja"; case .hair_back: "Cabelo de trás"
        case .neck: "Pescoço"; case .arm: "Braço"; case .hand: "Mão"; case .leg: "Perna"; case .torso: "Tronco"; case .body: "Corpo"
        case .clothing: "Roupa"; case .object: "Objeto"; case .weapon: "Arma"; case .accessory: "Acessório"; case .other: "Outro"
        }
    }

    var icon: String {
        switch self {
        case .background: "photo"; case .face, .face_clean: "face.smiling"; case .eye, .iris, .pupil, .eye_highlight, .eyelash: "eye"
        case .eyebrow: "eyebrow"; case .mouth: "mouth"; case .nose: "nose"; case .ear: "ear"
        case .hair_front, .hair_back: "comb"; case .neck, .torso, .body: "figure.stand"; case .arm, .hand: "hand.raised"
        case .leg: "figure.walk"; case .clothing: "tshirt"; case .object, .weapon: "wand.and.rays"; case .accessory: "sparkles"
        case .other: "square.on.square"
        }
    }

    var tint: Color {
        switch self {
        case .background: .gray; case .face, .face_clean, .ear, .nose, .neck: .orange
        case .eye, .iris, .pupil, .eye_highlight, .eyelash, .eyebrow, .mouth: ML.Palette.signal
        case .hair_front, .hair_back: ML.Palette.accent; case .clothing: .blue; case .object, .weapon, .accessory: .pink
        default: .mint
        }
    }
}

enum ReconstructionStatus: String, Codable {
    case original, reconstructed, inferred, manual
    var label: String {
        switch self { case .original: "Original"; case .reconstructed: "Reconstruída"; case .inferred: "Inferida (IA)"; case .manual: "Corrigida" }
    }
}

/// One animation-ready layer: full-canvas RGBA image + metadata (original coordinates preserved).
struct LayerItem: Identifiable, Equatable {
    var id: String = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12).description
    var name: String
    var category: LayerCategory
    var image: RGBAImage
    var z: Int
    var visible: Bool = true
    var locked: Bool = false
    var reconstruction: ReconstructionStatus = .original
    var group: String? = nil
    var parentID: String? = nil
    var maskEdited: Bool = false
    var source: String = "local"

    var bounds: CGRect { image.bounds() }

    static func == (a: LayerItem, b: LayerItem) -> Bool {
        a.id == b.id && a.name == b.name && a.z == b.z && a.visible == b.visible && a.locked == b.locked
            && a.reconstruction == b.reconstruction && a.group == b.group && a.maskEdited == b.maskEdited && a.image == b.image
    }
}

/// Codable metadata persisted next to each layer PNG.
struct LayerRecord: Codable {
    var id: String, name: String, category: String, z: Int, visible: Bool, locked: Bool
    var reconstruction: String, group: String?, parentID: String?, maskEdited: Bool, source: String, file: String
}

struct ProjectRecord: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var width: Int
    var height: Int
    var createdAt: Date
    var updatedAt: Date
    var serverProjectID: String?
    var layerCount: Int = 0
}

/// Snapshot used by undo / redo.
struct EditorSnapshot {
    var layers: [LayerItem]
    var label: String
}
