import Observation
import SwiftUI

enum ProcessingMode: String, CaseIterable, Identifiable {
    case server, device
    var id: String { rawValue }
    var title: String { self == .server ? "Servidor de IA (GPU)" : "No aparelho (offline)" }
    var detail: String {
        self == .server
            ? "Decomposição semântica completa: olhos, cabelo, roupas, objetos, reconstrução e ordem das camadas."
            : "Seleção por toque, Visão da Apple e reconstrução local. Sem internet, menos automático."
    }
}

@Observable
final class AppState {
    let store = ProjectStore()
    var toast: ToastMessage?
    var onboarded: Bool = UserDefaults.standard.bool(forKey: "onboarded") {
        didSet { UserDefaults.standard.set(onboarded, forKey: "onboarded") }
    }
    var mode: ProcessingMode = ProcessingMode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .server {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mode") }
    }
    var serverURL: String = UserDefaults.standard.string(forKey: "serverURL") ?? "" {
        didSet { UserDefaults.standard.set(serverURL, forKey: "serverURL") }
    }
    var openProject: ProjectRecord?

    init() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-mlResetOnboarding") { onboarded = false }
        if args.contains("-mlDemo") {
            onboarded = true
            mode = .device
            if let rec = try? createDemoProject() { openProject = rec }
        }
    }

    /// Example project: an original procedurally drawn character shipped with the app.
    @discardableResult
    func createDemoProject() throws -> ProjectRecord {
        guard let url = Bundle.main.url(forResource: "demo_character", withExtension: "png"),
              let data = try? Data(contentsOf: url), let img = RGBAImage(pngData: data) else { throw EngineError.invalidImage }
        return try store.create(name: "Projeto de exemplo", image: img)
    }

    /// Effective mode: falls back to on-device when the server is not configured.
    var effectiveMode: ProcessingMode { mode == .server && APIClient.shared.isConfigured ? .server : .device }

    func show(_ text: String, _ kind: ToastMessage.Kind = .info) {
        withAnimation(ML.spring) { toast = ToastMessage(text: text, kind: kind) }
        switch kind {
        case .success: Haptics.success()
        case .error: Haptics.error()
        case .info: break
        }
    }
}
