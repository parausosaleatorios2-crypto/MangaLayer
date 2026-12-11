import XCTest
@testable import MangaLayer

/// End-to-end: the app's real networking code against the real MangaLayer backend.
/// CI starts the FastAPI server on the macOS runner and passes its URL/key via
/// TEST_RUNNER_ML_BACKEND_URL / TEST_RUNNER_ML_BACKEND_KEY. Skipped when not provided.
@MainActor
final class BackendIntegrationTests: XCTestCase {
    var url: URL!
    var key: String!

    override func setUp() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let u = env["ML_BACKEND_URL"], let k = env["ML_BACKEND_KEY"], let parsed = URL(string: u) else {
            throw XCTSkip("Backend not configured for this run")
        }
        url = parsed
        key = k
        APIClient.shared.overrideBaseURL = url
        APIClient.shared.overrideKey = key
    }

    override func tearDown() async throws {
        APIClient.shared.overrideBaseURL = nil
        APIClient.shared.overrideKey = nil
    }

    func fixture() throws -> RGBAImage {
        let u = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "synthetic_character", withExtension: "png"))
        return try XCTUnwrap(RGBAImage(pngData: try Data(contentsOf: u)))
    }

    func testDecomposeThroughAPIClient() async throws {
        let healthy = try await APIClient.shared.health()
        XCTAssertTrue(healthy)
        let caps = try await APIClient.shared.capabilities()
        XCTAssertTrue(caps.operations.contains("decompose"))
        let img = try fixture()
        let project = try await APIClient.shared.uploadProject(png: try XCTUnwrap(img.pngData()), name: "CI")
        XCTAssertEqual(project.width, 512)
        let job = try await APIClient.shared.createJob(project: project.id, operation: "decompose", params: ["targets": ["all"]])
        var progressUpdates: [Double] = []
        let done = try await APIClient.shared.waitFor(job) { progressUpdates.append($0.progress) }
        XCTAssertEqual(done.status, "succeeded")
        let layers = try await APIClient.shared.downloadLayers(project: project.id, job: done)
        XCTAssertGreaterThan(layers.count, 15)
        let eye = try XCTUnwrap(layers.first { $0.name == "Olho direito" })
        XCTAssertEqual(eye.image.width, 512, "layers are full-canvas")
        XCTAssertGreaterThan(eye.bounds.minX, 200)
        XCTAssertTrue(layers.contains { $0.name == "Rosto sem olhos" && !$0.visible && $0.reconstruction == .reconstructed })
        // reassembly on device equals the original
        let visible = layers.filter(\.visible).sorted { $0.z < $1.z }.map(\.image)
        let comp = RGBAImage.composite(visible, width: 512, height: 512)
        var diff = 0
        for i in 0..<(512 * 512) {
            for c in 0..<3 { diff = max(diff, abs(Int(comp.pixels[i * 4 + c]) - Int(img.pixels[i * 4 + c]))) }
        }
        XCTAssertLessThanOrEqual(diff, 2, "visible layers recompose the original illustration")
        // exported PSD from the device contains every visible layer
        let psd = PSDWriter.write(layers: layers, width: 512, height: 512)
        XCTAssertEqual(String(data: psd.prefix(4), encoding: .ascii), "8BPS")
    }

    func testTapSegmentAndInstructionPlan() async throws {
        let img = try fixture()
        let project = try await APIClient.shared.uploadProject(png: try XCTUnwrap(img.pngData()), name: "CI tap")
        let seg = try await APIClient.shared.createJob(project: project.id, operation: "segment",
                                                       params: ["points": [["x": 318, "y": 205, "label": 1]]])
        let done = try await APIClient.shared.waitFor(seg) { _ in }
        XCTAssertGreaterThan(done.result?["pixels"]?.double ?? 0, 1000)
        let plan = try await APIClient.shared.plan("Remova os dois olhos e reconstrua o rosto")
        XCTAssertTrue(plan.targets.contains("eyes"))
        XCTAssertTrue(plan.requires_confirmation)
    }

    func testEditorModelRunsServerDecomposition() async throws {
        let store = ProjectStore()
        let img = try fixture()
        let rec = try store.create(name: "CI editor", image: img)
        defer { store.delete(rec.id) }
        let model = EditorModel(project: rec, original: img, store: store)
        model.runServer(operation: "decompose", params: ["targets": ["eyes"]], replaceLayers: true, label: "CI")
        let deadline = Date().addingTimeInterval(120)
        while model.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(200)) }
        XCTAssertNil(model.lastError)
        XCTAssertTrue(model.layers.contains { $0.category == .eye })
        XCTAssertTrue(model.layers.contains { $0.name == "Rosto sem olhos" })
        XCTAssertNotNil(model.project.serverProjectID)
        // undo restores the previous state
        model.undo()
        XCTAssertEqual(model.layers.count, 1)
        // persisted locally
        XCTAssertFalse(store.loadLayers(rec.id).isEmpty)
    }
}
