import XCTest

/// Tests UI essentiels. L'application est lancée avec `--ui-tests` :
/// base temporaire, secrets en mémoire, aucune connexion réseau, messages de démonstration.
@MainActor
final class TextuelUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-tests"]
        app.launch()
    }

    func testReadingContractThenPlainTextWithoutClickableLinks() throws {
        let list = app.descendants(matching: .any)["messageList"]
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        app.staticTexts["Rapport confidentiel"].firstMatch.click()
        let accept = app.buttons["reader.acceptContract"]
        XCTAssertTrue(accept.waitForExistence(timeout: 5), "Le contrat de lecture précède l'affichage")
        XCTAssertTrue(app.staticTexts["Ce message sera affiché en texte brut. Aucune ressource distante ne sera chargée."].exists)
        accept.click()
        let body = app.textViews["reader.body"]
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        let text = body.value as? String ?? ""
        XCTAssertTrue(text.contains("Le rapport est disponible"))
        XCTAssertFalse(text.contains("<script"))
        XCTAssertEqual(body.links.count, 0, "Aucun lien cliquable dans le corps")
        XCTAssertTrue(app.buttons["Révéler la destination"].firstMatch.exists)
    }

    func testComposerHasNoAttachmentControl() throws {
        app.typeKey("n", modifierFlags: .command)
        let bodyEditor = app.textViews["composer.body"]
        XCTAssertTrue(bodyEditor.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'joindre' OR label CONTAINS[c] 'attach' OR label CONTAINS[c] 'pièce'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["composer.send"].exists)
    }

    func testKeyboardShortcutsExistInMenus() throws {
        let menuBar = app.menuBars.firstMatch
        menuBar.menuBarItems["Message"].click()
        XCTAssertTrue(menuBar.menuItems["Révéler la destination du lien"].exists)
        XCTAssertTrue(menuBar.menuItems["Répondre à tous"].exists)
        app.typeKey(.escape, modifierFlags: [])
    }
}
