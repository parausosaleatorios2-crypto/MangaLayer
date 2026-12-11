import XCTest

/// Drives the real app UI: onboarding, tabs, editor tools, tap selection, layer extraction,
/// layer panel, undo and export. Screenshots go to the xcresult and, when
/// ML_SHOTS is set, to that folder (CI uploads them).
final class MangaLayerUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let dir = ProcessInfo.processInfo.environment["ML_SHOTS"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    func testOnboardingAndNavigation() {
        let app = XCUIApplication()
        app.launchArguments = ["-mlResetOnboarding"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Decomponha ilustrações"].waitForExistence(timeout: 10))
        shot(app, "01_onboarding")
        app.buttons["Continuar"].tap()
        app.buttons["Continuar"].tap()
        XCTAssertTrue(app.buttons["Começar"].waitForExistence(timeout: 5))
        app.buttons["Começar"].tap()
        XCTAssertTrue(app.staticTexts["MangaLayer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Predefinições de decomposição"].exists)
        shot(app, "02_home")
        app.tabBars.buttons["Projetos"].tap()
        XCTAssertTrue(app.navigationBars["Projetos"].waitForExistence(timeout: 5))
        shot(app, "03_projects")
        app.tabBars.buttons["Ajustes"].tap()
        XCTAssertTrue(app.buttons["Testar conexão"].waitForExistence(timeout: 5))
        shot(app, "04_settings")
        app.buttons["Testar conexão"].tap()
        // without a configured server the app must explain what to do, not crash
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'Configure'")).firstMatch.waitForExistence(timeout: 10))
        app.tabBars.buttons["Início"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Novo projeto")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Novo projeto"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Fotos"].exists && app.buttons["Arquivos"].exists)
        shot(app, "05_new_project")
        app.buttons["Fechar"].tap()
    }

    func testEditorSelectExtractUndoExport() {
        let app = XCUIApplication()
        app.launchArguments = ["-mlDemo"]
        app.launch()
        // editor opens with the AI analysis sheet
        XCTAssertTrue(app.navigationBars["Análise de IA"].waitForExistence(timeout: 15))
        shot(app, "06_analysis_sheet")
        app.buttons["Fechar"].tap()
        XCTAssertTrue(app.staticTexts["Projeto de exemplo"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["1 camadas • 512×512"].exists)
        shot(app, "07_editor")

        // Tap-select a region with the on-device engine (canvas centre lies on the character)
        app.buttons["Toque IA"].tap()
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.34)).tap()
        XCTAssertTrue(app.buttons["Extrair"].waitForExistence(timeout: 10), "selection bar should appear after a tap")
        shot(app, "08_tap_selection")
        app.buttons["Expandir"].tap()
        app.buttons["Extrair"].tap()
        XCTAssertTrue(app.alerts["Extrair seleção"].waitForExistence(timeout: 5))
        app.alerts.textFields.firstMatch.typeText("Pele do rosto")
        app.alerts.buttons["Só extrair"].tap()
        XCTAssertTrue(app.staticTexts["2 camadas • 512×512"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Pele do rosto"].waitForExistence(timeout: 5))
        shot(app, "09_layer_extracted")

        // brush tool shows the size slider
        app.buttons["Pincel"].tap()
        XCTAssertTrue(app.sliders.firstMatch.waitForExistence(timeout: 3))
        // undo removes the extraction
        app.buttons["Desfazer"].tap()
        XCTAssertTrue(app.staticTexts["1 camadas • 512×512"].waitForExistence(timeout: 5))
        app.buttons["Refazer"].tap()
        XCTAssertTrue(app.staticTexts["2 camadas • 512×512"].waitForExistence(timeout: 5))

        // export: PSD + PNG + manifest packaged as ZIP -> share sheet
        app.buttons["Exportar"].tap()
        XCTAssertTrue(app.navigationBars["Exportar"].waitForExistence(timeout: 5))
        shot(app, "10_export")
        app.buttons["Exportar 2 camadas"].tap()
        let share = app.otherElements["ActivityListView"]
        XCTAssertTrue(share.waitForExistence(timeout: 20) || app.navigationBars["UIActivityContentView"].waitForExistence(timeout: 5),
                      "share sheet with the exported ZIP should appear")
        shot(app, "11_share_sheet")
    }
}
