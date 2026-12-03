import XCTest

/// Phase 11.12 on the Mac: the live voice sheet, driven by the scripted fixture (`--live-capture-fixture`). There is no
/// microphone and no permission request in these runs: the fixture replays a timed transcript.
final class LiveVoiceUITests: XCTestCase {
    override func setUp() { super.setUp(); continueAfterFailure = false }

    @MainActor private func launch(_ fixture: String = "--live-capture-fixture", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--preview", fixture, "--live-capture-speed=4", "-appearance", "light"] + extra
        app.launch()
        return app
    }
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func str(_ e: XCUIElement) -> String { guard e.exists else { return "" }; let v = "\(e.value ?? "")"; return v.isEmpty ? e.label : v }
    private func count(_ app: XCUIApplication) -> Int { Int(element(app, "liveStoreTaskCount").label.components(separatedBy: ": ").last ?? "") ?? -1 }
    @MainActor private func eventually(_ timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if condition() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return condition()
    }
    /// Quick Add, then the microphone on its empty title.
    @MainActor private func openSheet(_ app: XCUIApplication) {
        _ = element(app, "quickAddMic").exists
        app.typeKey("n", modifierFlags: .command)
        let mic = element(app, "quickAddMic")
        XCTAssertTrue(mic.waitForExistence(timeout: 12), app.debugDescription)
        mic.click()
        XCTAssertTrue(element(app, "liveTitle").waitForExistence(timeout: 10), app.debugDescription)
    }
    @MainActor private func stopAndWait(_ app: XCUIApplication, cards: Int = 3) {
        XCTAssertTrue(element(app, "liveCard-1").waitForExistence(timeout: 10), app.debugDescription)
        element(app, "liveStop").click()
        XCTAssertTrue(element(app, "liveAdd").waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(eventually { self.element(app, "liveCard-\(cards)").exists }, app.debugDescription)
    }

    /// Acceptance 5: open the sheet, stop, Add 3, undo leaves 0 of them.
    @MainActor func testStopAddThreeAndUndo() {
        let app = launch(); defer { app.terminate() }
        XCTAssertTrue(element(app, "liveStoreTaskCount").waitForExistence(timeout: 12), app.debugDescription)
        let before = count(app)
        XCTAssertGreaterThanOrEqual(before, 0)
        openSheet(app)
        stopAndWait(app)
        XCTAssertEqual(element(app, "liveAdd").label, "Add 3 Tasks")
        element(app, "liveAdd").click()
        XCTAssertTrue(eventually { self.count(app) == before + 3 }, "after add: \(count(app)) vs \(before) + 3")
        XCTAssertFalse(element(app, "liveStop").exists)
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(eventually { self.count(app) == before }, "after undo: \(count(app)) vs \(before)")
    }

    /// Acceptance 3: with the model forced off the note shows, a dropped card is left out, Add commits the rest.
    @MainActor func testModelOffNoteAndDroppedCard() {
        let app = launch(extra: ["--brain-dump-no-model"]); defer { app.terminate() }
        XCTAssertTrue(element(app, "liveStoreTaskCount").waitForExistence(timeout: 12), app.debugDescription)
        let before = count(app)
        openSheet(app)
        stopAndWait(app)
        XCTAssertTrue(element(app, "liveTidyNote").waitForExistence(timeout: 5))
        XCTAssertTrue(str(element(app, "liveTidyNote")).contains("Split by pauses. Apple Intelligence is off"), str(element(app, "liveTidyNote")))
        element(app, "liveCardDrop-2").click()
        XCTAssertTrue(eventually { self.element(app, "liveAdd").label == "Add 2 Tasks" }, element(app, "liveAdd").label)
        element(app, "liveAdd").click()
        XCTAssertTrue(eventually { self.count(app) == before + 2 }, "after add: \(count(app)) vs \(before) + 2")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(eventually { self.count(app) == before })
    }

    /// Editing a card re-parses it: the new text is what gets added.
    @MainActor func testEditCard() {
        let app = launch(extra: ["--brain-dump-no-model"]); defer { app.terminate() }
        openSheet(app)
        stopAndWait(app)
        let text = element(app, "liveCardText-1")
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.click()
        let field = element(app, "liveCardEdit-1")
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        field.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Water the plants friday p2")
        let typed = str(field)
        app.typeKey(.return, modifierFlags: [])
        _ = eventually { self.str(self.element(app, "liveCardText-1")).hasPrefix("Water the plants") }
        XCTAssertTrue(str(element(app, "liveCardText-1")).hasPrefix("Water the plants"), "text=[\(str(element(app, "liveCardText-1")))] edit exists=\(element(app, "liveCardEdit-1").exists) typed=[\(typed)] state=\(app.state.rawValue) add=\(element(app, "liveAdd").exists) c1=\(element(app, "liveCard-1").exists) title=\(str(element(app, "liveTitle")))")
        XCTAssertTrue(element(app, "liveCard-1").exists)
    }

    /// Acceptance 6: each new card is announced once, in the spoken form.
    @MainActor func testAnnouncementText() {
        let app = launch(); defer { app.terminate() }
        openSheet(app)
        XCTAssertTrue(eventually(12) { self.str(self.element(app, "liveAnnouncement")).hasPrefix("Task 1 added to the list, ") }, str(element(app, "liveAnnouncement")))
        XCTAssertTrue(str(element(app, "liveAnnouncement")).contains("Call the plumber"))
    }

    /// Speech assets missing and permission denied: one line, a way forward, no dead end.
    @MainActor func testAssetsMissing() {
        let assets = launch("--live-capture-fixture=assets"); defer { assets.terminate() }
        openSheet(assets)
        XCTAssertTrue(element(assets, "liveAssetsMissing").waitForExistence(timeout: 5))
        XCTAssertTrue(element(assets, "liveDownload").exists); XCTAssertTrue(element(assets, "liveTypeInstead").exists)
    }
    @MainActor func testPermissionDenied() {
        let denied = launch("--live-capture-fixture=denied"); defer { denied.terminate() }
        openSheet(denied)
        XCTAssertTrue(element(denied, "livePermissionDenied").waitForExistence(timeout: 5))
        XCTAssertTrue(element(denied, "liveOpenSettings").exists); XCTAssertTrue(element(denied, "liveTypeInstead").exists)
    }

    /// Silence: the hint after the hint delay.
    @MainActor func testSilenceHint() {
        let app = launch("--live-capture-fixture=silence", extra: ["--live-capture-hint-after=2"]); defer { app.terminate() }
        openSheet(app)
        XCTAssertTrue(element(app, "liveSilenceHint").waitForExistence(timeout: 10), app.debugDescription)
    }
}
