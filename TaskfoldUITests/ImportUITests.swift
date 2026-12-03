import XCTest
import AppKit

/// Phase 11.9 on the Mac: the import sheet with Things, TickTick and Reminders, driven through the DEBUG fixtures
/// (`--import-fixture=things|ticktick|reminders`, fictional data). Nothing here reaches the real Things, Reminders or
/// EventKit, and nothing can raise a permission dialog: without a fixture flag the readers refuse.
/// Needs an unlocked Mac with accessibility granted to the test runner.
final class ImportUITests: XCTestCase {
    override func setUp() { super.setUp(); continueAfterFailure = false }

    @MainActor private func launch(_ source: String, fail: String? = nil, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--preview", "--import-fixture=" + source] + (fail.map { ["--import-fixture-fail=" + $0] } ?? []) + extra
        // Captures are light unless the run sets TEST_RUNNER_TF_DARK=1, whatever the Mac's own appearance is.
        app.launchArguments += ["-appearance", ProcessInfo.processInfo.environment["TF_DARK"] == "1" ? "dark" : "light"]
        app.launch()
        return app
    }
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor private func openImport(_ app: XCUIApplication) {
        app.menuBars.menuBarItems["File"].click()
        app.menuBars.menuBarItems["File"].menus.menuItems["Import…"].click()
        XCTAssertTrue(element(app, "importSheetTitle").waitForExistence(timeout: 12), app.debugDescription)
    }
    @MainActor private func eventually(_ timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if condition() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return condition()
    }
    private func text(_ app: XCUIApplication, _ string: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", string, string)).firstMatch
    }
    private func str(_ e: XCUIElement) -> String { let v = "\(e.value ?? "")"; return v.isEmpty ? e.label : v }
    private func storeCount(_ app: XCUIApplication) -> Int { Int("\(element(app, "importStoreTaskCount").value ?? "-1")") ?? -1 }
    /// The count on the row "In X, In Taskfold", given as "From, To".
    private func rowValue(_ app: XCUIApplication, _ pair: String) -> Int? {
        let parts = pair.components(separatedBy: ", ")
        for index in 0..<40 {
            let from = element(app, "importRowFrom-\(index)")
            guard from.exists else { continue }
            if str(from) == parts[0], str(element(app, "importRowTo-\(index)")) == parts[1] { return Int(str(element(app, "importRowCount-\(index)"))) }
        }
        return nil
    }
    private func summaryCounts(_ app: XCUIApplication) -> (tasks: Int, subtasks: Int) {
        let text = str(element(app, "importSummary"))
        func number(_ pattern: String) -> Int {
            guard let match = text.range(of: pattern, options: .regularExpression) else { return 0 }
            return Int(text[match].prefix { $0.isNumber }) ?? 0
        }
        return (number(#"\d+ tasks?\b"#), number(#"\d+ subtasks?\b"#))
    }
    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        // The sheet is wider than its Settings window, so the sheet itself is what gets captured.
        let sheet = app.sheets.firstMatch
        let image = XCTAttachment(screenshot: sheet.exists ? sheet.screenshot() : app.windows.firstMatch.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
    }

    /// Preview, import, Undo, import again, then a re-import in a fresh sheet adds nothing.
    /// The button counts what the summary calls tasks and names the subtasks that come with them. The store gains both.
    @MainActor private func runCycle(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element(app, "importSummary").waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
        let before = storeCount(app)
        XCTAssertGreaterThanOrEqual(before, 0)
        let counts = summaryCounts(app)
        let added = counts.tasks + counts.subtasks
        XCTAssertGreaterThan(added, 0, file: file, line: line)
        let button = element(app, "importButton")
        let expectedLabel = "Import \(counts.tasks) Tasks" + (counts.subtasks > 0 ? " and \(counts.subtasks) Subtask" + (counts.subtasks == 1 ? "" : "s") : "")
        XCTAssertEqual(button.label, expectedLabel, file: file, line: line)
        XCTAssertTrue(button.isEnabled, file: file, line: line)
        button.click()
        XCTAssertTrue(element(app, "importDone").waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
        let doneText = str(element(app, "importDone"))
        XCTAssertTrue(doneText.contains("Added \(counts.tasks) tasks") && (counts.subtasks == 0 || doneText.contains("\(counts.subtasks) subtask")), "done text: \(doneText)", file: file, line: line)
        XCTAssertTrue(eventually { self.storeCount(app) == before + added }, "after import: \(storeCount(app)) vs \(before) + \(added)", file: file, line: line)
        shot(app, "done")
        // One Undo removes all of it.
        element(app, "importUndo").click()
        XCTAssertTrue(eventually { self.storeCount(app) == before }, "after undo: \(storeCount(app)) vs \(before)", file: file, line: line)
        XCTAssertTrue(element(app, "importSummary").waitForExistence(timeout: 8), file: file, line: line)
        XCTAssertFalse(element(app, "importAlready").exists, "after Undo nothing counts as imported", file: file, line: line)
        // Import again, then re-open the sheet: nothing new.
        element(app, "importButton").click()
        XCTAssertTrue(element(app, "importDone").waitForExistence(timeout: 12), file: file, line: line)
        XCTAssertTrue(eventually { self.storeCount(app) == before + added }, file: file, line: line)
        element(app, "importDoneButton").click()
        XCTAssertTrue(eventually { !self.element(app, "importSheetTitle").exists }, file: file, line: line)
        openImport(app)
        let already = element(app, "importAlready")
        XCTAssertTrue(already.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
        XCTAssertTrue(str(already).hasSuffix("already imported"), str(already), file: file, line: line)
        XCTAssertEqual(Int(str(already).split(separator: " ").first ?? ""), added, file: file, line: line)
        XCTAssertFalse(element(app, "importButton").isEnabled, "re-import has nothing to add", file: file, line: line)
        XCTAssertEqual(element(app, "importButton").label, "Import 0 Tasks", file: file, line: line)
        XCTAssertEqual(storeCount(app), before + added, "re-import adds 0", file: file, line: line)
        shot(app, "reimport")
    }

    // MARK: Things

    @MainActor func testThingsPreviewImportUndoAndReimport() throws {
        let app = launch("things", extra: ["--open-settings=account"]); defer { app.terminate() }
        openImport(app)
        XCTAssertTrue(element(app, "importSummary").waitForExistence(timeout: 12))
        // Fixture: 11 open to-dos, 3 checklist items, 3 areas, 3 projects, 4 tags and the label.
        let summary = str(element(app, "importSummary"))
        XCTAssertTrue(summary.contains("11 tasks") && summary.contains("3 areas"), "label=[\(summary)] value=[\(element(app, "importSummary").value ?? "")] \(element(app, "importSummary").debugDescription)")
        XCTAssertEqual(element(app, "importSource-things").label, "Things")
        XCTAssertTrue(text(app, "In Things").exists)
        XCTAssertEqual(rowValue(app, "Areas, Projects"), 3)
        XCTAssertEqual(rowValue(app, "To-dos, Tasks"), 11)
        XCTAssertTrue(element(app, "importNeedsALook").exists, "the repeat rules Things doesn't expose are listed")
        XCTAssertTrue(text(app, "Water the plants").exists)
        XCTAssertTrue(element(app, "importOptionLabel").exists && element(app, "importOptionLogbook").exists)
        XCTAssertEqual("\(element(app, "importOptionLabel").value ?? "")", "1")
        XCTAssertEqual("\(element(app, "importOptionLogbook").value ?? "")", "0")
        shot(app, "things-preview")
        // The Logbook option reads again and adds its two completed to-dos.
        element(app, "importOptionLogbook").click()
        XCTAssertTrue(eventually { self.str(element(app, "importSummary")).contains("13 tasks") }, str(element(app, "importSummary")))
        element(app, "importOptionLogbook").click()
        XCTAssertTrue(eventually { self.str(element(app, "importSummary")).contains("11 tasks") })
        runCycle(app)
    }

    @MainActor func testThingsErrorStates() throws {
        for (fail, id, words) in [("not-installed", "importProblem-things-not-installed", "isn’t installed"),
                                  ("not-running", "importProblem-things-not-running", "Open Things and keep it open while importing."),
                                  ("not-allowed", "importProblem-things-not-allowed", "Privacy & Security ▸ Automation")] {
            let app = launch("things", fail: fail, extra: ["--open-settings=account"])
            openImport(app)
            XCTAssertTrue(element(app, id).waitForExistence(timeout: 12), "\(fail): \(app.debugDescription)")
            XCTAssertTrue(text(app, words).exists, fail)
            XCTAssertTrue(element(app, "importTryAgain").exists)
            XCTAssertFalse(element(app, "importButton").isEnabled, "nothing to import while Things can't be read")
            shot(app, "things-" + fail)
            app.terminate()
        }
    }

    // MARK: TickTick

    @MainActor func testTickTickPreviewImportUndoAndReimport() throws {
        let app = launch("ticktick", extra: ["--open-settings=account"]); defer { app.terminate() }
        openImport(app)
        XCTAssertTrue(element(app, "importSummary").waitForExistence(timeout: 12))
        XCTAssertTrue(text(app, "In TickTick").exists)
        XCTAssertGreaterThan(rowValue(app, "Folders, Projects") ?? 0, 0)
        XCTAssertGreaterThan(rowValue(app, "Tasks, Tasks") ?? 0, 0)
        // Every 3rd weekday: not expressible, so it is listed and kept in the notes.
        XCTAssertTrue(element(app, "importNeedsALook").exists)
        XCTAssertTrue(text(app, "Water the plants").exists)
        XCTAssertTrue(text(app, "Habits aren’t imported").exists || text(app, "Habits aren't imported").exists)
        shot(app, "ticktick-preview")
        runCycle(app)
    }

    @MainActor func testTickTickErrorStates() throws {
        var app = launch("ticktick", fail: "bad-csv", extra: ["--open-settings=account"])
        openImport(app)
        XCTAssertTrue(element(app, "importProblem-ticktick").waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(text(app, "This isn’t a TickTick backup file.").exists)
        let detail = element(app, "importProblemDetail")
        XCTAssertTrue(detail.exists)
        XCTAssertTrue("\(detail.value ?? detail.label)".contains("Line 5"), "\(detail.value ?? detail.label)")
        XCTAssertFalse(element(app, "importButton").isEnabled)
        shot(app, "ticktick-bad-file")
        app.terminate()
        app = launch("ticktick", fail: "unreadable", extra: ["--open-settings=account"])
        openImport(app)
        XCTAssertTrue(element(app, "importProblem-unreadable").waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(element(app, "importChooseFile").exists)
        app.terminate()
    }

    // MARK: Reminders

    @MainActor func testRemindersPreviewListPickerImportUndoAndReimport() throws {
        let app = launch("reminders", extra: ["--open-settings=account"]); defer { app.terminate() }
        openImport(app)
        XCTAssertTrue(element(app, "importSummary").waitForExistence(timeout: 12))
        XCTAssertTrue(text(app, "In Reminders").exists)
        for list in ["L1", "L2", "L3"] { XCTAssertEqual("\(element(app, "importList-" + list).value ?? "")", "1", "all lists start ticked") }
        let all = str(element(app, "importSummary"))
        // Unticking a list leaves it out of the preview.
        element(app, "importList-L3").click()
        XCTAssertTrue(eventually { self.str(element(app, "importSummary")) != all })
        element(app, "importList-L3").click()
        XCTAssertTrue(eventually { self.str(element(app, "importSummary")) == all })
        XCTAssertTrue(element(app, "importNeedsALook").exists, "the second-and-third-weekday monthly rule can't be expressed")
        XCTAssertEqual("\(element(app, "importOptionMarkDone").value ?? "")", "0", "Reminders are not changed by default")
        shot(app, "reminders-preview")
        runCycle(app)
        XCTAssertFalse(element(app, "importMarkedDone").exists, "nothing was marked done")
    }

    @MainActor func testRemindersMarkDoneOptionIsAnExplicitChoice() throws {
        let app = launch("reminders", extra: ["--open-settings=account"]); defer { app.terminate() }
        openImport(app)
        XCTAssertTrue(element(app, "importSummary").waitForExistence(timeout: 12))
        element(app, "importOptionMarkDone").click()
        XCTAssertTrue(eventually { "\(self.element(app, "importOptionMarkDone").value ?? "")" == "1" }, "toggle value \(self.element(app, "importOptionMarkDone").value ?? "nil")")
        element(app, "importButton").click()
        XCTAssertTrue(element(app, "importDone").waitForExistence(timeout: 12))
        XCTAssertTrue(text(app, "marked done in Reminders").waitForExistence(timeout: 6), element(app, "importDone").debugDescription + (element(app, "importMessage").exists ? str(element(app, "importMessage")) : ""))
    }

    @MainActor func testRemindersAccessStates() throws {
        var app = launch("reminders", fail: "denied", extra: ["--open-settings=account"])
        openImport(app)
        XCTAssertTrue(element(app, "importProblem-reminders").waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(text(app, "Privacy & Security ▸ Reminders").exists)
        XCTAssertFalse(element(app, "importButton").isEnabled)
        shot(app, "reminders-denied")
        app.terminate()
        app = launch("reminders", fail: "not-asked", extra: ["--open-settings=account"])
        openImport(app)
        XCTAssertTrue(element(app, "importProblem-reminders").waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(element(app, "importAllow").label, "Allow…")
        app.terminate()
    }

    // MARK: Without a fixture

    /// A test launch that did not ask for a fixture can never reach the real apps: the reader refuses.
    @MainActor func testWithoutAFixtureTheReadersRefuse() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--preview", "--open-settings=account", "--open-import"]
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(element(app, "importSheetTitle").waitForExistence(timeout: 12), app.debugDescription)
        element(app, "importSource-things").click()
        XCTAssertTrue(element(app, "importProblem-unavailable").waitForExistence(timeout: 8), app.debugDescription)
        element(app, "importSource-reminders").click()
        XCTAssertTrue(element(app, "importProblem-reminders").waitForExistence(timeout: 8), app.debugDescription)
    }
}
