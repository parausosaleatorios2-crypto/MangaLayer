import Foundation
import Security

// MARK: - Keychain (API key never stored in UserDefaults or in the binary)

enum Keychain {
    private static let service = "com.mangalayer.studio.api"

    static func set(_ value: String, for account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

// MARK: - Server DTOs

struct ServerProject: Decodable { let id: String; let width: Int; let height: Int }

struct ServerJob: Decodable, Identifiable {
    let id: String
    let project_id: String
    let operation: String
    let status: String
    let progress: Double
    let message: String
    let error: String?
    let result: JSONValue?
    var isTerminal: Bool { ["succeeded", "failed", "cancelled"].contains(status) }
}

struct ServerManifest: Decodable {
    struct Entry: Decodable {
        let id: String, name: String, category: String, x: Int, y: Int, width: Int, height: Int
        let z_order: Int, visible: Bool, reconstruction_status: String, group: String?, parent_id: String?, url: String?, source: String?
    }
    let canvas: [String: Int]
    let layers: [Entry]
}

struct Capabilities: Decodable {
    struct Providers: Decodable {
        let analyzer: String, segmenter: String, inpainter: String, detector: String?
        let status: [String: JSONValue]
    }
    let version: String
    let operations: [String]
    let providers: Providers
    let limits: [String: Int]
}

struct ServerPlan: Decodable {
    struct Step: Decodable, Identifiable {
        var id: String { op + target + (side ?? "") + description }
        let op: String, target: String, side: String?, detail: String, description: String, destructive: Bool
    }
    let instruction: String
    let steps: [Step]
    let targets: [String]
    let requires_confirmation: Bool
    let warnings: [String]
}

/// Minimal dynamic JSON for job results.
enum JSONValue: Decodable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    subscript(key: String) -> JSONValue? { if case .object(let o) = self { return o[key] }; return nil }
    var string: String? { if case .string(let s) = self { return s }; return nil }
    var double: Double? { if case .number(let n) = self { return n }; return nil }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }

    func decode<T: Decodable>(_ t: T.Type) -> T? {
        guard let data = try? JSONSerialization.data(withJSONObject: anyValue, options: [.fragmentsAllowed]) else { return nil }
        return try? JSONDecoder().decode(t, from: data)
    }

    var anyValue: Any {
        switch self {
        case .string(let s): return s
        case .number(let n): return n
        case .bool(let b): return b
        case .object(let o): return o.mapValues { $0.anyValue }
        case .array(let a): return a.map { $0.anyValue }
        case .null: return NSNull()
        }
    }
}

enum APIError: LocalizedError {
    case notConfigured, insecureURL, http(Int, String), decoding, jobFailed(String), cancelled

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Configure o endereço do servidor de IA e a chave de acesso em Ajustes."
        case .insecureURL: return "Use HTTPS (http só é permitido na rede local)."
        case .http(let code, let msg): return code == 401 ? "Chave de acesso inválida." : "Servidor respondeu \(code): \(msg)"
        case .decoding: return "Resposta inesperada do servidor."
        case .jobFailed(let m): return "O processamento falhou: \(m)"
        case .cancelled: return "Processamento cancelado."
        }
    }
}

// MARK: - Client

final class APIClient {
    static let shared = APIClient()
    private let session: URLSession
    /// Test / preview injection (never persisted).
    var overrideBaseURL: URL?
    var overrideKey: String?

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 600
        cfg.waitsForConnectivity = true
        cfg.urlCache = nil
        session = URLSession(configuration: cfg)
    }

    var baseURL: URL? {
        if let overrideBaseURL { return overrideBaseURL }
        guard let s = UserDefaults.standard.string(forKey: "serverURL")?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return URL(string: s.hasSuffix("/") ? String(s.dropLast()) : s)
    }

    private var apiKey: String? { overrideKey ?? Keychain.get("apiKey") }

    var isConfigured: Bool { baseURL != nil && !(apiKey ?? "").isEmpty }

    private func request(_ path: String, method: String = "GET", body: Data? = nil, contentType: String? = "application/json") throws -> URLRequest {
        guard let base = baseURL, let key = apiKey, !key.isEmpty else { throw APIError.notConfigured }
        let host = base.host ?? ""
        let local = host == "localhost" || host == "127.0.0.1" || host.hasSuffix(".local") || host.hasPrefix("192.168.") || host.hasPrefix("10.") || host.hasPrefix("172.")
        if base.scheme != "https" && !local { throw APIError.insecureURL }
        var r = URLRequest(url: base.appendingPathComponent(path))
        r.httpMethod = method
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        if let contentType { r.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        r.httpBody = body
        return r
    }

    private func send(_ r: URLRequest, attempt: Int = 0) async throws -> Data {
        let (data, resp) = try await session.data(for: r)
        let http = resp as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        // rate limited / temporarily unavailable: honour Retry-After with capped backoff
        if (code == 429 || code == 503) && attempt < 4 {
            let hinted = Double(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 0
            let wait = min(20, max(hinted, pow(2, Double(attempt))))
            try await Task.sleep(for: .seconds(wait))
            return try await send(r, attempt: attempt + 1)
        }
        guard (200..<300).contains(code) else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"] as? String ?? String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw APIError.http(code, msg)
        }
        return data
    }

    func health() async throws -> Bool {
        guard let base = baseURL else { throw APIError.notConfigured }
        let (data, _) = try await session.data(from: base.appendingPathComponent("v1/health"))
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["ok"] as? Bool ?? false
    }

    func capabilities() async throws -> Capabilities {
        let d = try await send(try request("v1/capabilities"))
        guard let c = try? JSONDecoder().decode(Capabilities.self, from: d) else { throw APIError.decoding }
        return c
    }

    func uploadProject(png: Data, name: String) async throws -> ServerProject {
        let boundary = "ML-\(UUID().uuidString)"
        var body = Data()
        func field(_ s: String) { body.append(Data(s.utf8)) }
        field("--\(boundary)\r\nContent-Disposition: form-data; name=\"name\"\r\n\r\n\(name)\r\n")
        field("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"original.png\"\r\nContent-Type: image/png\r\n\r\n")
        body.append(png)
        field("\r\n--\(boundary)--\r\n")
        let r = try request("v1/projects", method: "POST", body: body, contentType: "multipart/form-data; boundary=\(boundary)")
        let d = try await send(r)
        guard let p = try? JSONDecoder().decode(ServerProject.self, from: d) else { throw APIError.decoding }
        return p
    }

    func createJob(project: String, operation: String, params: [String: Any]) async throws -> ServerJob {
        let body = try JSONSerialization.data(withJSONObject: ["operation": operation, "params": params])
        let d = try await send(try request("v1/projects/\(project)/jobs", method: "POST", body: body))
        guard let j = try? JSONDecoder().decode(ServerJob.self, from: d) else { throw APIError.decoding }
        return j
    }

    func job(_ id: String) async throws -> ServerJob {
        let d = try await send(try request("v1/jobs/\(id)"))
        guard let j = try? JSONDecoder().decode(ServerJob.self, from: d) else { throw APIError.decoding }
        return j
    }

    func cancel(_ id: String) async { _ = try? await send(try request("v1/jobs/\(id)/cancel", method: "POST")) }

    func retry(_ id: String) async throws -> ServerJob {
        let d = try await send(try request("v1/jobs/\(id)/retry", method: "POST"))
        guard let j = try? JSONDecoder().decode(ServerJob.self, from: d) else { throw APIError.decoding }
        return j
    }

    func file(project: String, path: String) async throws -> Data {
        try await send(try request("v1/projects/\(project)/files/\(path)", contentType: nil))
    }

    func plan(_ text: String) async throws -> ServerPlan {
        let body = try JSONSerialization.data(withJSONObject: ["text": text])
        let d = try await send(try request("v1/plan", method: "POST", body: body))
        guard let p = try? JSONDecoder().decode(ServerPlan.self, from: d) else { throw APIError.decoding }
        return p
    }

    func deleteProject(_ id: String) async { _ = try? await send(try request("v1/projects/\(id)", method: "DELETE")) }

    /// Polls a job until it finishes, reporting progress without blocking the UI.
    func waitFor(_ job: ServerJob, onUpdate: @escaping @MainActor (ServerJob) -> Void) async throws -> ServerJob {
        var current = job
        while !current.isTerminal {
            try await Task.sleep(for: .milliseconds(800))
            if Task.isCancelled { await cancel(job.id); throw APIError.cancelled }
            current = try await self.job(job.id)
            let snapshot = current
            await onUpdate(snapshot)
        }
        if current.status == "failed" { throw APIError.jobFailed(current.error ?? "erro desconhecido") }
        if current.status == "cancelled" { throw APIError.cancelled }
        return current
    }

    /// Downloads all layers of a finished decompose / extract job.
    func downloadLayers(project: String, job: ServerJob) async throws -> [LayerItem] {
        guard let man = job.result?["manifest"]?.decode(ServerManifest.self) else { throw APIError.decoding }
        var out: [LayerItem] = []
        try await withThrowingTaskGroup(of: (Int, LayerItem?).self) { group in
            var tmp: [(Int, LayerItem)] = []
            var next = 0
            func enqueue(_ i: Int) {
                let e = man.layers[i]
                group.addTask {
                    guard let url = e.url else { return (i, nil) }
                    let data = try await self.file(project: project, path: url)
                    guard let img = RGBAImage(pngData: data) else { return (i, nil) }
                    let item = LayerItem(id: e.id, name: e.name, category: LayerCategory(server: e.category), image: img, z: e.z_order,
                                         visible: e.visible, reconstruction: ReconstructionStatus(rawValue: e.reconstruction_status) ?? .original,
                                         group: e.group, parentID: e.parent_id, source: e.source ?? "server")
                    return (i, item)
                }
            }
            while next < min(6, man.layers.count) { enqueue(next); next += 1 }   // at most 6 downloads in flight
            while let (i, item) = try await group.next() {
                if let item { tmp.append((i, item)) }
                if next < man.layers.count { enqueue(next); next += 1 }
            }
            out = tmp.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return out
    }
}
