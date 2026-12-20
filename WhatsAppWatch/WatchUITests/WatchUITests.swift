import XCTest

/// Walks through the watch app on a simulator against a demo bridge (no real WhatsApp account).
/// The bridge must be logged out before the run: test1 does the login itself.
final class WatchUITests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        app.launchArguments = ["-WA_URL", "http://127.0.0.1:8787", "-WA_TOKEN", "ci-demo-token-0123456789"]
        app.launch()
    }

    func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    /// Scrolls down until the element can be tapped.
    func reach(_ e: XCUIElement, _ swipes: Int = 8) {
        XCTAssertTrue(e.waitForExistence(timeout: 20), "no \(e)\n\(app.debugDescription)")
        for _ in 0..<swipes where !e.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(e.isHittable, "cannot reach \(e)\n\(app.debugDescription)")
    }

    func openAnna() {
        let chats = app.buttons["Чаты"]
        reach(chats); chats.tap()
        let anna = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Анна'")).firstMatch
        reach(anna); anna.tap()
        XCTAssertTrue(app.staticTexts["Отлично, жду"].waitForExistence(timeout: 15), app.debugDescription)
    }

    func back() { app.navigationBars.buttons.firstMatch.tap(); sleep(1) }

    /// One unbroken walk at a readable pace, for the demo video.
    func testTour() {
        sleep(3)
        let show = app.buttons["Показать QR"]
        reach(show); show.tap()
        XCTAssertTrue(app.images["qr"].waitForExistence(timeout: 20)); sleep(4); shot("tour-qr")
        let scanned = app.buttons["Демо: отсканировал"]
        reach(scanned); sleep(1); scanned.tap()
        let contacts = app.buttons["Контакты"]
        reach(contacts); sleep(2); contacts.tap(); sleep(3); shot("tour-contacts")
        back()
        openAnna(); sleep(2)
        let field = app.textFields.firstMatch
        reach(field); field.tap(); sleep(2)
        app.typeText("Privet"); sleep(1)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["Privet"].waitForExistence(timeout: 20)); sleep(5)
        let mic = app.buttons["Голосовое"]
        reach(mic); mic.tap(); sleep(5)
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Стоп и отправить'")).firstMatch.tap()
        sleep(6); shot("tour-end")
    }

    func test1LoginByQR() {
        let show = app.buttons["Показать QR"]
        reach(show); show.tap()
        let qr = app.images["qr"]
        XCTAssertTrue(qr.waitForExistence(timeout: 20), app.debugDescription)
        sleep(1); shot("1-qr")
        let screen = app.windows.firstMatch.frame
        XCTAssertTrue(screen.contains(qr.frame), "QR \(qr.frame) does not fit \(screen)")
        let scanned = app.buttons["Демо: отсканировал"]
        reach(scanned); scanned.tap()
        XCTAssertTrue(app.buttons["Чаты"].waitForExistence(timeout: 20), app.debugDescription)
        shot("2-menu")
    }

    func test2ChatsAndMessages() {
        let chats = app.buttons["Чаты"]
        reach(chats); chats.tap()
        sleep(2); shot("3-chats")
        app.terminate(); app.launch()
        openAnna()
        sleep(1); shot("4-chat")
    }

    func test3Contacts() {
        let contacts = app.buttons["Контакты"]
        reach(contacts); contacts.tap()
        let max = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Максим'")).firstMatch
        reach(max); shot("5-contacts")
        max.tap()
        XCTAssertTrue(app.staticTexts["Отправил на почту"].waitForExistence(timeout: 15), app.debugDescription)
    }

    func test4SendVoice() {
        openAnna()
        let mic = app.buttons["Голосовое"]
        reach(mic); mic.tap()
        let stop = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Стоп и отправить'")).firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 15), app.debugDescription)
        sleep(4); shot("6-recording")
        stop.tap()
        let sent = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH '🎤 Голосовое сообщение'")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 20), app.debugDescription)
        shot("7-voice-sent")
    }

    func test5SendText() {
        openAnna()
        let field = app.textFields.firstMatch
        reach(field); field.tap()
        sleep(3); shot("8-text-input")
        print("INPUT SCREEN\n\(app.debugDescription)")
        app.typeText("Privet")
        shot("9-typed")
        let done = app.buttons.matching(NSPredicate(format: "label IN {'Done', 'Готово', 'Send', 'Отправить'}")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 10), app.debugDescription)
        done.tap()
        XCTAssertTrue(app.staticTexts["Privet"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Получил, спасибо! (автоответ демо)"].waitForExistence(timeout: 20), app.debugDescription)
        sleep(1); shot("10-text-sent")
    }
}
