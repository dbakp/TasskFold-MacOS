import XCTest
import AppKit
import PDFKit
import Darwin

extension XCUIApplication {
    /// Static text by what it displays. Row titles carry a `title-<id>` identifier and macOS 27 reports their text as the value, so the plain subscript no longer finds them.
    /// A static text showing `text`. A task row's title text is spoken as "title, due …, in Project", so the row matches by its title prefix too.
    /// Chooses a menu bar command (tools moved from the sidebar and toolbar into the menu bar, design review mac-r1).
    func menuCommand(_ menu: String, _ item: String) {
        menuBars.menuBarItems[menu].click()
        let command = menuBars.menuItems[item]
        _ = command.waitForExistence(timeout: 5)
        command.click()
    }
    /// The Day header's single "Schedule" menu (one row since the polish pass) holds Schedule a task…, Show all-day, layout and settings.
    var plannerScheduleMenu: XCUIElement { descendants(matching: .any)["plannerScheduleMenu"].firstMatch }
    func plannerMenuCommand(_ id: String) {
        _ = plannerScheduleMenu.waitForExistence(timeout: 10)
        plannerScheduleMenu.click()
        let item = menuItems[id]
        _ = item.waitForExistence(timeout: 5)
        item.click()
    }
    /// Polls (no sleeping a fixed time) until the element's label equals `text`.
    func eventuallyLabel(_ element: XCUIElement, _ text: String, timeout: TimeInterval = 5) -> Bool {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", text), object: element)
        return XCTWaiter.wait(for: [done], timeout: timeout) == .completed
    }
    /// The Overdue header exposes one element that spans the whole row (hovering the header, or after a drag, widens it from the label to 720 pt),
    /// but only the label is the button, so the element's centre is the empty spacer. Click inside the label, 24 pt from the left edge.
    func clickOverdueToggle() {
        let toggle = buttons["overdueToggle"]
        _ = toggle.waitForExistence(timeout: 5)
        toggle.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 24, dy: 8)).click()
    }
    /// Polls `condition` (no fixed sleep) until it holds or `timeout` passes.
    func waitUntil(timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) -> Bool {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        return XCTWaiter.wait(for: [done], timeout: timeout) == .completed
    }
    func textNamed(_ text: String) -> XCUIElement {
        staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@ OR value BEGINSWITH %@ OR label BEGINSWITH %@", text, text, text + ", ", text + ", ")).firstMatch
    }
}

extension XCUIElement {
    /// macOS 27 exposes SwiftUI `Text` through the accessibility value instead of the label, so read whichever is populated.
    var shownText: String { if let value = value as? String, !value.isEmpty { return value }; return label }
}

extension TaskfoldMacUITests {
    @MainActor private func outputTables() throws -> NSDictionary {
        let cache = URL(fileURLWithPath: "/Users/" + NSUserName()).appendingPathComponent("Library/Containers/com.dbakp.taskfold.mac.workflowteststeameditbridge/Data/Library/Application Support/Taskfold/ui-testing.json")
        return try XCTUnwrap((JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as? NSDictionary)?["tables"] as? NSDictionary)
    }
    @MainActor private func outputFront(_ app: XCUIApplication) -> XCUIElement {
        app.sheets.count > 0 ? app.sheets.element(boundBy: app.sheets.count - 1) : app.windows.firstMatch
    }
    @MainActor private func outputReveal(_ control: XCUIElement, _ app: XCUIApplication) {
        for _ in 0..<15 where !control.isHittable { outputFront(app).scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -280) }
        XCTAssertTrue(control.exists && control.isHittable, app.debugDescription)
    }
    @MainActor private func outputStart(_ app: XCUIApplication, longNotes: Bool, race: String? = nil, pinned: Bool = false) throws {
        guard ["com.dbakp.taskfold.mac.workflowteststeameditbridge.runner", "com.dbakp.taskfold.mac.workflowteststeameditbridge.runner.xctrunner"].contains(Bundle.main.bundleIdentifier ?? "") else { throw XCTSkip("Reserved isolated host required") }
        continueAfterFailure = false
        app.launchArguments = ["--uitesting", "--workflow-fixture", "--task-heading-fixture", "-localMode", "YES", "-appearance", "light"]
        app.launchArguments += longNotes ? ["--print-output-fixture"] : ["--heading-progress-fixture", "--heading-planner-fixture"]
        if pinned { app.launchArguments.append("--pinned-output-fixture") }
        if let race { app.launchArguments.append("--task-output-race-" + race) }
        try launchHeadingWorkspace(app)
        let today = app.textNamed("Today").firstMatch; XCTAssertTrue(today.waitForExistence(timeout: 15), app.debugDescription); today.click()
        if pinned {
            app.menuCommand("Window", "Pinned Notes")
            let note = app.buttons["pinnedNote-f1810000-0000-4000-8000-000000000001"]
            XCTAssertTrue(note.waitForExistence(timeout: 8), app.debugDescription); note.click()
            let printNote = app.buttons["printPinnedNote"]; outputReveal(printNote, app); printNote.click()
        } else if longNotes {
            app.menuBars.menuBarItems["File"].click()
            let command = app.menuItems["Print or Export…"]
            XCTAssertTrue(command.waitForExistence(timeout: 5)); XCTAssertTrue(command.isEnabled); command.click()
        } else {
            let menu = app.menuButtons["viewOptionsMenu"].firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 10), app.debugDescription); menu.click()
            let command = app.menuItems["openPrintReview"]
            XCTAssertTrue(command.waitForExistence(timeout: 5), app.debugDescription); command.click()
        }
        let ready = app.staticTexts["printPageCount"].waitForExistence(timeout: 15)
        if !ready {
            let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            image.name = "Print preview did not become ready"; image.lifetime = .keepAlways; add(image)
        }
        XCTAssertTrue(ready, "The actual print preview must finish preparing")
    }
    @MainActor private func outputSave(_ button: String, suffix: String, _ app: XCUIApplication) throws -> URL {
        let control = app.buttons[button]; outputReveal(control, app); control.click()
        let panel = app.sheets["save-panel"], save = panel.buttons["OKButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), app.debugDescription)
        let file = URL(fileURLWithPath: "/tmp/taskfold-output-proof-" + UUID().uuidString.lowercased() + "." + suffix)
        let name = panel.textFields["saveAsNameTextField"]; name.click(); name.typeKey("a", modifierFlags: .command); name.typeText(file.lastPathComponent)
        app.typeKey("g", modifierFlags: [.command, .shift])
        let location = outputFront(app).textFields.firstMatch; XCTAssertTrue(location.waitForExistence(timeout: 5))
        location.click(); location.typeKey("a", modifierFlags: .command); location.typeText("/tmp"); location.typeKey(.return, modifierFlags: [])
        save.click()
        let written = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: file.path) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [written], timeout: 15), .completed)
        return file
    }
    /// The sidebar profile row (seeded fixture profile, no session, no network): name and email beside the avatar, the account menu
    /// and the tools menu on the same row, with initials when there is no photo and the photo when there is one.
    @MainActor func testSidebarProfileRowShowsNameEmailAvatarAndMenus() throws {
        func launch(photo: String?) -> XCUIApplication {
            let app = XCUIApplication()
            app.launchArguments = ["--uitesting", "--preview", "--section=today", "--appearance=light", "-localMode", "YES",
                                   "--preview-profile-name=Ada Lovelace", "--preview-profile-email=ada.lovelace@example.com"]
            if let photo { app.launchArguments.append("--preview-profile-photo=" + photo) }
            app.launch()
            return app
        }
        let initials = launch(photo: nil)
        let menu = initials.menuButtons["accountMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 15), initials.debugDescription)
        // macOS exposes a menu button's spoken name as its title, not its label.
        XCTAssertTrue(menu.title.contains("Ada Lovelace"), menu.debugDescription)
        XCTAssertTrue(menu.title.contains("ada.lovelace@example.com"), menu.title)
        XCTAssertEqual(menu.value as? String, "Initials AL")
        let tools = initials.menuButtons["sidebarTools"].firstMatch
        XCTAssertTrue(tools.exists, "The tools menu stays on the profile row")
        XCTAssertEqual(menu.frame.midY, tools.frame.midY, accuracy: 3, "Both controls are centred on the row")
        XCTAssertLessThan(menu.frame.maxX, tools.frame.minX + 1, "The account menu does not run under the tools menu")
        initials.terminate()
        if let photo = ProcessInfo.processInfo.environment["TASKFOLD_PROFILE_FIXTURE_PHOTO"] {
            let withPhoto = launch(photo: photo)
            let photoMenu = withPhoto.menuButtons["accountMenu"].firstMatch
            XCTAssertTrue(photoMenu.waitForExistence(timeout: 15))
            XCTAssertEqual(photoMenu.value as? String, "Photo")
            withPhoto.terminate()
        }
    }
    @MainActor func testTaskCSVActualSaveOptionsCancelAndColdReturn() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try outputStart(app, longNotes: false)
        let before = try outputTables()
        app.buttons["openTaskCSV"].click()
        let count = app.staticTexts["csvRowCount"]; XCTAssertTrue(count.waitForExistence(timeout: 10))
        XCTAssertEqual(count.value as? String ?? count.label, "4 rows · CSV")
        let file = try outputSave("saveTaskCSV", suffix: "csv", app)
        let bytes = try Data(contentsOf: file), text = String(decoding: bytes, as: UTF8.self)
        XCTAssertTrue(text.contains("taskfold-task-rows-v1")); XCTAssertTrue(text.contains("Launch context")); XCTAssertTrue(text.contains("Keep the work’s own notes."))
        XCTAssertFalse(text.contains("f1810000-0000-4000-8000-000000000001"))
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "public.comma-separated-values-text"); attachment.name = "Actual Mac task-row CSV"; attachment.lifetime = .keepAlways; add(attachment)
        app.switches["csvIncludeNotes"].click(); app.switches["csvIncludeChecklists"].click()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@ OR label == %@", "3 rows · CSV", "3 rows · CSV"), object: count)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        let reduced = try outputSave("saveTaskCSV", suffix: "csv", app)
        let trimmed = try Data(contentsOf: reduced); XCTAssertFalse(String(decoding: trimmed, as: UTF8.self).contains("Keep the work’s own notes."))
        let second = XCTAttachment(data: trimmed, uniformTypeIdentifier: "public.comma-separated-values-text"); second.name = "Actual Mac CSV without notes or checklists"; second.lifetime = .keepAlways; add(second)
        let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); image.name = "Mac task CSV review"; image.lifetime = .keepAlways; add(image)
        app.buttons["saveTaskCSV"].click(); let cancel = app.sheets["save-panel"].buttons["CancelButton"]; XCTAssertTrue(cancel.waitForExistence(timeout: 10)); cancel.click()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 10)); XCTAssertFalse(app.staticTexts["csvExportStatus"].exists); XCTAssertEqual(try outputTables(), before)
        app.buttons["closeTaskCSV"].click(); app.buttons["closePrintReview"].click()
        app.terminate(); app.launchArguments = ["--uitesting", "-localMode", "YES"]; try launchHeadingWorkspace(app); XCTAssertEqual(try outputTables(), before)
        // The outer acceptance driver removes only verified synthetic outputs. The UI runner has read access, not delete authority, for files saved by the host.
    }
    @MainActor func testTaskPDFActualSaveCompletePagesPrintCancelAndColdReturn() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try outputStart(app, longNotes: true)
        let before = try outputTables(), file = try outputSave("saveTaskPDF", suffix: "pdf", app)
        let bytes = try Data(contentsOf: file), pdf = try XCTUnwrap(PDFDocument(data: bytes)), text = try XCTUnwrap(pdf.string)
        XCTAssertGreaterThan(pdf.pageCount, 1); XCTAssertTrue(text.contains("FINAL-NATIVE-PRINT-INSTRUCTION")); XCTAssertTrue(text.contains("Design section 1")); XCTAssertTrue(text.contains("Design section 8"))
        for index in 0..<pdf.pageCount { let bounds = try XCTUnwrap(pdf.page(at: index)).bounds(for: .mediaBox); XCTAssertEqual(bounds.width, 595, accuracy: 1); XCTAssertEqual(bounds.height, 842, accuracy: 1) }
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf"); attachment.name = "Actual Mac complete A4 task PDF"; attachment.lifetime = .keepAlways; add(attachment)
        let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); image.name = "Mac PDF review"; image.lifetime = .keepAlways; add(image)
        app.buttons["printTaskPDF"].click()
        let cancel = app.windows.buttons["Cancel"].firstMatch; XCTAssertTrue(cancel.waitForExistence(timeout: 15), app.debugDescription); cancel.click()
        XCTAssertTrue(app.buttons["saveTaskPDF"].isHittable); XCTAssertEqual(try outputTables(), before)
        app.buttons["saveTaskPDF"].click(); let saveCancel = app.sheets["save-panel"].buttons["CancelButton"]; XCTAssertTrue(saveCancel.waitForExistence(timeout: 10)); saveCancel.click()
        XCTAssertTrue(saveCancel.waitForNonExistence(timeout: 10)); app.buttons["closePrintReview"].click()
        app.terminate(); app.launchArguments = ["--uitesting", "-localMode", "YES"]; try launchHeadingWorkspace(app); XCTAssertEqual(try outputTables(), before)
        // Verified synthetic output cleanup belongs to the outer acceptance driver.
    }
}

final class TaskfoldMacUITests: XCTestCase {
    @MainActor func testTeamOrganizationOverviewAndRoleScopedDetail() throws {
        let reserved = "com.dbakp.taskfold.mac.workflowteststeams"
        guard [reserved + ".uitests", reserved + ".runner"].contains(Bundle(for: Self.self).bundleIdentifier ?? "") else { throw XCTSkip("Reserved workflowteststeams Mac host required (the team overview fixture only exists in that isolated build)") }
        let app = XCUIApplication()
        app.launchArguments = ["--team-overview-testing"]
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.textNamed("A place for shared work").waitForExistence(timeout: 15))
        let overview = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        overview.name = "Mac team organization overview"; overview.lifetime = .keepAlways; add(overview)
        let team = app.descendants(matching: .any)["team-ea300000-0000-4000-8000-000000000002"].firstMatch
        XCTAssertTrue(team.waitForExistence(timeout: 5)); team.click()
        XCTAssertTrue(app.textNamed("Product design").waitForExistence(timeout: 10))
        XCTAssertTrue(app.textNamed("Launch planning").exists)
        XCTAssertTrue(app.textNamed("Your role: Owner").exists)
        XCTAssertTrue(app.textNamed("You").exists)
        let detail = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        detail.name = "Mac team organization detail"; detail.lifetime = .keepAlways; add(detail)
        app.buttons["Refresh teams"].click()
        XCTAssertTrue(app.textNamed("Product design").waitForExistence(timeout: 10))
    }

    @MainActor func testNormalQuitRetainsLatestInspectorEdit() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--quick-entry-fixture", "--section=inbox"]
        app.launch()
        defer { app.terminate() }
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        let name = "Quit retains estimate change"
        input.typeText(name + " ~25m")
        app.buttons["quickAddSubmit"].click()
        // The new task is selected, not opened; Return opens its details popover.
        XCTAssertTrue(app.textNamed(name).waitForExistence(timeout: 5)); openDetails(app)
        XCTAssertTrue(app.descendants(matching: .any)["taskDuration"].waitForExistence(timeout: 5))
        openChip(app, "taskDuration"); app.buttons["taskRemoveEstimate"].click()
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5), "Exercise normal Quit, not runner force termination")
        app.launchArguments = ["--uitesting", "--section=inbox"]
        app.launch()
        let row = app.textNamed(name).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.click()
        app.typeKey(.return, modifierFlags: [])
        XCTAssertEqual(app.textFields["taskTitle"].value as? String, name)
        XCTAssertFalse(app.descendants(matching: .any)["taskDuration"].exists)
    }

    @MainActor func testInspectorChipCanBeDeclinedBeforeApplyingTitle() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--quick-entry-fixture"]
        app.launch()
        defer { app.terminate() }
        app.typeKey("n", modifierFlags: .command)
        let capture = app.textFields["quickAdd"]
        XCTAssertTrue(capture.waitForExistence(timeout: 5))
        capture.typeText("Inspector keyboard regression")
        app.buttons["quickAddSubmit"].click()
        // The new task is selected; Return opens its details popover.
        sleep(1); app.typeKey(.return, modifierFlags: [])
        let title = app.textFields["taskTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.click(); app.typeKey("a", modifierFlags: .command)
        let raw = "Inspector keyboard regression ~25m"
        title.typeText(raw)
        let chip = app.buttons["decline-duration_minutes"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        app.typeKey(.tab, modifierFlags: [])
        XCTAssertTrue(chip.exists, "Tab must reach the chip before applying parsed values")
        app.typeKey(.delete, modifierFlags: [])
        let declined = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: chip)
        XCTAssertEqual(XCTWaiter.wait(for: [declined], timeout: 5), .completed)
        app.typeText(" retained")
        XCTAssertEqual(title.value as? String, raw + " retained")
        app.textViews["taskDescription"].click()
        // Leaving the title re-renders the inspector's title field for a moment; wait for it rather than reading it mid-refresh.
        XCTAssertTrue(app.waitUntil { title.exists && (title.value as? String) == raw + " retained" }, "The title keeps the declined words: \(String(describing: title.exists ? title.value : nil))")
        XCTAssertFalse(app.descendants(matching: .any)["taskDuration"].exists)
    }

    @MainActor func testCaptureChipKeyboardReturnKeepsEntireDraft() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--quick-entry-fixture"]
        app.launch()
        defer { app.terminate() }
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        let actions: [(String, XCUIKeyboardKey, Bool)] = [
            ("Delete", .delete, false),
            ("Space", .space, false),
            ("Escape", .escape, true)
        ]
        for (name, key, retainsChip) in actions {
            input.click()
            app.typeKey("a", modifierFlags: .command)
            app.typeKey(.delete, modifierFlags: [])
            let draft = "Keyboard \(name) preserves draft ~25m"
            input.typeText(draft)
            let chip = app.buttons["decline-duration_minutes"]
            XCTAssertTrue(chip.waitForExistence(timeout: 5))
            app.typeKey(.tab, modifierFlags: [])
            app.typeKey(key, modifierFlags: [])
            let chipState = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == %@", NSNumber(value: retainsChip)), object: chip)
            XCTAssertEqual(XCTWaiter.wait(for: [chipState], timeout: 5), .completed, name)
            app.typeText(" continued")
            XCTAssertEqual(input.value as? String, draft + " continued", name)
        }
        input.click(); app.typeKey("a", modifierFlags: .command); app.typeKey(.delete, modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])
    }

    @MainActor func testQuickCaptureImmediatelyRefreshesSelectedInspector() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--quick-entry-fixture"]
        app.launch()
        defer { app.terminate() }
        for title in ["Inspector first capture", "Inspector second capture"] {
            app.typeKey("n", modifierFlags: .command)
            let input = app.textFields["quickAdd"]
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            input.click(); input.typeText(title)
            app.buttons["quickAddSubmit"].click()
            // The new task is selected; Return opens its details popover.
            sleep(1); app.typeKey(.return, modifierFlags: [])
            let editor = app.descendants(matching: .any)["taskTitle"].firstMatch
            XCTAssertTrue(editor.waitForExistence(timeout: 5))
            let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", title), object: editor)
            XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed,
                           "New capture must show its details without navigating or reselecting")
            app.typeKey(.escape, modifierFlags: [])
        }
    }

    @MainActor func testBackupFilePickerCancelAndReopenFromSettings() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--widget-action-testing"]
        app.launch()
        defer { app.terminate() }
        app.typeKey(",", modifierFlags: .command)
        let account = app.buttons["Account"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        account.click()
        let restore = app.buttons["backupImport"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        for _ in 0..<2 {
            restore.click()
            let open = app.sheets.buttons["Open"].firstMatch
            XCTAssertTrue(open.waitForExistence(timeout: 5), "Restore must present a native file picker from Settings")
            app.sheets.buttons["Cancel"].firstMatch.click()
            XCTAssertTrue(restore.waitForExistence(timeout: 5))
        }
    }

    @MainActor func testTodoistImportPreviewFailureAndSafeRetry() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--todoist-import-testing"]; app.launch(); defer { app.terminate() }
        app.menuBars.menuBarItems["Account"].click(); app.menuBars.menuBarItems["Account"].menus.menuItems["Import…"].click(); app.buttons["importSource-todoist"].firstMatch.click()
        let field = app.secureTextFields["todoistToken"]
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.click(); field.typeText("fixture-native-token-0001")
        app.buttons["todoistPreview"].click()
        let importer = app.buttons["todoistImport"]
        XCTAssertTrue(importer.waitForExistence(timeout: 5))
        for (key, value) in [("projects", "2"), ("sections", "3"), ("labels", "2"), ("tasks", "4"), ("subtasks", "2"), ("comments", "3")] {
            let count = app.descendants(matching: .any)["todoistCount-" + key].firstMatch
            XCTAssertTrue(count.exists, "Each preview count must remain independently accessible")
            XCTAssertEqual(count.label, key.capitalized)
            XCTAssertEqual(count.value as? String, value)
        }
        for _ in 0..<8 where !importer.isHittable { app.sheets.firstMatch.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -400) }
        XCTAssertTrue(app.descendants(matching: .any)["todoistWarning-1"].firstMatch.exists); importer.click()
        XCTAssertTrue(app.staticTexts["todoistImportError"].waitForExistence(timeout: 5))
        let failure = app.staticTexts["todoistImportError"]
        let failedSave = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "connection was lost", "connection was lost"), object: failure)
        XCTAssertEqual(XCTWaiter.wait(for: [failedSave], timeout: 5), .completed,
                       "Import must explain its save failure: label=\(failure.label), value=\(String(describing: failure.value))")
        XCTAssertTrue(failure.isHittable, "The failure explanation should be visible next to its retry action")
        let capture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        capture.name = "Todoist failed-save retry"; capture.lifetime = .keepAlways; add(capture)
        XCTAssertTrue(importer.isEnabled, "A failed save must leave the approved import retry enabled")
        importer.click()
        XCTAssertTrue(app.descendants(matching: .any)["todoistReceipt-tasksSkipped"].waitForExistence(timeout: 5)); XCTAssertFalse(importer.exists)
        for key in ["projectsImported", "sectionsImported", "labelsImported", "tasksImported", "subtasksImported", "commentsImported", "projectsSkipped", "sectionsSkipped", "labelsSkipped", "tasksSkipped"] {
            let count = app.descendants(matching: .any)["todoistReceipt-" + key].firstMatch
            XCTAssertTrue(count.exists, "Each receipt must retain its own label and value")
            let skipped = key.hasSuffix("Skipped")
            let noun = String(key.dropLast(skipped ? 7 : 8)).capitalized
            XCTAssertEqual(count.label, noun + (skipped ? " already imported" : " imported"))
            XCTAssertEqual(count.value as? String, skipped ? (key == "tasksSkipped" ? "4" : "2") : "0")
        }
    }


    @MainActor func testOpenListAndFilterPreviewRefreshWithCivilClockEvents() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--calendar-context-testing"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["Complete Yesterday plan"].waitForExistence(timeout: 10))
        func advance(_ action: String, editor: Bool = false) { app.menuButtons[editor ? "calendarEditorFixtureClock" : "calendarFixtureClock"].click(); app.menuItems[action].click() }
        advance("Fixture silent next day")
        XCTAssertTrue(app.buttons["Complete Today plan A"].waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["Complete Fixed Copenhagen plan"].exists); XCTAssertFalse(app.buttons["Complete Yesterday plan"].exists)
        advance("Fixture Honolulu")
        XCTAssertTrue(app.buttons["Complete Yesterday plan"].waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["Complete Fixed Copenhagen plan"].exists); XCTAssertFalse(app.buttons["Complete Today plan A"].exists)
        let view = app.outlines["Sidebar"].staticTexts["Live calendar"].firstMatch; view.rightClick(); app.menuItems["Edit Filter…"].click()
        app.descendants(matching: .any)["advancedFilter"].click()
        let expression = app.textFields["filterExpression"]; app.buttons["clearFilterExpression"].click(); expression.click(); expression.typeText("effective-due:today")
        let preview = app.descendants(matching: .any)["filterPreviewCount"].firstMatch
        XCTAssertEqual(preview.value as? String, "3")
        advance("Prepare fixture resume", editor: true); app.typeKey("h", modifierFlags: .command); app.activate()
        let value = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "4"), object: preview)
        XCTAssertEqual(XCTWaiter.wait(for: [value], timeout: 5), .completed)
        XCTAssertEqual(expression.value as? String, "effective-due:today")
        XCTAssertEqual(app.staticTexts["calendarEditorFixtureDataStatus"].shownText, "Workspace unchanged")
        app.buttons["Cancel"].click(); XCTAssertTrue(app.buttons["Complete Today plan A"].waitForExistence(timeout: 5)); XCTAssertFalse(app.buttons["Complete Today deadline"].exists)
    }

    @MainActor func testFocusFinishAlertPreferencePauseResumeAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--focus-session-seed", "--focus-finish-testing"]; app.launch()
        XCTAssertTrue(app.menuBars.menuBarItems["Task"].waitForExistence(timeout: 10)); app.menuCommand("Task", "Start Focus Session…")
        let toggle = app.descendants(matching: .any).matching(identifier: "focusAlerts").firstMatch
        for _ in 0..<5 where !toggle.isHittable { app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -400) }
        XCTAssertTrue(toggle.isHittable); toggle.click()
        if app.alerts.buttons["Allow"].waitForExistence(timeout: 3) { app.alerts.buttons["Allow"].click() }
        // Focus alerts need notification permission, which the system grants (or prompts for) outside the app; the runner cannot grant it.
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: toggle)
        if XCTWaiter.wait(for: [enabled], timeout: 8) != .completed {
            throw XCTSkip("Notification permission is not granted to this Taskfold build, so Focus alerts cannot be enabled (\(app.staticTexts["focusAlertStatus"].shownText)). Allow notifications for Taskfold in System Settings to run this test.")
        }
        let picker = app.descendants(matching: .any).matching(identifier: "focusTaskPicker").firstMatch
        for _ in 0..<5 where !picker.isHittable { app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: 400) }
        picker.click(); app.buttons["focusTaskChoice-aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa31"].click(); app.buttons["startFocus"].click()
        func pending(_ count: Int) {
            let refresh = app.buttons["focusRefreshAlerts"]
            for _ in 0..<5 where !refresh.isHittable { app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -400) }
            refresh.click()
            XCTAssertTrue(app.textNamed("Pending Focus alerts: \(count)").waitForExistence(timeout: 5))
        }
        pending(1)
        let pause = app.buttons["pauseResumeFocus"]
        for _ in 0..<5 where !pause.isHittable { app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: 400) }
        pause.click(); pending(0)
        for _ in 0..<5 where !pause.isHittable { app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: 400) }
        pause.click(); pending(1)
        app.terminate(); app.launchArguments = ["--uitesting", "--focus-finish-testing"]; app.launch()
        XCTAssertTrue(app.menuBars.menuBarItems["Task"].waitForExistence(timeout: 10)); app.menuCommand("Task", "Start Focus Session…"); pending(1); app.terminate()
    }
    @MainActor func testFocusPauseResumeEndAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--focus-session-seed"]; app.launch()
        XCTAssertTrue(app.menuBars.menuBarItems["Task"].waitForExistence(timeout: 10)); app.menuCommand("Task", "Start Focus Session…")
        let picker = app.descendants(matching: .any).matching(identifier: "focusTaskPicker").firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10)); picker.click(); app.buttons["focusTaskChoice-aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaa31"].click(); app.buttons["startFocus"].click()
        XCTAssertTrue(app.staticTexts["focusStatus"].waitForExistence(timeout: 5)); app.buttons["pauseResumeFocus"].click()
        XCTAssertEqual(app.staticTexts["focusStatus"].shownText, "Paused"); let remaining = app.staticTexts["focusRemaining"].shownText
        app.buttons["closeFocusSession"].click(); app.terminate(); app.launchArguments = ["--uitesting"]; app.launch()
        XCTAssertTrue(app.menuBars.menuBarItems["Task"].waitForExistence(timeout: 10)); app.menuCommand("Task", "Start Focus Session…")
        XCTAssertEqual(app.staticTexts["focusStatus"].shownText, "Paused"); XCTAssertEqual(app.staticTexts["focusRemaining"].shownText, remaining)
        app.buttons["pauseResumeFocus"].click(); XCTAssertEqual(app.staticTexts["focusStatus"].shownText, "Time to focus")
        app.buttons["endFocus"].click(); XCTAssertEqual(app.staticTexts["focusStatus"].shownText, "Session ended"); app.terminate()
    }
    @MainActor func testStrictClockFeedbackSuggestionAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--quick-entry-fixture"]; app.launch(); defer { app.terminate() }
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]; XCTAssertTrue(input.waitForExistence(timeout: 5)); input.click(); input.typeText("Literal clock at 13pm")
        let warning = app.staticTexts["quickEntryWarning"].firstMatch; XCTAssertTrue(warning.waitForExistence(timeout: 5)); XCTAssertTrue(warning.shownText.contains("valid planned time"))
        app.buttons["quickAddSubmit"].click(); app.typeKey("n", modifierFlags: .command); input.click(); input.typeText("Clock plan tomorrow in the mor")
        let choice = app.buttons["referenceSuggestion-due_time:planning:in the morning"]; XCTAssertTrue(choice.waitForExistence(timeout: 5)); choice.click(); app.buttons["quickAddSubmit"].click()
        app.outlines["Sidebar"].staticTexts["Inbox"].firstMatch.click(); XCTAssertTrue(app.textNamed("Clock plan").waitForExistence(timeout: 5))
        app.typeKey("n", modifierFlags: .command); input.click(); input.typeText("Clock shift at midnight")
        let rollover = app.buttons["quickChipDate"]
        XCTAssertTrue(rollover.waitForExistence(timeout: 5)); XCTAssertTrue(rollover.label.contains("Tomorrow")); app.buttons["quickAddSubmit"].click()
        app.terminate(); app.launchArguments = ["--uitesting", "--section=inbox"]; app.launch(); XCTAssertTrue(app.textNamed("Clock plan").waitForExistence(timeout: 5)); XCTAssertTrue(app.textNamed("Clock shift").exists); XCTAssertTrue(app.textNamed("Literal clock at 13pm").exists)
    }

    @MainActor func testPlanningSuggestionsKeyboardCaptureAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--quick-entry-fixture"]; app.launch(); app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]; XCTAssertTrue(input.waitForExistence(timeout: 5)); input.click(); input.typeText("Planned conversation tom")
        XCTAssertTrue(app.buttons["referenceSuggestion-due_date:planning:tomorrow"].waitForExistence(timeout: 5)); app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue((input.value as? String ?? "").contains("tomorrow")); input.typeText("every d")
        app.buttons["referenceSuggestion-recurrence:planning:every day"].click(); input.typeText("!30mb"); app.buttons["referenceSuggestion-reminder_specs:planning:!30mb"].click(); app.buttons["quickAddSubmit"].click()
        XCTAssertTrue(app.textNamed("Planned conversation").waitForExistence(timeout: 5)); app.terminate(); app.launchArguments = ["--uitesting", "--section=inbox"]; app.launch()
        XCTAssertTrue(app.textNamed("Planned conversation").waitForExistence(timeout: 5)); app.terminate()
    }

    @MainActor func testReferenceSuggestionsKeyboardCaptureAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--quick-entry-fixture"]; app.launch()
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]; XCTAssertTrue(input.waitForExistence(timeout: 5)); input.click(); input.typeText("Suggested proposal #Cli")
        XCTAssertTrue(app.buttons["referenceSuggestion-project_id:qe-work"].waitForExistence(timeout: 5))
        app.typeKey(.downArrow, modifierFlags: []); app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue((input.value as? String ?? "").contains("Client Work")); XCTAssertTrue(app.buttons["quickAddSubmit"].exists)
        input.typeText("/Ne"); app.buttons["referenceSuggestion-section_id:qe-next"].click()
        input.typeText("@Cli"); app.buttons["referenceSuggestion-labels:qe-client-label"].click()
        app.buttons["quickAddSubmit"].click(); app.outlines["Sidebar"].staticTexts["Client Work"].firstMatch.click()
        XCTAssertTrue(app.textNamed("Suggested proposal").waitForExistence(timeout: 5)); app.terminate(); app.launchArguments = ["--uitesting"]; app.launch()
        app.outlines["Sidebar"].staticTexts["Client Work"].firstMatch.click(); XCTAssertTrue(app.textNamed("Suggested proposal").waitForExistence(timeout: 5)); app.terminate()
    }

    @MainActor func testNamedRepeatBoundariesCaptureInspectorAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--quick-entry-fixture"]; app.launch(); app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]; XCTAssertTrue(input.waitForExistence(timeout: 5)); input.click()
        let name = "Boundary review " + String(UUID().uuidString.prefix(6))
        input.typeText(name + " every day from 3 January 2028 until 5 January 2028 for 3 occurrences {6 January 2028} ~25m")
        let summary = app.descendants(matching: .any)["quickRepeatSummary"].firstMatch; XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(summary.shownText.contains("2028-01-05")); XCTAssertTrue(summary.shownText.contains("3 left"))
        app.buttons["quickAddSubmit"].click(); app.outlines["Sidebar"].staticTexts["Inbox"].firstMatch.click(); XCTAssertTrue(app.textNamed(name).waitForExistence(timeout: 5)); app.textNamed(name).click(); openDetails(app)
        let link = app.buttons["taskRepeat"]
        openChip(app, "taskDate")
        XCTAssertTrue(link.isHittable); link.click(); XCTAssertTrue(app.descendants(matching: .any)["repeatRuleSummary"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue((link.value as? String)?.hasPrefix("Expanded.") == true)
        link.click()
        XCTAssertTrue((link.value as? String)?.hasPrefix("Collapsed.") == true)
        XCTAssertFalse(app.descendants(matching: .any)["repeatRuleSummary"].firstMatch.exists)
        XCTAssertEqual(app.textFields["taskTitle"].value as? String, name, "Space on Repeat must not complete the selected task")
        link.click()
        XCTAssertTrue(app.descendants(matching: .any)["repeatRuleSummary"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["repeatRuleSummary"].firstMatch.shownText.contains("2028-01-05")); XCTAssertTrue(app.descendants(matching: .any)["repeatRuleSummary"].firstMatch.shownText.contains("3 left"))
        app.terminate(); app.launchArguments = ["--uitesting", "--section=inbox"]; app.launch(); XCTAssertTrue(app.textNamed(name).waitForExistence(timeout: 5)); app.textNamed(name).click(); openDetails(app)
        openChip(app, "taskDate"); if link.isHittable { link.click() }
        XCTAssertTrue(app.descendants(matching: .any)["repeatRuleSummary"].firstMatch.waitForExistence(timeout: 5)); XCTAssertTrue(app.descendants(matching: .any)["repeatRuleSummary"].firstMatch.shownText.contains("2028-01-05")); app.terminate()
    }

    @MainActor func testRecurrenceCaptureInspectorAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--quick-entry-fixture"]; app.launch()
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]; XCTAssertTrue(input.waitForExistence(timeout: 5)); input.click()
        let name = "Studio review " + String(UUID().uuidString.prefix(6))
        input.typeText(name + " every 2 months on last friday starting 2027-01-01 until 2027-06-30 for 3 occurrences")
        XCTAssertTrue(app.descendants(matching: .any)["quickRepeatSummary"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["quickRepeatSummary"].firstMatch.shownText.contains("Last Friday"))
        app.buttons["quickAddSubmit"].click(); app.outlines["Sidebar"].staticTexts["Inbox"].firstMatch.click()
        XCTAssertTrue(app.textNamed(name).waitForExistence(timeout: 5)); app.textNamed(name).click(); openDetails(app)
        let link = app.buttons["taskRepeat"]
        openChip(app, "taskDate")
        XCTAssertTrue(link.isHittable); link.click()
        XCTAssertTrue(app.descendants(matching: .any)["repeatRuleSummary"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["repeatRuleSummary"].firstMatch.shownText.contains("3 left"))
        app.typeKey(.escape, modifierFlags: []); app.outlines["Sidebar"].staticTexts["Today"].firstMatch.click(); app.terminate(); app.launchArguments = ["--uitesting", "--section=inbox"]; app.launch()
        XCTAssertTrue(app.textNamed(name).waitForExistence(timeout: 5)); app.textNamed(name).click(); openDetails(app)
        openChip(app, "taskDate")
        link.click(); XCTAssertTrue(app.descendants(matching: .any)["repeatRuleSummary"].firstMatch.shownText.contains("Last Friday")); app.terminate()
    }

    @MainActor func testInboxReviewMoveKeepCompleteUndoAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--widget-action-testing", "--inbox-review-testing", "--inbox-review-seed"]; app.launch()
        XCTAssertTrue(app.staticTexts["inboxProjection"].waitForExistence(timeout: 10)); XCTAssertEqual(app.staticTexts["inboxProjection"].shownText, "Inbox: 3")
        let plan = app.staticTexts["inboxFixturePlan"].shownText
        app.menuButtons["viewOptionsMenu"].click(); app.menuItems["reviewInbox"].click(); XCTAssertTrue(app.staticTexts["inboxReviewTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["inboxReviewTitle"].shownText, "Inbox launch notes")
        app.menuButtons["inboxReviewMove"].click(); sleep(1); let studio = app.menuItems.matching(NSPredicate(format: "identifier BEGINSWITH %@", "inboxReviewProject-")).firstMatch; XCTAssertTrue(studio.waitForExistence(timeout: 5)); XCTAssertEqual(studio.title, "Studio"); studio.click()
        sleep(1); XCTAssertEqual(app.staticTexts["inboxReviewTitle"].shownText, "Inbox studio sketch"); app.buttons["inboxReviewKeep"].click()
        XCTAssertEqual(app.staticTexts["inboxReviewTitle"].shownText, "Inbox reference"); app.buttons["inboxReviewComplete"].click()
        XCTAssertTrue(app.staticTexts["inboxReviewSummary"].waitForExistence(timeout: 5)); app.buttons["inboxReviewUndo"].click()
        XCTAssertEqual(app.staticTexts["inboxReviewTitle"].shownText, "Inbox reference"); app.buttons["inboxReviewComplete"].click()
        XCTAssertEqual(app.staticTexts["inboxReviewRemaining"].shownText, "1 open task remains in Inbox."); app.buttons["inboxReviewClose"].click()
        XCTAssertEqual(app.staticTexts["inboxProjection"].shownText, "Inbox: 1"); XCTAssertEqual(app.staticTexts["inboxFixturePlan"].shownText, plan)
        app.terminate(); app.launchArguments.removeAll { $0 == "--inbox-review-seed" }; app.launchArguments.append("--section=inbox"); app.launch()
        XCTAssertTrue(app.staticTexts["inboxProjection"].waitForExistence(timeout: 10)); XCTAssertEqual(app.staticTexts["inboxProjection"].shownText, "Inbox: 1")
        app.menuButtons["viewOptionsMenu"].click(); app.menuItems["reviewInbox"].click(); XCTAssertTrue(app.staticTexts["inboxReviewTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["inboxReviewTitle"].shownText, "Inbox studio sketch"); app.buttons["inboxReviewClose"].click(); app.terminate()
    }

    @MainActor func testBulkDeadlineInspectorSetUndoAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--deadline-fixture"]; app.launch()
        let first = app.textNamed("Prepare launch"), second = app.textNamed("Review copy")
        // The click opens the first task's popover, which covers the row below; Esc closes it and keeps the selection.
        XCTAssertTrue(first.waitForExistence(timeout: 10)); first.click()
        XCTAssertTrue(app.descendants(matching: .any)["taskTitle"].firstMatch.waitForExistence(timeout: 5)); closeDetails(app)
        XCTAssertTrue(waitForDisappearance(app.descendants(matching: .any)["taskTitle"].firstMatch, timeout: 5))
        XCUIElement.perform(withKeyModifiers: [.command]) { second.click() }
        openBatchDeadlines(app)
        XCTAssertTrue(app.buttons["bulkDeadlineApply"].waitForExistence(timeout: 5)); app.buttons["bulkDeadlineApply"].click()
        XCTAssertTrue(app.descendants(matching: .any)["undoConfirmation"].firstMatch.waitForExistence(timeout: 5)); app.descendants(matching: .any)["undoConfirmation"].firstMatch.click()
        app.typeKey("z", modifierFlags: [.command, .shift])
        app.terminate(); app.launchArguments = ["--uitesting", "--section=inbox"]; app.launch()
        // The click opens the first task's popover, which covers the row below; Esc closes it and keeps the selection.
        XCTAssertTrue(first.waitForExistence(timeout: 10)); first.click()
        XCTAssertTrue(app.descendants(matching: .any)["taskTitle"].firstMatch.waitForExistence(timeout: 5)); closeDetails(app)
        XCTAssertTrue(waitForDisappearance(app.descendants(matching: .any)["taskTitle"].firstMatch, timeout: 5))
        XCUIElement.perform(withKeyModifiers: [.command]) { second.click() }
        openBatchDeadlines(app)
        XCTAssertFalse(app.textNamed("No deadline").exists)
        XCTAssertFalse(app.buttons["bulkDeadlineApply"].isEnabled); app.buttons["bulkDeadlineCancel"].click(); app.terminate()
    }

    @MainActor func testQuickReminderCaptureInspectorAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--quick-entry-fixture"]; app.launch()
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]; XCTAssertTrue(input.waitForExistence(timeout: 5)); input.click()
        let name = "Reminder capture " + String(UUID().uuidString.prefix(6))
        input.typeText(name + " tomorrow at 4pm !30mb !2h !tomorrow 9am")
        let chips = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "decline-reminder_specs:"))
        XCTAssertTrue(chips.firstMatch.waitForExistence(timeout: 5)); XCTAssertEqual(chips.count, 3)
        app.buttons["quickAddSubmit"].click(); app.outlines["Sidebar"].staticTexts["Inbox"].firstMatch.click()
        XCTAssertTrue(app.textNamed(name).waitForExistence(timeout: 5)); app.textNamed(name).click(); openDetails(app)
        let link = inspectorProperty(app, "taskReminders")
        for _ in 0..<6 where !link.isHittable { app.scrollViews.element(boundBy: max(0, app.scrollViews.count - 1)).swipeUp() }
        XCTAssertTrue(link.isHittable); link.click()
        XCTAssertTrue(app.buttons["30 min before"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH %@ OR label BEGINSWITH %@", "Fixed instant", "Fixed instant")).count, 2)
        app.buttons["Done"].click(); app.terminate(); app.launchArguments = ["--uitesting", "--section=inbox"]; app.launch()
        XCTAssertTrue(app.textNamed(name).waitForExistence(timeout: 5)); app.textNamed(name).click(); openDetails(app)
        for _ in 0..<6 where !link.isHittable { app.scrollViews.element(boundBy: max(0, app.scrollViews.count - 1)).swipeUp() }
        link.click(); XCTAssertTrue(app.buttons["30 min before"].waitForExistence(timeout: 5)); app.terminate()
    }

    @MainActor func testIndependentReminderEditorValidationAutosaveAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--reminder-fixture"]; app.launch(); defer { app.terminate() }
        let title = app.staticTexts["title-aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]
        XCTAssertTrue(title.waitForExistence(timeout: 10)); title.click(); openDetails(app)
        let reminders = inspectorProperty(app, "taskReminders")
        for _ in 0..<6 where !reminders.isHittable { app.scrollViews.element(boundBy: max(0, app.scrollViews.count - 1)).swipeUp() }; reminders.click()
        app.buttons["reminderAdd"].click(); app.popUpButtons["reminderKind"].click(); app.menuItems["Repeats"].click()
        let rule = app.textFields["reminderRepeatRule"]; XCTAssertTrue(rule.waitForExistence(timeout: 5))
        rule.click(); app.typeKey("a", modifierFlags: .command); rule.typeText("every! day"); XCTAssertFalse(app.buttons["reminderSave"].isEnabled)
        app.typeKey("a", modifierFlags: .command); rule.typeText("every 2 weeks on monday and friday for 5 occurrences")
        XCTAssertTrue(app.buttons["reminderSave"].isEnabled); XCTAssertTrue(app.staticTexts["reminderRepeatSummary"].shownText.contains("5 occurrences total")); app.buttons["reminderSave"].click()
        XCTAssertTrue(app.buttons["reminderEdit-1"].waitForExistence(timeout: 5)); app.buttons["Done"].click(); app.outlines["Sidebar"].staticTexts["Today"].firstMatch.click()
        app.terminate(); app.launchArguments = ["--uitesting", "--section=inbox"]; app.launch()
        XCTAssertTrue(title.waitForExistence(timeout: 10)); title.click(); openDetails(app)
        for _ in 0..<6 where !reminders.isHittable { app.scrollViews.element(boundBy: max(0, app.scrollViews.count - 1)).swipeUp() }; reminders.click()
        app.buttons["reminderEdit-1"].click(); XCTAssertEqual(rule.value as? String, "every 2 weeks on monday and friday for 5 occurrences")
        app.buttons["Cancel"].click(); app.buttons["reminderDelete-1"].click(); XCTAssertFalse(app.buttons["reminderEdit-1"].exists); app.buttons["Done"].click()
    }

    @MainActor func testMultipleRemindersInspectorAutosaveAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--reminder-fixture"]; app.launch()
        let title = app.staticTexts["title-aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]
        XCTAssertTrue(title.waitForExistence(timeout: 10)); title.click(); openDetails(app)
        let reminders = inspectorProperty(app, "taskReminders")
        for _ in 0..<6 where !reminders.isHittable { app.scrollViews.element(boundBy: max(0, app.scrollViews.count - 1)).swipeUp() }
        XCTAssertTrue(reminders.isHittable); reminders.click()
        XCTAssertTrue(app.buttons["reminderAdd"].waitForExistence(timeout: 5)); app.buttons["reminderAdd"].click()
        XCTAssertTrue(app.buttons["reminderSave"].waitForExistence(timeout: 5)); app.buttons["reminderSave"].click()
        XCTAssertTrue(app.buttons["reminderEdit-1"].waitForExistence(timeout: 5))
        app.buttons["Done"].click()
        // Selecting another scope flushes the inspector's autosave before relaunch.
        app.outlines["Sidebar"].staticTexts["Today"].firstMatch.click()
        app.terminate(); app.launchArguments = ["--uitesting", "--section=inbox"]; app.launch()
        XCTAssertTrue(title.waitForExistence(timeout: 10)); title.click(); openDetails(app)
        for _ in 0..<6 where !reminders.isHittable { app.scrollViews.element(boundBy: max(0, app.scrollViews.count - 1)).swipeUp() }
        reminders.click(); XCTAssertTrue(app.buttons["reminderEdit-1"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["reminderEdit-1"].label, "10 min before")
        app.buttons["reminderDelete-1"].click(); XCTAssertFalse(app.buttons["reminderEdit-1"].exists)
        app.buttons["Done"].click(); app.terminate()
    }

    @MainActor func testQuickEntryProjectSectionAndAssignment() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--quick-entry-fixture"]; app.launch()
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]; XCTAssertTrue(input.waitForExistence(timeout: 5)); input.click()
        let title = "Client proposal " + String(UUID().uuidString.prefix(6))
        input.typeText(title + #" #"Client Work" /"Next steps" +Alex @"Client notes""#)
        // Project and section no longer get chips: the footer's destination button shows where the task will land.
        let destination = app.buttons["quickDestination"]
        XCTAssertTrue(destination.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.eventuallyLabel(destination, "Destination, Client Work / Next steps"), "Destination reads \(destination.label)")
        app.buttons["quickAddSubmit"].click()
        app.outlines["Sidebar"].staticTexts["Client Work"].firstMatch.click()
        XCTAssertTrue(app.textNamed(title).waitForExistence(timeout: 5))
        // macOS 27 folds the section header's title and count into its collapse button ("Next steps, 1"), so it is no longer a separate static text.
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "section-collapse-", "Next steps")).firstMatch.exists)
        app.terminate(); app.launchArguments = ["--uitesting", "--section=project:qe-work"]; app.launch()
        XCTAssertTrue(app.textNamed(title).waitForExistence(timeout: 5))
    }
    override func setUp() { continueAfterFailure = false }


    @MainActor func testHourlyPlannerScheduleAndUndo() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--planner-fixture"]; app.launch()
        XCTAssertTrue(app.plannerScheduleMenu.waitForExistence(timeout: 10))
        app.plannerMenuCommand("plannerShowAllDay")
        XCTAssertTrue(app.buttons["plannerAllDay-planner-report"].waitForExistence(timeout: 5))
        app.buttons["plannerAllDay-planner-report"].click()
        XCTAssertTrue(app.textFields["plannerEstimate"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["plannerEstimate"].value as? String, "25")
        app.buttons["plannerSave"].click()
        XCTAssertTrue(app.buttons["plannerUndo"].waitForExistence(timeout: 5)); app.buttons["plannerUndo"].click()
        app.plannerMenuCommand("plannerShowAllDay")
        XCTAssertTrue(app.buttons["plannerAllDay-planner-report"].waitForExistence(timeout: 5))
        app.buttons["plannerAllDay-planner-report"].click(); app.buttons["plannerSave"].click()
        app.terminate(); app.launchArguments = ["--uitesting", "--section=calendar", "--calendar-mode=day"]; app.launch()
        app.outlines["Sidebar"].staticTexts["Calendar"].firstMatch.click()
        XCTAssertTrue(app.descendants(matching: .any)["plannerBlock-planner-report"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor func testPlannerEstimateValidationCancelAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--planner-fixture"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.plannerScheduleMenu.waitForExistence(timeout: 10)); app.plannerMenuCommand("plannerShowAllDay")
        let report = app.buttons["plannerAllDay-planner-report"]; XCTAssertTrue(report.waitForExistence(timeout: 5)); report.click()
        let estimate = app.textFields["plannerEstimate"]; XCTAssertTrue(estimate.waitForExistence(timeout: 5)); XCTAssertEqual(estimate.value as? String, "25")
        estimate.click(); estimate.typeKey("a", modifierFlags: .command); estimate.typeText("0")
        XCTAssertFalse(app.buttons["plannerSave"].isEnabled); XCTAssertTrue(app.staticTexts["plannerEstimateValidation"].exists)
        estimate.click(); estimate.typeKey("a", modifierFlags: .command); estimate.typeText("45")
        XCTAssertTrue(app.buttons["plannerSave"].isEnabled); XCTAssertFalse(app.staticTexts["plannerEstimateValidation"].exists)
        app.buttons["Cancel"].click(); XCTAssertTrue(report.waitForExistence(timeout: 5)); XCTAssertFalse(app.buttons["plannerUndo"].exists)
        app.terminate(); app.launchArguments = ["--uitesting", "--section=calendar", "--calendar-mode=day"]; app.launch()
        app.outlines["Sidebar"].staticTexts["Calendar"].firstMatch.click(); XCTAssertTrue(app.plannerScheduleMenu.waitForExistence(timeout: 10)); app.plannerMenuCommand("plannerShowAllDay")
        XCTAssertTrue(report.waitForExistence(timeout: 5)); report.click(); XCTAssertEqual(estimate.value as? String, "25"); app.buttons["Cancel"].click()
    }

    /// Day view: a block dragged to a new time, or resized by its grip, leaves the hours exactly where they were when the
    /// mouse was released. (Each drop used to scroll the day so the hour before the block's new start sat at the top.)
    @MainActor func testHourlyPlannerDropKeepsTheHoursWhereTheyAre() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--planner-fixture"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.plannerScheduleMenu.waitForExistence(timeout: 10))
        let block = app.descendants(matching: .any)["plannerBlock-planner-design"].firstMatch
        XCTAssertTrue(block.waitForExistence(timeout: 10))
        let clock = app.staticTexts["plannerClock-12"].firstMatch
        XCTAssertTrue(clock.waitForExistence(timeout: 5))
        // Scroll a little first, so the drop is also checked away from the hour the day opens on.
        app.scrollViews["plannerScroll"].firstMatch.scroll(byDeltaX: 0, deltaY: 30)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(block.isHittable, "The block is still on screen after the small scroll\n" + app.debugDescription)
        let before = clock.frame.minY
        let source = block.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.3))
        source.click(forDuration: 0.1, thenDragTo: source.withOffset(CGVector(dx: 0, dy: 90)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(app.buttons["plannerUndo"].waitForExistence(timeout: 5), "The drag moved the block")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(clock.frame.minY, before, accuracy: 1, "The hours stay where they were when the block was dropped")
        let handle = app.descendants(matching: .any)["plannerResize-planner-design"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        grip.click(forDuration: 0.1, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 32)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'Estimate: ' OR label BEGINSWITH 'Estimate: '")).firstMatch.waitForExistence(timeout: 5), "The resize was saved\n" + app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(clock.frame.minY, before, accuracy: 1, "The hours stay where they were after a resize")
    }

    // MARK: Schedule my day (Phase 11.2). `--schedule-fixture` seeds three meetings, working hours of 9:00 to 17:30 and six estimated tasks.

    private func scheduleGhost(_ app: XCUIApplication, _ index: Int) -> XCUIElement { app.descendants(matching: .any)["scheduleGhost-schedule-\(index)"].firstMatch }
    private func scheduleHeadline(_ app: XCUIApplication) -> String { (app.descendants(matching: .any)["scheduleHeadline"].firstMatch.value as? String) ?? app.descendants(matching: .any)["scheduleHeadline"].firstMatch.label }

    /// Acceptance 1 and 6: the proposal shows hatched ghosts (VoiceOver names them), none on a meeting, and "Didn't fit" lists the sixth task.
    @MainActor func testScheduleMyDayShowsProposalAroundMeetings() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--schedule-fixture"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.descendants(matching: .any)["scheduleProposalHeader"].firstMatch.waitForExistence(timeout: 15), "The fixture opens in proposal state")
        XCTAssertTrue(app.descendants(matching: .any)["scheduleApply"].firstMatch.exists); XCTAssertTrue(app.descendants(matching: .any)["scheduleDiscard"].firstMatch.exists)
        XCTAssertTrue(scheduleHeadline(app).hasPrefix("Proposed: 5 blocks"), "Headline was \(scheduleHeadline(app))")
        var ghosts: [XCUIElement] = []
        for index in 0..<5 {
            let ghost = scheduleGhost(app, index); XCTAssertTrue(ghost.waitForExistence(timeout: 5), "Ghost \(index)"); ghosts.append(ghost)
            XCTAssertTrue(ghost.label.hasPrefix("Proposed, "), ghost.label)
            XCTAssertTrue(ghost.label.contains(" to "), "VoiceOver reads start and end: \(ghost.label)")
        }
        XCTAssertTrue(ghosts[0].label.contains("Review the Q4 numbers") && ghosts[0].label.hasSuffix(", Work"), ghosts[0].label)
        XCTAssertFalse(scheduleGhost(app, 5).exists, "The 4 hour task cannot fit and stays out of the proposal")
        XCTAssertTrue(app.staticTexts["Didn't fit · 1"].waitForExistence(timeout: 5))
        for meeting in ["sx-sync", "sx-lunch", "sx-oneonone"] {
            let event = app.descendants(matching: .any)["plannerCalendar-" + meeting].firstMatch
            XCTAssertTrue(event.waitForExistence(timeout: 5), meeting)
            for ghost in ghosts { XCTAssertFalse(ghost.frame.insetBy(dx: 0, dy: -4).intersects(event.frame), "\(ghost.label) is within 5 minutes of \(meeting)") }
        }
        // Nothing has been written yet.
        XCTAssertFalse(app.descendants(matching: .any)["plannerBlock-schedule-0"].firstMatch.exists)
    }

    /// Acceptance 2: ↓ moves the selected ghost 15 minutes; Apply writes the times as one change and ⌘Z puts every task back.
    @MainActor func testScheduleMyDayApplyThenUndoRestores() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--schedule-fixture"]; app.launch(); defer { app.terminate() }
        let first = scheduleGhost(app, 0)
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        let before = first.label
        first.click()
        app.typeKey(.downArrow, modifierFlags: []); app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(app.waitUntil { self.scheduleGhost(app, 0).label != before }, "Two presses of ↓ move the ghost 30 minutes")
        app.descendants(matching: .any)["scheduleApply"].firstMatch.click()
        XCTAssertTrue(waitForDisappearance(app.descendants(matching: .any)["scheduleProposalHeader"].firstMatch, timeout: 5), "Apply closes the proposal")
        for index in 0..<5 { XCTAssertTrue(app.descendants(matching: .any)["plannerBlock-schedule-\(index)"].firstMatch.waitForExistence(timeout: 5), "Task \(index) now has a time") }
        XCTAssertFalse(app.descendants(matching: .any)["plannerBlock-schedule-5"].firstMatch.exists, "The task that did not fit stays unscheduled")
        // The toast's Undo runs the window's undo manager, the same call as ⌘Z.
        let undo = app.buttons["plannerUndo"]; XCTAssertTrue(undo.waitForExistence(timeout: 5), "Apply offers Undo"); undo.click()
        XCTAssertTrue(app.waitUntil(timeout: 8) { (0..<5).allSatisfy { !app.descendants(matching: .any)["plannerBlock-schedule-\($0)"].firstMatch.exists } }, "⌘Z removes every block in one step")
        XCTAssertTrue(app.descendants(matching: .any)["scheduleMyDay"].firstMatch.exists)
    }

    /// A ghost dragged onto a meeting, and onto another ghost, sits in its own column: nothing on the grid overlaps in both directions.
    @MainActor func testScheduleMyDayOverlappingItemsSplitIntoColumns() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--schedule-fixture", "--schedule-overlap"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(scheduleGhost(app, 1).waitForExistence(timeout: 15))
        let sync = app.descendants(matching: .any)["plannerCalendar-sx-sync"].firstMatch
        XCTAssertTrue(sync.waitForExistence(timeout: 5))
        XCTAssertTrue(app.waitUntil { self.scheduleGhost(app, 1).frame.minX >= sync.frame.maxX - 1 || self.scheduleGhost(app, 1).frame.maxX <= sync.frame.minX + 1 || self.scheduleGhost(app, 1).frame.minY >= sync.frame.maxY || self.scheduleGhost(app, 1).frame.maxY <= sync.frame.minY }, "The dragged ghost does not draw over the meeting")
        let items: [XCUIElement] = [sync] + (0..<5).map { scheduleGhost(app, $0) }
        for (i, a) in items.enumerated() { for b in items[(i + 1)...] where a.exists && b.exists {
            XCTAssertFalse(a.frame.insetBy(dx: 1, dy: 1).intersects(b.frame), "\(a.label) overprints \(b.label)")
        } }
    }

    /// Acceptance 2 through the real window: after Apply, Edit ▸ Undo is enabled, is named for the change, and removes every block in one step.
    @MainActor func testScheduleMyDayApplyThenEditMenuUndo() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--schedule-fixture"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(scheduleGhost(app, 0).waitForExistence(timeout: 15))
        app.descendants(matching: .any)["scheduleApply"].firstMatch.click()
        for index in 0..<5 { XCTAssertTrue(app.descendants(matching: .any)["plannerBlock-schedule-\(index)"].firstMatch.waitForExistence(timeout: 5)) }
        app.menuBars.menuBarItems["Edit"].click()
        let undo = app.menuBars.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", "Undo")).firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "Edit has an Undo item")
        XCTAssertTrue(undo.isEnabled, "Edit ▸ Undo is enabled after Apply (title: \(undo.title))")
        XCTAssertEqual(undo.title, "Undo Schedule My Day")
        undo.click()
        XCTAssertTrue(app.waitUntil(timeout: 8) { (0..<5).allSatisfy { !app.descendants(matching: .any)["plannerBlock-schedule-\($0)"].firstMatch.exists } }, "Edit ▸ Undo removes every block in one step")
    }

    /// ⌘Z after Apply does the same as the menu item.
    @MainActor func testScheduleMyDayApplyThenCommandZ() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--schedule-fixture"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(scheduleGhost(app, 0).waitForExistence(timeout: 15))
        app.descendants(matching: .any)["scheduleApply"].firstMatch.click()
        XCTAssertTrue(app.descendants(matching: .any)["plannerBlock-schedule-0"].firstMatch.waitForExistence(timeout: 5))
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(app.waitUntil(timeout: 8) { (0..<5).allSatisfy { !app.descendants(matching: .any)["plannerBlock-schedule-\($0)"].firstMatch.exists } }, "⌘Z removes every block in one step")
    }

    // MARK: Two-way Calendar link (Phase 11.3). `--calendar-link-fixture` swaps EventKit for an in-memory calendar (never the real one) and
    // adds a "Calendar Fixture" menu to the probe app that changes it "from another app".

    private struct FixtureEvent { var title: String; var start: String; var end: String; var taskID: String }
    private func fixtureEvents(_ app: XCUIApplication) -> [FixtureEvent] {
        let element = app.descendants(matching: .any)["calendarFixtureEvents"].firstMatch
        guard element.exists else { return [] }
        return element.label.split(separator: "\n").compactMap { line in
            let parts = line.components(separatedBy: "|")
            return parts.count == 4 ? FixtureEvent(title: parts[0], start: parts[1], end: parts[2], taskID: parts[3]) : nil
        }
    }
    private func appliedLinkedDay() -> XCUIApplication {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--schedule-fixture", "--calendar-link-fixture"]; app.launch()
        XCTAssertTrue(scheduleGhost(app, 0).waitForExistence(timeout: 15))
        app.descendants(matching: .any)["scheduleApply"].firstMatch.click()
        XCTAssertTrue(app.descendants(matching: .any)["plannerBlock-schedule-0"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.waitUntil(timeout: 25) { self.fixtureEvents(app).count == 5 }, "Apply writes five events to the fake calendar")
        return app
    }
    private func toast(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }
    private func clock(_ text: String, plusMinutes minutes: Int) -> String {
        let parts = text.split(separator: ":").compactMap { Int($0) }; let total = parts[0] * 60 + parts[1] + minutes
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// An event moved in another calendar app: the task's time follows, with "Moved to … from Calendar · Undo", and nothing echoes back.
    @MainActor func testCalendarLinkEventMovedFollowsTask() throws {
        let app = appliedLinkedDay(); defer { app.terminate() }
        let before = fixtureEvents(app)[0]
        app.menuBars.menuBarItems["Calendar Fixture"].click()
        app.menuBars.menuItems["Move Earliest Event 60 Minutes Later"].click()
        let target = clock(before.start, plusMinutes: 60)
        XCTAssertTrue(toast(app, containing: "Moved to \(target) from Calendar").waitForExistence(timeout: 15), "The toast names the new time")
        let block = app.descendants(matching: .any)["plannerBlock-" + before.taskID].firstMatch
        XCTAssertTrue(app.waitUntil(timeout: 8) { block.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ OR value BEGINSWITH %@", target, target)).firstMatch.exists }, "The block follows the event")
        XCTAssertTrue(app.buttons["Undo"].exists || toast(app, containing: "Undo").exists, "The toast offers Undo")
        // No echo: the calendar keeps the time it was given.
        try? Thread.sleep(forTimeInterval: 4)
        XCTAssertEqual(fixtureEvents(app).first { $0.taskID == before.taskID }?.start, target)
    }

    /// An event deleted elsewhere: the task keeps its date and loses its time; it is never deleted.
    @MainActor func testCalendarLinkEventDeletedUnschedulesTask() throws {
        let app = appliedLinkedDay(); defer { app.terminate() }
        let gone = fixtureEvents(app)[0]
        app.menuBars.menuBarItems["Calendar Fixture"].click()
        app.menuBars.menuItems["Delete Earliest Event"].click()
        XCTAssertTrue(toast(app, containing: "(event removed)").waitForExistence(timeout: 15), "The toast says the event was removed")
        XCTAssertTrue(waitForDisappearance(app.descendants(matching: .any)["plannerBlock-" + gone.taskID].firstMatch, timeout: 8), "The task has no time any more")
        app.plannerMenuCommand("plannerShowAllDay")
        XCTAssertTrue(app.descendants(matching: .any)["plannerAllDay-" + gone.taskID].firstMatch.waitForExistence(timeout: 8), "It is still planned for the day")
        XCTAssertEqual(fixtureEvents(app).count, 4)
    }

    /// Completing a linked task writes "✓ " in front of the event title and keeps its time; reopening takes the prefix away.
    @MainActor func testCalendarLinkCompleteWritesCheckPrefixAndReopenRemovesIt() throws {
        let app = appliedLinkedDay(); defer { app.terminate() }
        let first = fixtureEvents(app)[0]
        let block = app.descendants(matching: .any)["plannerBlock-" + first.taskID].firstMatch
        block.rightClick(); app.menuItems["Complete"].click()
        XCTAssertTrue(app.waitUntil(timeout: 25) { self.fixtureEvents(app).first { $0.taskID == first.taskID }?.title == "✓ " + first.title }, "The event title starts with ✓")
        let done = fixtureEvents(app).first { $0.taskID == first.taskID }
        XCTAssertEqual([done?.start, done?.end], [first.start, first.end], "Its time is unchanged")
        XCTAssertTrue(block.waitForExistence(timeout: 5), "The finished block stays on the grid, struck through")
        block.rightClick(); app.menuItems["Reopen"].click()
        XCTAssertTrue(app.waitUntil(timeout: 25) { self.fixtureEvents(app).first { $0.taskID == first.taskID }?.title == first.title }, "Reopening removes the prefix")
    }

    /// A meeting that lands on an applied block: "Overlaps Vendor call · Re-fit". Re-fit opens a proposal; nothing moves until Apply.
    @MainActor func testCalendarLinkMeetingOverlapNoticeAndRefit() throws {
        let app = appliedLinkedDay(); defer { app.terminate() }
        let before = fixtureEvents(app)
        XCTAssertFalse(app.descendants(matching: .any)["appliedOverlapNotice"].firstMatch.exists)
        app.menuBars.menuBarItems["Calendar Fixture"].click()
        app.menuBars.menuItems["Add Vendor Call Over First Block"].click()
        let notice = app.descendants(matching: .any)["appliedOverlapNotice"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue((notice.value as? String ?? notice.label).contains("Overlaps Vendor call"), notice.label)
        app.descendants(matching: .any)["appliedOverlapRefit"].firstMatch.click()
        XCTAssertTrue(app.descendants(matching: .any)["scheduleProposalHeader"].firstMatch.waitForExistence(timeout: 5), "Re-fit opens a proposal")
        try? Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(fixtureEvents(app).map { "\($0.title)|\($0.start)" }, before.map { "\($0.title)|\($0.start)" }, "Nothing moves until Apply")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(app.descendants(matching: .any)["scheduleProposalHeader"].firstMatch, timeout: 5))
        XCTAssertEqual(fixtureEvents(app).map { "\($0.title)|\($0.start)" }, before.map { "\($0.title)|\($0.start)" })
    }

    /// ⌫ takes the selected ghost out of the proposal; the headline and the panel follow, and Apply never schedules it.
    @MainActor func testScheduleMyDayDeleteRemovesGhost() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--schedule-fixture"]; app.launch(); defer { app.terminate() }
        let ghost = scheduleGhost(app, 0)
        XCTAssertTrue(ghost.waitForExistence(timeout: 15)); ghost.click()
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(ghost, timeout: 5), "⌫ removes the ghost")
        XCTAssertTrue(app.waitUntil { self.scheduleHeadline(app).hasPrefix("Proposed: 4 blocks") }, "Headline was \(scheduleHeadline(app))")
        XCTAssertFalse(app.descendants(matching: .any)["scheduleRow-schedule-0"].firstMatch.exists, "The panel drops it too")
        app.descendants(matching: .any)["scheduleApply"].firstMatch.click()
        XCTAssertTrue(app.descendants(matching: .any)["plannerBlock-schedule-1"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["plannerBlock-schedule-0"].firstMatch.exists)
    }

    /// The button opens the proposal from a closed Day view and Esc discards it without writing anything.
    @MainActor func testScheduleMyDayButtonOpensAndEscapeDiscards() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--schedule-fixture", "--schedule-closed"]; app.launch(); defer { app.terminate() }
        let button = app.descendants(matching: .any)["scheduleMyDay"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 15)); XCTAssertEqual(button.label, "Schedule my day")
        XCTAssertFalse(app.descendants(matching: .any)["scheduleProposalHeader"].firstMatch.exists)
        button.click()
        XCTAssertTrue(app.descendants(matching: .any)["scheduleProposalHeader"].firstMatch.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(app.descendants(matching: .any)["scheduleProposalHeader"].firstMatch, timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["plannerBlock-schedule-0"].firstMatch.exists, "Discard writes nothing")
        XCTAssertTrue(app.plannerScheduleMenu.exists, "The other actions live in the chevron menu")
    }

    /// The states: nothing fits, and Calendar access denied (the proposal still works, with a note).
    @MainActor func testScheduleMyDayStates() throws {
        let tight = XCUIApplication(); tight.launchArguments = ["--uitesting", "--schedule-fixture", "--schedule-state=nofit"]; tight.launch()
        XCTAssertTrue(tight.descendants(matching: .any)["scheduleProposalHeader"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(tight.waitUntil { self.scheduleHeadline(tight) == "No free time left today" }, "Headline was \(scheduleHeadline(tight))")
        XCTAssertTrue(tight.buttons["scheduleMoveAllTomorrow"].waitForExistence(timeout: 5)); XCTAssertFalse(tight.buttons["scheduleApply"].exists)
        tight.terminate()
        let denied = XCUIApplication(); denied.launchArguments = ["--uitesting", "--schedule-fixture", "--schedule-state=denied"]; denied.launch(); defer { denied.terminate() }
        XCTAssertTrue(denied.buttons["scheduleAllowCalendar"].waitForExistence(timeout: 15)); XCTAssertTrue(denied.buttons["scheduleApply"].exists)
        XCTAssertTrue(denied.staticTexts["Meetings aren't shown ·"].exists || denied.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Meetings aren't shown")).firstMatch.exists)
    }

    // Estimates: a day with tasks but no estimates opens the existing Estimate step instead of a proposal.
    @MainActor func testScheduleMyDayWithoutEstimatesOpensEstimateStep() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--schedule-fixture", "--schedule-closed", "--schedule-state=empty"]; app.launch(); defer { app.terminate() }
        let button = app.descendants(matching: .any)["scheduleMyDay"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 15)); button.click()
        XCTAssertTrue(app.buttons["closePlan"].waitForExistence(timeout: 5), "The Plan Your Day sheet opens")
        XCTAssertTrue(app.staticTexts["Estimate"].exists || app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Estimate", "Estimate")).firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["scheduleProposalHeader"].firstMatch.exists)
    }

    // Plan Your Day step 3 hands off to Schedule my day: no Fit my day button anywhere, and the hand-off opens the proposal on the Day view.
    @MainActor func testPlanYourDayStepThreeHandsOffToScheduleMyDay() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--schedule-fixture", "--schedule-closed"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.descendants(matching: .any)["scheduleMyDay"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(app.descendants(matching: .any)["capacityRingFit"].firstMatch.exists, "The Day view has no separate Fit my day")
        app.typeKey("p", modifierFlags: [.command, .option])
        XCTAssertTrue(app.buttons["closePlan"].waitForExistence(timeout: 5), "The Plan Your Day sheet opens")
        let handoff = app.descendants(matching: .any)["dayPlanScheduleMyDay"].firstMatch
        for _ in 0..<14 where !handoff.exists {  // skip triage cards with →, Estimate your day, then Next
            let next = app.buttons["dayPlanNext"], estimate = app.buttons["planContinue"]
            if estimate.waitForExistence(timeout: 1) { estimate.click() } else if next.waitForExistence(timeout: 1) { next.click() } else { app.typeKey(.rightArrow, modifierFlags: []) }
        }
        XCTAssertTrue(handoff.waitForExistence(timeout: 5), "Step 3 shows Schedule my day")
        XCTAssertFalse(app.descendants(matching: .any)["dayPlanFit"].firstMatch.exists, "Step 3 has no Fit my day button of its own")
        handoff.click()
        XCTAssertTrue(app.descendants(matching: .any)["scheduleProposalHeader"].firstMatch.waitForExistence(timeout: 10), "The hand-off opens the proposal")
        XCTAssertFalse(app.buttons["closePlan"].exists, "The sheet closed")
    }

    @MainActor func testSavedFilterBoardLastCardCompletionAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--parity-fixture"]; app.launch()
        XCTAssertTrue(app.menuBars.menuBarItems["File"].waitForExistence(timeout: 10)); app.menuCommand("File", "New Filter…")
        let name = "Workshop board " + String(UUID().uuidString.prefix(6))
        let field = app.textFields["savedViewName"]; XCTAssertTrue(field.waitForExistence(timeout: 5)); field.click(); field.typeText(name)
        app.descendants(matching: .any)["advancedFilter"].click()
        let expression = app.textFields["filterExpression"]; XCTAssertTrue(expression.waitForExistence(timeout: 5)); app.buttons["clearFilterExpression"].click(); expression.click(); expression.typeText("project:parity-project AND no date")
        app.popUpButtons["savedViewLayout"].click(); app.menuItems["Board"].click(); app.buttons["saveSavedView"].click()
        let view = app.outlines["Sidebar"].staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", name, name)).firstMatch; XCTAssertTrue(view.waitForExistence(timeout: 5)); view.click()  // sidebar only: the selected filter's name is also the window title
        let column = app.scrollViews["savedFilterColumn-all"]; XCTAssertTrue(column.waitForExistence(timeout: 5))
        let last = app.buttons["savedFilterOpen-parity-44"]
        for _ in 0..<30 where !last.isHittable { column.swipeUp(velocity: .slow) }
        XCTAssertTrue(last.isHittable); XCTAssertGreaterThanOrEqual(last.frame.minY, column.frame.minY); XCTAssertLessThanOrEqual(last.frame.maxY, column.frame.maxY)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Saved filter lower card on Mac"; shot.lifetime = .keepAlways; add(shot)
        last.click()  // a click selects the card and opens its details popover
        XCTAssertTrue(app.textFields["taskTitle"].waitForExistence(timeout: 5), "A click opens the card's popover"); XCTAssertEqual(app.textFields["taskTitle"].value as? String, "Workshop task 44")
        app.buttons["Complete Workshop task 44"].click(); XCTAssertTrue(waitForDisappearance(app.buttons["Complete Workshop task 44"], timeout: 5), "The checked row lingers about half a second, then leaves")
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch(); XCTAssertTrue(view.waitForExistence(timeout: 5)); view.click()
        XCTAssertTrue(column.waitForExistence(timeout: 5)); for _ in 0..<30 where !app.buttons["savedFilterOpen-parity-43"].isHittable { column.swipeUp(velocity: .slow) }
        XCTAssertTrue(app.buttons["savedFilterOpen-parity-43"].exists); XCTAssertFalse(app.buttons["Complete Workshop task 44"].exists)
    }



    @MainActor func testCreationFiltersValidationAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--filter-creation-fixture"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.menuBars.menuBarItems["File"].waitForExistence(timeout: 10)); app.menuCommand("File", "New Filter…")
        let name = "Creation dates " + String(UUID().uuidString.prefix(6))
        let field = app.textFields["savedViewName"]; XCTAssertTrue(field.waitForExistence(timeout: 5)); field.click(); field.typeText(name)
        app.descendants(matching: .any)["advancedFilter"].click()
        let expression = app.textFields["filterExpression"]; XCTAssertTrue(expression.waitForExistence(timeout: 5)); app.buttons["clearFilterExpression"].click(); expression.click(); expression.typeText("created:today at 14:00")
        XCTAssertFalse(app.buttons["saveSavedView"].isEnabled); XCTAssertTrue(app.descendants(matching: .any)["filterValidationError"].shownText.contains("creation date without a time"))
        app.buttons["clearFilterExpression"].click(); expression.click(); expression.typeText("created before:-30 days"); XCTAssertTrue(app.buttons["saveSavedView"].isEnabled); app.buttons["saveSavedView"].click()
        let view = app.outlines["Sidebar"].staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", name, name)).firstMatch; XCTAssertTrue(view.waitForExistence(timeout: 5)); view.click()  // sidebar only: the selected filter's name is also the window title
        XCTAssertTrue(app.buttons["Complete Older reference"].waitForExistence(timeout: 5)); for title in ["Recent addition", "Unknown creation", "Old completed task"] { XCTAssertFalse(app.buttons["Complete " + title].exists) }
        view.rightClick(); app.menuItems["Edit Filter…"].click(); app.descendants(matching: .any)["advancedFilter"].click()
        app.buttons["clearFilterExpression"].click(); expression.click(); expression.typeText("created after:-30 days"); app.buttons["saveSavedView"].click()
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch(); XCTAssertTrue(view.waitForExistence(timeout: 5)); view.click()
        XCTAssertTrue(app.buttons["Complete Recent addition"].waitForExistence(timeout: 5)); for title in ["Older reference", "Unknown creation", "Old completed task"] { XCTAssertFalse(app.buttons["Complete " + title].exists) }
        view.rightClick(); app.menuItems["Edit Filter…"].click()
        let value = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@", "filterConditionValue-")).firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 5)); XCTAssertEqual(value.value as? String, "30 days ago"); app.buttons["Cancel"].click()
    }

    @MainActor func testTimeFiltersAndDatedBoundarySurviveRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--filter-times-fixture"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.menuBars.menuBarItems["File"].waitForExistence(timeout: 10)); app.menuCommand("File", "New Filter…")
        let name = "Morning work " + String(UUID().uuidString.prefix(6))
        let field = app.textFields["savedViewName"]; XCTAssertTrue(field.waitForExistence(timeout: 5)); field.click(); field.typeText(name)
        app.descendants(matching: .any)["advancedFilter"].click()
        let expression = app.textFields["filterExpression"]; XCTAssertTrue(expression.waitForExistence(timeout: 5)); app.buttons["clearFilterExpression"].click(); expression.click(); expression.typeText("time before:25:00")
        XCTAssertFalse(app.buttons["saveSavedView"].isEnabled)
        app.buttons["clearFilterExpression"].click(); expression.click(); expression.typeText("time before:2pm"); XCTAssertTrue(app.buttons["saveSavedView"].isEnabled); app.buttons["saveSavedView"].click()
        let view = app.outlines["Sidebar"].staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", name, name)).firstMatch; XCTAssertTrue(view.waitForExistence(timeout: 5)); view.click()  // sidebar only: the selected filter's name is also the window title
        XCTAssertTrue(app.buttons["Complete Morning plan"].waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["Complete Tomorrow morning"].exists); XCTAssertFalse(app.buttons["Complete On the hour"].exists)
        view.rightClick(); app.menuItems["Edit Filter…"].click(); app.descendants(matching: .any)["advancedFilter"].click()
        app.buttons["clearFilterExpression"].click(); expression.click(); expression.typeText("date before:today at 2pm"); app.buttons["saveSavedView"].click()
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch(); XCTAssertTrue(view.waitForExistence(timeout: 5)); view.click()
        XCTAssertTrue(app.buttons["Complete Morning plan"].waitForExistence(timeout: 5)); for title in ["Tomorrow morning", "On the hour", "Afternoon plan", "All-day plan", "Deadline only"] { XCTAssertFalse(app.buttons["Complete " + title].exists) }
        view.rightClick(); app.menuItems["Edit Filter…"].click()
        let value = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@", "filterConditionValue-")).firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 5)); XCTAssertEqual(value.value as? String, "today at 14:00"); app.buttons["Cancel"].click()
    }

    @MainActor func testExplicitDateSourcesAndRelativeFilterSurviveRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--filter-dates-fixture"]; app.launch()
        XCTAssertTrue(app.menuBars.menuBarItems["File"].waitForExistence(timeout: 10)); app.menuCommand("File", "New Filter…")
        let name = "Date sources " + String(UUID().uuidString.prefix(6))
        let field = app.textFields["savedViewName"]; XCTAssertTrue(field.waitForExistence(timeout: 5)); field.click(); field.typeText(name)
        app.descendants(matching: .any)["advancedFilter"].click()
        let expression = app.textFields["filterExpression"]; XCTAssertTrue(expression.waitForExistence(timeout: 5)); app.buttons["clearFilterExpression"].click(); expression.click(); expression.typeText("effective-due:today")
        XCTAssertTrue(app.buttons["saveSavedView"].isEnabled); app.buttons["saveSavedView"].click()
        let view = app.outlines["Sidebar"].staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", name, name)).firstMatch; XCTAssertTrue(view.waitForExistence(timeout: 5)); view.click()  // sidebar only: the selected filter's name is also the window title
        XCTAssertTrue(app.buttons["Complete Plan only"].waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["Complete Deadline only"].exists)
        XCTAssertFalse(app.buttons["Complete Both uses plan"].exists); XCTAssertFalse(app.buttons["Complete Neither date"].exists)
        view.rightClick(); app.menuItems["Edit Filter…"].click(); app.descendants(matching: .any)["advancedFilter"].click()
        XCTAssertTrue((expression.value as? String ?? "").contains(#"effective-due:"today""#))
        app.buttons["clearFilterExpression"].click(); expression.click(); expression.typeText("date: tomorrow"); app.buttons["saveSavedView"].click()
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch(); XCTAssertTrue(view.waitForExistence(timeout: 5)); view.click()
        XCTAssertTrue(app.buttons["Complete Both uses plan"].waitForExistence(timeout: 5)); XCTAssertFalse(app.buttons["Complete Plan only"].exists); XCTAssertFalse(app.buttons["Complete Deadline only"].exists)
        view.rightClick(); app.menuItems["Edit Filter…"].click()
        let value = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@", "filterConditionValue-")).firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 5)); XCTAssertEqual(value.value as? String, "tomorrow"); app.buttons["Cancel"].click()
    }

    @MainActor func testKeywordFilterAndUnsupportedQueryPreservation() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--filter-primitives-fixture"]; app.launch()
        XCTAssertTrue(app.menuBars.menuBarItems["File"].waitForExistence(timeout: 10)); app.menuCommand("File", "New Filter…")
        let name = "Email review " + String(UUID().uuidString.prefix(6))
        let field = app.textFields["savedViewName"]; XCTAssertTrue(field.waitForExistence(timeout: 5)); field.click(); field.typeText(name)
        app.descendants(matching: .any)["advancedFilter"].click()
        let expression = app.textFields["filterExpression"]; XCTAssertTrue(expression.waitForExistence(timeout: 5)); app.buttons["clearFilterExpression"].click(); expression.click(); expression.typeText(#"search:"cafe email" & recurring & no time & no labels & #Studio"#)
        XCTAssertTrue(app.buttons["saveSavedView"].isEnabled); app.buttons["saveSavedView"].click()
        let view = app.outlines["Sidebar"].staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", name, name)).firstMatch; XCTAssertTrue(view.waitForExistence(timeout: 5)); view.click()  // sidebar only: the selected filter's name is also the window title
        XCTAssertTrue(app.buttons["Complete Send email agenda"].waitForExistence(timeout: 5)); XCTAssertFalse(app.buttons["Complete Send email call"].exists); XCTAssertFalse(app.buttons["Complete Email café notes"].exists); XCTAssertFalse(app.buttons["Complete Send email café report"].exists)
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch(); XCTAssertTrue(view.waitForExistence(timeout: 5)); view.click(); XCTAssertTrue(app.buttons["Complete Send email agenda"].exists)
        app.textNamed("Future filter").click(); app.buttons["Edit Filter…"].click()
        XCTAssertFalse(app.buttons["saveSavedView"].isEnabled); XCTAssertFalse(app.descendants(matching: .any)["advancedFilter"].isEnabled)
        XCTAssertTrue(app.descendants(matching: .any)["filterValidationError"].firstMatch.shownText.contains("preserved")); app.buttons["Cancel"].click()
        app.terminate(); app.launch(); app.textNamed("Future filter").click(); XCTAssertTrue(app.descendants(matching: .any)["savedFilterError"].exists)
    }

    @MainActor func testSavedFilterSurvivesRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--parity-fixture"]; app.launch()
        XCTAssertTrue(app.menuBars.menuBarItems["File"].waitForExistence(timeout: 10)); app.menuCommand("File", "New Filter…")
        let name = "Workshop focus " + String(UUID().uuidString.prefix(6))
        let nameField = app.textFields["savedViewName"]; XCTAssertTrue(nameField.waitForExistence(timeout: 5)); nameField.click(); nameField.typeText(name)
        let expressionSwitch = app.descendants(matching: .any)["advancedFilter"]; expressionSwitch.click()
        let expression = app.textFields["filterExpression"]; XCTAssertTrue(expression.waitForExistence(timeout: 5))
        app.buttons["clearFilterExpression"].click(); expression.click(); expression.typeText("project:parity-project AND no date")
        XCTAssertTrue(app.buttons["saveSavedView"].isEnabled); app.buttons["saveSavedView"].click()
        let view = app.outlines["Sidebar"].staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", name, name)).firstMatch  // sidebar only: the selected filter's name is also the window title
        XCTAssertTrue(view.waitForExistence(timeout: 5)); view.click()
        XCTAssertTrue(app.descendants(matching: .any)["task-parity-1"].waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Saved filter list on Mac"; shot.lifetime = .keepAlways; add(shot)
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch()
        XCTAssertTrue(view.waitForExistence(timeout: 5)); view.click()
        XCTAssertTrue(app.descendants(matching: .any)["task-parity-1"].waitForExistence(timeout: 5))
    }
    @MainActor func testDeadlineEstimateQuickEntrySurvivesRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture"]; app.launch()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10))
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.textFields["quickAdd"].waitForExistence(timeout: 5))
        app.typeText("Planning capture ~25m {2026-10-09}")
        XCTAssertTrue(app.buttons["decline-deadline_date"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["decline-duration_minutes"].exists)
        app.typeKey(.return, modifierFlags: [])
        // The Today header's plan line also starts with the title; the task row reads "<title>, due <date>".
        let created = app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH %@ OR label BEGINSWITH %@", "Planning capture, due", "Planning capture, due")).firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 5)); created.doubleClick()  // a click only selects; double-click opens the details popover
        XCTAssertTrue(app.descendants(matching: .any)["taskDeadline"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["taskDuration"].exists)
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch()
        XCTAssertTrue(created.waitForExistence(timeout: 5)); created.doubleClick()  // a click only selects; double-click opens the details popover
        XCTAssertTrue(app.descendants(matching: .any)["taskDeadline"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["taskDuration"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Deadline and estimate inspector"; shot.lifetime = .keepAlways; add(shot)
    }
    @MainActor func testAppearanceDensityAndCustomAccentStayInSettings() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--parity-fixture"]; app.launch()
        let first = app.descendants(matching: .any)["task-parity-1"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        let roomy = first.frame.height
        app.typeKey(",", modifierFlags: .command)
        app.buttons["Appearance"].click()
        XCTAssertTrue(app.buttons["customAccentPicker"].waitForExistence(timeout: 5))
        app.radioButtons["Compact"].click()
        // The appearance control follows the stored setting (a capture that forces light/dark through the window is what showed "System").
        app.radioButtons["Light"].click()
        XCTAssertEqual(app.radioButtons["Light"].value as? Int, 1, "Choosing Light must leave Light selected")
        app.radioButtons["System"].click()
        XCTAssertEqual(app.radioButtons["System"].value as? Int, 1)
        app.buttons["customAccentPicker"].click()
        let colors = app.windows["Colors"]
        XCTAssertTrue(colors.waitForExistence(timeout: 5))
        colors.buttons["Color Sliders"].click()
        colors.popUpButtons.firstMatch.click(); app.menuItems["RGB Sliders"].click()
        let hex = colors.textFields["hex"]
        XCTAssertTrue(hex.waitForExistence(timeout: 5)); hex.click()
        app.typeKey("a", modifierFlags: .command); app.typeText("FFD95A"); app.typeKey(.return, modifierFlags: [])
        app.typeKey("w", modifierFlags: .command)
        // A custom colour applies as it is picked (design review mac-r1 removed "Save Custom Accent").
        XCTAssertTrue(app.buttons["accent-custom:FFD95A"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["customAccentPicker"].exists, "Accent changes must preserve this page")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Appearance and saved custom accent"; shot.lifetime = .keepAlways; self.add(shot)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        // Compact is a 32 pt one-line row (DS.Size.rowMinHeight; Lighter Mac 2), a couple of points under the roomy row, not the old 4+ pt step.
        XCTAssertLessThan(first.frame.height, roomy - 1, "Compact must reduce the actual native row height")
        XCTAssertEqual(first.frame.height, 32, accuracy: 1, "A compact one-line row is 32 pt")
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch()
        app.textNamed("Release workshop").firstMatch.click()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertLessThan(first.frame.height, roomy - 1)
        XCTAssertEqual(first.frame.height, 32, accuracy: 1)
    }

    @MainActor func testProjectCollapseBoardCreationAndMove() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--parity-fixture"]; app.launch()
        let collapse = app.buttons["section-collapse-group:parity-project:planning"]
        // The button's accessibility frame spans the whole header; the hit area is the title and chevron at its leading edge.
        func toggleSection() { collapse.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).click() }
        XCTAssertTrue(collapse.waitForExistence(timeout: 10)); toggleSection()
        XCTAssertTrue(waitForDisappearance(app.staticTexts["title-parity-0"], timeout: 5), "Collapsing the section hides its rows")
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch()
        app.textNamed("Release workshop").firstMatch.click()
        XCTAssertTrue(collapse.waitForExistence(timeout: 5)); XCTAssertEqual(collapse.value as? String, "Collapsed")
        toggleSection()
        app.menuButtons["viewOptionsMenu"].click(); app.menuItems["Layout"].hover(); app.menuItems["Board"].click()
        XCTAssertTrue(app.scrollViews["projectBoard"].waitForExistence(timeout: 5))
        let add = app.buttons["board-add-ready"]
        for _ in 0..<3 {
            if add.isHittable { break }
            app.scrollViews["projectBoard"].scroll(byDeltaX: -450, deltaY: 0)
        }
        XCTAssertTrue(add.isHittable, "Ready creation control must be visible before clicking"); add.click()
        let capture = app.textFields["quickAdd"]
        XCTAssertTrue(capture.waitForExistence(timeout: 5)); capture.click()
        app.typeText("Prepare final handoff"); app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.scrollViews["projectBoard"].waitForExistence(timeout: 5), app.debugDescription)
        let complete = app.buttons["Complete Prepare final handoff"]
        XCTAssertTrue(complete.waitForExistence(timeout: 5))
        let createdID = String(complete.identifier.dropFirst("complete-".count))
        let added = app.staticTexts["title-" + createdID]
        XCTAssertTrue(added.waitForExistence(timeout: 5)); added.rightClick()
        app.menuItems["Move to Section"].hover(); app.menuItems["Planning"].click()
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(added.waitForExistence(timeout: 5))
        // Ready contains only this task: completion removes the last row, and one undo restores it.
        added.rightClick(); app.menuItems["Complete / Reopen"].click()
        XCTAssertTrue(waitForDisappearance(added, timeout: 5))
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(added.waitForExistence(timeout: 5))
        XCTAssertTrue(added.isHittable, "The restored column must remain visible")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Project board with sections"; shot.lifetime = .keepAlways; self.add(shot)
    }

    @MainActor func testInvitationLinkSurvivesSignedOutDestination() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--invitation-link-fixture"]; app.launch()
        XCTAssertTrue(app.textNamed("Project invitations").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Sign In…"].exists || app.buttons["Sign In"].exists)
        app.terminate(); app.launchArguments = ["--uitesting", "--keep-invitation-route"]; app.launch()
        XCTAssertTrue(app.textNamed("Project invitations").waitForExistence(timeout: 10))
    }

    @MainActor func testMemberPhotoLoadsAndNamesSurviveRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--parity-fixture"]; app.launch()
        let person = app.buttons["assignee-parity-0"]
        XCTAssertTrue(person.waitForExistence(timeout: 10)); XCTAssertTrue(person.label.contains("Morgan Lee"))
        let photo = person
        let loaded = NSPredicate(format: "value == %@", "Photo loaded")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: loaded, object: photo)], timeout: 25), .completed, "A real remote image must decode and render")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Live remote image"; shot.lifetime = .keepAlways; self.add(shot)
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch()
        app.textNamed("Release workshop").firstMatch.click()
        XCTAssertTrue(person.waitForExistence(timeout: 5)); XCTAssertTrue(person.label.contains("Morgan Lee"))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: loaded, object: photo)], timeout: 5), .completed)
    }

    @MainActor func testUpcomingStickyDatesAndCompletionViewport() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--sticky-fixture"]; app.launch()
        let list = app.outlines["taskList"]
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        list.scroll(byDeltaX: 0, deltaY: -400)
        let before = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); before.name = "Upcoming pinned active date"; before.lifetime = .keepAlways; self.add(before)
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "complete-sticky-"))
        let visible = rows.allElementsBoundByIndex.prefix(30).filter(\.isHittable)
        let target = app.buttons[try XCTUnwrap(visible.dropFirst(3).first).identifier]
        // Measure above the removed row: following rows correctly move up when a task disappears.
        let anchor = app.buttons[try XCTUnwrap(visible.dropFirst().first).identifier]
        let y = anchor.frame.minY
        target.click()
        XCTAssertTrue(anchor.waitForExistence(timeout: 5))
        XCTAssertLessThan(abs(anchor.frame.minY - y), 3, "Completion must not reset the viewport")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        let after = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); after.name = "Upcoming after completion and undo"; after.lifetime = .keepAlways; self.add(after)
    }

    @MainActor func testProjectCompletionAndNavigationKeepViewport() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--parity-fixture"]; app.launch()
        let list = app.outlines["taskList"]
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        list.scroll(byDeltaX: 0, deltaY: -600)
        // Rows scrolled partly under the toolbar still report as hittable but lose their frame on the next layout: anchor on rows fully inside the list.
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "complete-parity-"))
            .allElementsBoundByIndex.prefix(30).filter { $0.isHittable && list.frame.contains($0.frame) }
        let anchor = app.buttons[try XCTUnwrap(rows.first).identifier]
        let target = app.buttons[try XCTUnwrap(rows.dropFirst(3).first).identifier]
        let y = anchor.frame.minY
        target.click()
        XCTAssertTrue(waitForDisappearance(target, timeout: 5))
        XCTAssertLessThan(abs(anchor.frame.minY - y), 3, "Completion below the anchor must preserve its position")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertLessThan(abs(anchor.frame.minY - y), 3, "Undo must preserve the anchor")
        app.typeKey("4", modifierFlags: .command)
        app.textNamed("Release workshop").firstMatch.click()
        XCTAssertTrue(anchor.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertLessThan(abs(anchor.frame.minY - y), 3, "Returning to the project must restore the viewport (anchor \(anchor.frame) was y=\(y); list \(list.frame); window title \(app.windows.firstMatch.title))")
    }


    /// A conflict parked by an earlier app version merges itself on launch: no review,
    /// this Mac's comment wins and the other device's independent comment stays.
    @MainActor func testConflictAutoMergeKeepsIndependentComment() throws { try walkAutoMerge(legacyEmpty: false) }
    @MainActor func testLegacyNullCollectionAutoMergeRetainsRemoteComments() throws { try walkAutoMerge(legacyEmpty: true) }
    @MainActor private func walkAutoMerge(legacyEmpty: Bool) throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--conflict-fixture"] + (legacyEmpty ? ["--legacy-null-collection-fixture"] : []); app.launch()
        XCTAssertTrue(app.staticTexts["title-conflict-task"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.links["reviewSyncConflict"].exists)
        app.staticTexts["title-conflict-task"].doubleClick()  // a click only selects; double-click opens the details popover
        XCTAssertTrue(app.textNamed("My revised comment").waitForExistence(timeout: 5))
        XCTAssertTrue(app.textNamed("Independent teammate comment").exists)
        if legacyEmpty {
            // The popover shows the latest two comments; the merged thread has three, so "Show all 3" lists the remote one too.
            let showAll = app.buttons["showAllComments"].firstMatch
            XCTAssertTrue(showAll.waitForExistence(timeout: 5), "Three comments: the popover offers Show all")
            showAll.click()
            XCTAssertTrue(app.textNamed("Shared revised comment").waitForExistence(timeout: 5), "The remote comment survives the merge")
        }
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch()
        XCTAssertTrue(app.staticTexts["title-conflict-task"].waitForExistence(timeout: 10))
        app.staticTexts["title-conflict-task"].doubleClick()  // a click only selects; double-click opens the details popover
        XCTAssertTrue(app.textNamed("My revised comment").waitForExistence(timeout: 5))
        XCTAssertTrue(app.textNamed("Independent teammate comment").exists)
        XCTAssertFalse(app.links["reviewSyncConflict"].exists)
    }



    @MainActor func testCapacityWidgetDayLinksAndRetainedProjection() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--widget-action-testing", "--capacity-widget-testing", "--capacity-widget-seed"]; app.launch()
        let projection = app.staticTexts["capacityProjection"]
        XCTAssertTrue(projection.waitForExistence(timeout: 10)); XCTAssertEqual(projection.shownText, "Work 480 · Tasks 90 · Unknown 1 · Calendar off")
        app.links["capacityOpenTomorrow"].click(); XCTAssertTrue(app.descendants(matching: .any)["hourlyPlanner"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["plannerCapacity"].shownText, "30 min estimated · 0 without estimates")
        app.plannerMenuCommand("plannerShowAllDay"); XCTAssertTrue(app.buttons["plannerAllDay-capacity-tomorrow"].waitForExistence(timeout: 5))
        app.links["capacityOpenToday"].click()
        let capacity = app.staticTexts["plannerCapacity"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@ OR label == %@", "90 min estimated · 1 without estimates", "90 min estimated · 1 without estimates"), object: capacity)], timeout: 5), .completed, capacity.shownText)
        app.terminate(); app.launchArguments = ["--uitesting", "--widget-action-testing", "--capacity-widget-testing"]; app.launch()
        XCTAssertTrue(projection.waitForExistence(timeout: 10)); XCTAssertEqual(projection.shownText, "Work 480 · Tasks 90 · Unknown 1 · Calendar off"); app.terminate()
    }

    @MainActor func testCompletionCycleAutoMergeKeepsThisMacsCompletionAndSurvivesRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--widget-action-testing", "--completion-cycle-fixture"]; app.launch()
        XCTAssertTrue(app.staticTexts["widgetRootState"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["widgetRootState"].shownText, "Original: completed")
        XCTAssertEqual(app.staticTexts["widgetCopyCount"].shownText, "Next copies: 1")
        XCTAssertFalse(app.links["reviewSyncConflict"].exists)
        app.terminate(); app.launchArguments = ["--uitesting", "--widget-action-testing"]; app.launch()
        XCTAssertTrue(app.staticTexts["widgetRootState"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["widgetRootState"].shownText, "Original: completed")
        XCTAssertEqual(app.staticTexts["widgetCopyCount"].shownText, "Next copies: 1"); app.terminate()
    }
    @MainActor func testWidgetIntentRecurringCompletionRetryUndoAndOldTap() throws {
        func text(_ element: XCUIElement) -> String { (element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label }
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--widget-action-testing", "--widget-action-seed"]; app.launch()
        XCTAssertTrue(app.staticTexts["widgetRootState"].waitForExistence(timeout: 10))
        XCTAssertEqual(text(app.staticTexts["widgetRootState"]), "Original: open")
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons["widgetCompleteFixture"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, "The seeded task and captured completion token must be ready before invoking the real intent")
        app.buttons["widgetCompleteFixture"].click()
        XCTAssertEqual(text(app.staticTexts["widgetRootState"]), "Original: completed"); XCTAssertEqual(text(app.staticTexts["widgetCopyCount"]), "Next copies: 1")
        app.buttons["widgetRetryFixture"].click(); XCTAssertEqual(text(app.staticTexts["widgetCopyCount"]), "Next copies: 1")
        app.buttons["widgetUndoFixture"].click(); app.buttons["widgetRetryFixture"].click()
        XCTAssertEqual(text(app.staticTexts["widgetRootState"]), "Original: open"); XCTAssertEqual(text(app.staticTexts["widgetCopyCount"]), "Next copies: 0")
        app.terminate(); app.launchArguments = ["--uitesting", "--widget-action-testing"]; app.launch()
        XCTAssertTrue(app.staticTexts["widgetRootState"].waitForExistence(timeout: 10)); XCTAssertEqual(text(app.staticTexts["widgetCopyCount"]), "Next copies: 0")
    }

    /// Delete wins over a concurrent edit: the parked deletion merges itself and stays deleted.
    @MainActor func testDeletionConflictAutoMergeDeletesTaskAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--deletion-conflict-fixture"]; app.launch(); defer { app.terminate() }
        let title = app.staticTexts["title-aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(title.waitForExistence(timeout: 3)); XCTAssertFalse(app.links["reviewSyncConflict"].exists)
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(title.waitForExistence(timeout: 2)); XCTAssertFalse(app.links["reviewSyncConflict"].exists)
    }




    @MainActor func testTaskEntryIsExplicitAndFilterLivesAboveTasks() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture"]; app.launch()
        let filter = app.searchFields.firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 10))
        let sidebar = app.outlines["Sidebar"]
        XCTAssertFalse(sidebar.searchFields.firstMatch.exists)
        XCTAssertFalse(app.textFields["quickAdd"].exists)
        app.buttons["addTask"].click()
        let input = app.textFields["quickAdd"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        app.typeText("Explicit entry task")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(input, timeout: 5))
        app.buttons["addTask"].click()
        XCTAssertEqual(input.value as? String, "Explicit entry task")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(input, timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ OR value BEGINSWITH %@", "Explicit entry task", "Explicit entry task")).firstMatch.waitForExistence(timeout: 5))
        app.typeKey("f", modifierFlags: [.command, .shift])
        app.typeText("Today first")
        XCTAssertEqual(filter.value as? String, "Today first")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ OR value BEGINSWITH %@", "Explicit entry task", "Explicit entry task")).firstMatch.exists)
    }

    @MainActor func testInboxReorderAndOverdueCollapse() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture", "--extra-overdue"]; app.launch()
        let overdue = app.staticTexts["title-drag-fixture-0"]
        XCTAssertTrue(overdue.waitForExistence(timeout: 10))
        for key in ["1", "2", "3", "5"] {
            app.typeKey(key, modifierFlags: .command)
            let toggle = app.buttons["overdueToggle"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            app.clickOverdueToggle()
            XCTAssertTrue(waitForDisappearance(overdue, timeout: 5))
            app.clickOverdueToggle()
            XCTAssertTrue(overdue.waitForExistence(timeout: 5))
        }
        app.typeKey("2", modifierFlags: .command)
        let first = app.staticTexts["title-drag-fixture-1"], last = app.staticTexts["title-drag-fixture-2"]
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        // Drop on the upper edge of the target's title: a compact row splits "before" / "after" at its middle, so dropping on the centre lands below it.
        last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .click(forDuration: 0.4, thenDragTo: first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(app.waitUntil { last.frame.minY < first.frame.minY }, "Dropping above the first task reorders it (\(last.frame.minY) vs \(first.frame.minY))")
        let snapshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        snapshot.name = "Inbox after drop"; snapshot.lifetime = .keepAlways; add(snapshot)
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch()
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(last.waitForExistence(timeout: 10))
        XCTAssertLessThan(last.frame.minY, first.frame.minY)
    }

    @MainActor func testOverdueReorderAndReschedule() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture", "--extra-overdue"]; app.launch()
        let first = app.staticTexts["title-drag-fixture-0"], second = app.staticTexts["title-overdue-extra"]
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        // Reordering this section must not change either task's due date.
        let source = first.frame.minY > second.frame.minY ? first : second
        let target = first.frame.minY > second.frame.minY ? second : first
        // Drop on the upper edge of the target's title: a 32 pt compact row splits "before this task" / "after it" at its middle, and the title's
        // centre is that middle, so dropping on the centre lands on the wrong side of the line when it rounds up.
        // (click(forDuration:thenDragTo:) starts a native drag; press(forDuration:thenDragTo:) does not on macOS.)
        source.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .click(forDuration: 0.4, thenDragTo: target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(app.waitUntil { source.frame.minY < target.frame.minY }, "Dropping above the other overdue task reorders it (\(source.frame.minY) vs \(target.frame.minY))")
        app.clickOverdueToggle()
        XCTAssertTrue(waitForDisappearance(second, timeout: 5))
        app.clickOverdueToggle()
        app.typeKey("3", modifierFlags: .command)
        let tomorrow = app.staticTexts["title-drag-fixture-3"]
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 5))
        second.click(forDuration: 0.4, thenDragTo: tomorrow)
        XCTAssertTrue(app.waitUntil { second.frame.minY > first.frame.minY }, "The dragged overdue task moves to tomorrow's group")
        let snapshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        snapshot.name = "Upcoming after overdue drop"; snapshot.lifetime = .keepAlways; add(snapshot)
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertLessThan(second.frame.minY, app.staticTexts["title-drag-fixture-1"].frame.minY, "One undo restores the overdue date")
        app.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(second.frame.minY, first.frame.minY, "Redo restores the scheduled destination")
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(waitForDisappearance(second, timeout: 5))
    }

    /// Upcoming board: dragging a card to the right edge auto-scrolls the board, so a day that starts off-screen can receive the drop.
    @MainActor func testUpcomingBoardEdgeAutoScrollReachesOffscreenDay() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture", "--section=upcoming"]; app.launch(); defer { app.terminate() }
        app.menuButtons["viewOptionsMenu"].click(); app.menuItems["Layout"].hover(); app.menuItems["Board"].click()
        let board = app.scrollViews["upcomingBoard"]
        XCTAssertTrue(board.waitForExistence(timeout: 10))
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd"; formatter.locale = Locale(identifier: "en_US_POSIX")
        let lastDay = formatter.string(from: Calendar.current.date(byAdding: .day, value: 6, to: Date())!)
        let lastEnd = app.descendants(matching: .any)["day-end-" + lastDay].firstMatch
        XCTAssertFalse(lastEnd.exists && lastEnd.isHittable && lastEnd.frame.minX < board.frame.maxX, "The last day starts off-screen before the drag")
        let card = app.staticTexts["title-drag-fixture-3"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        let edge = board.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: board.frame.width - 56, dy: 90))
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click(forDuration: 0.4, thenDragTo: edge, withVelocity: .slow, thenHoldForDuration: 4)
        // Releasing at the edge drops onto whichever day the board has scrolled to; the pointer never rested on the last day before scrolling.
        XCTAssertTrue(app.waitUntil(timeout: 10) { lastEnd.exists && lastEnd.frame.width > 0 && lastEnd.frame.minX < board.frame.maxX }, "Holding at the right edge scrolls the last day into view")
        Thread.sleep(forTimeInterval: 1.5)
        let dropped = app.staticTexts["title-drag-fixture-3"], target = app.descendants(matching: .any)["day-end-" + lastDay].firstMatch
        XCTAssertTrue(dropped.waitForExistence(timeout: 5) && target.exists)
        XCTAssertTrue(dropped.frame.midX >= target.frame.minX - 1 && dropped.frame.midX <= target.frame.maxX + 1, "The card dropped on the day that was off-screen when the drag began (\(dropped.frame) vs \(target.frame))")
    }

    // MARK: Design review phase 12

    /// The leading edge of the board's first column: the smallest minX among the column backgrounds.
    @MainActor private func firstBoardColumnMinX(_ app: XCUIApplication) -> CGFloat? {
        let columns = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "board-column-"))
        guard columns.firstMatch.waitForExistence(timeout: 10) else { return nil }
        return columns.allElementsBoundByIndex.map(\.frame.minX).min()
    }

    /// Phase 12, item 1: in Board layout the page title sits on the board's leading edge, flush with the first column, on
    /// Upcoming, a project and Today (where the ring leads the title line). In List layout it stays over the reading column.
    @MainActor func testBoardTitleStartsOnTheFirstColumnsEdge() throws {
        func launch(_ layout: String) -> XCUIApplication {
            let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--preview", "--capture-layout=" + layout, "--appearance=light"]; app.launch(); return app
        }
        // Upcoming: the title's own leading edge is the column's.
        var app = launch("upcoming:board")
        XCTAssertTrue(app.scrollViews["upcomingBoard"].waitForExistence(timeout: 15), app.debugDescription)
        var column = try XCTUnwrap(firstBoardColumnMinX(app))
        var title = app.descendants(matching: .any)["listTitle"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.frame.minX, column, accuracy: 1, "Upcoming's title starts on the first column's edge")
        XCTAssertEqual(app.descendants(matching: .any)["listSubtitle"].firstMatch.frame.minX, column, accuracy: 1, "and so does the line under it")
        app.terminate()

        // A project: the colour dot leads the title, so the dot's line (the subtitle shares its edge) is the column's.
        app = launch("project:board")
        XCTAssertTrue(app.scrollViews["projectBoard"].waitForExistence(timeout: 15), app.debugDescription)
        column = try XCTUnwrap(firstBoardColumnMinX(app))
        let subtitle = app.descendants(matching: .any)["listSubtitle"].firstMatch
        XCTAssertTrue(subtitle.waitForExistence(timeout: 5))
        XCTAssertEqual(subtitle.frame.minX, column, accuracy: 1, "A project board's header starts on the first column's edge")
        title = app.descendants(matching: .any)["listTitle"].firstMatch
        XCTAssertLessThan(title.frame.minX - column, 24, "the title follows its dot, not the reading column")
        app.terminate()

        // Today: the ring leads the title line and starts on the column's edge; the title follows it.
        app = launch("today:board")
        XCTAssertTrue(app.scrollViews["todayBoard"].waitForExistence(timeout: 15), app.debugDescription)
        column = try XCTUnwrap(firstBoardColumnMinX(app))
        let header = app.descendants(matching: .any)["ringDropTarget"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertEqual(header.frame.minX, column, accuracy: 1, "Today's header (ring, title, capsule) takes the board's frame")
        app.terminate()

        // List layout is unchanged: the title sits over the reading column, flush with the day headers, not at the content edge.
        app = launch("upcoming:list")
        let day = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND NOT identifier BEGINSWITH %@ AND NOT identifier BEGINSWITH %@", "day-", "day-add-", "day-end-")).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 15), app.debugDescription)
        title = app.descendants(matching: .any)["listTitle"].firstMatch
        XCTAssertEqual(title.frame.minX, day.frame.minX, accuracy: 1, "In List layout the title stays flush with the day headers")
        app.terminate()
    }

    /// Phase 12, item 7: every Upcoming day header ends in an always-visible "+", labelled with the day, which opens Quick
    /// Add with that day filled in. Days that have tasks no longer end in a "New task" row, and Overdue has no "+".
    @MainActor func testUpcomingDayHeaderAddButton() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture", "--section=upcoming"]; app.launch(); defer { app.terminate() }
        let key = DateFormatter(); key.dateFormat = "yyyy-MM-dd"; key.locale = Locale(identifier: "en_US_POSIX")
        let today = Date(), tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today)!
        let long: (Date) -> String = { $0.formatted(.dateTime.day().month(.wide)) }
        let todayAdd = app.buttons["day-add-" + key.string(from: today)], tomorrowAdd = app.buttons["day-add-" + key.string(from: tomorrow)]
        XCTAssertTrue(todayAdd.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(tomorrowAdd.exists, "Tomorrow has a task and still ends in a +")
        // Always visible, not hover-only: both are on screen, inside the window, before the pointer has been anywhere near them.
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(window.contains(todayAdd.frame) && window.contains(tomorrowAdd.frame), "The + is on screen without hovering (\(todayAdd.frame), \(tomorrowAdd.frame))")
        XCTAssertEqual(todayAdd.label, "Add task to Today, " + long(today))
        XCTAssertEqual(tomorrowAdd.label, "Add task to Tomorrow, " + long(tomorrow))
        // 24 pt square hit area, at the trailing end of its header.
        XCTAssertEqual(tomorrowAdd.frame.width, 24, accuracy: 1); XCTAssertEqual(tomorrowAdd.frame.height, 24, accuracy: 1)
        let header = app.descendants(matching: .any)["day-" + key.string(from: tomorrow)].firstMatch
        XCTAssertTrue(header.exists)
        XCTAssertGreaterThan(tomorrowAdd.frame.midX, header.frame.maxX - 1, "The + follows the heading at the trailing end")
        XCTAssertEqual(tomorrowAdd.frame.midY, header.frame.midY, accuracy: 4, "and is centred on the header line")
        // One per day header; none on Overdue; no "New task" row under a day that has tasks.
        let adds = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "day-add-"))
        XCTAssertEqual(adds.count, 2, "Today and Tomorrow, not Overdue\n" + app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["overdueToggle"].firstMatch.exists)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "addTaskInline").count, 0, "Days with tasks have no New task row")

        // The + opens Quick Add with its day filled in, and the task lands in that day.
        tomorrowAdd.click()
        let input = app.textFields["quickAdd"]
        XCTAssertTrue(input.waitForExistence(timeout: 5), "The + opens Quick Add")
        let chip = app.descendants(matching: .any)["quickPropertyChips"].firstMatch
        XCTAssertTrue(app.waitUntil { chip.exists && app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@", "Tomorrow", "Tomorrow")).count > 0 }, "Quick Add shows Tomorrow\n" + app.debugDescription)
        // A draft kept from an earlier run of this workspace must not ride along.
        input.click(); app.typeKey("a", modifierFlags: .command); input.typeText("Added from the header\n")
        let added = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Added from the header")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThan(added.frame.minY, header.frame.maxY - 1, "The new task sits under Tomorrow")
        XCTAssertEqual(adds.count, 2, "and its day still has one +")
    }

    /// Phase 12, item 7 (keyboard): in Upcoming, ⌘N with a task selected fills in that task's day; with nothing selected it stays tomorrow.
    @MainActor func testUpcomingNewTaskUsesTheSelectedTasksDay() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture", "--section=upcoming"]; defer { app.terminate() }
        // "Today first" is selected the way a capture selects a row, so no details popover is in the way of the shortcut.
        app.launchArguments.append("--select-title=Today first"); app.launch()
        let row = app.staticTexts["title-drag-fixture-1"]
        XCTAssertTrue(row.waitForExistence(timeout: 15), app.debugDescription)
        Thread.sleep(forTimeInterval: 2)   // the launch argument selects after one second
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.click(); app.typeKey("a", modifierFlags: .command); input.typeText("Added with the keyboard\n")
        let added = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Added with the keyboard")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 5), app.debugDescription)
        let key = DateFormatter(); key.dateFormat = "yyyy-MM-dd"; key.locale = Locale(identifier: "en_US_POSIX")
        let tomorrowHeader = app.descendants(matching: .any)["day-" + key.string(from: Calendar.current.date(byAdding: .day, value: 1, to: Date())!)].firstMatch
        XCTAssertTrue(tomorrowHeader.exists)
        XCTAssertLessThan(added.frame.minY, tomorrowHeader.frame.minY, "The task went to Today, the selected task's day, not to tomorrow")
    }

    /// The Calendar view switcher is a native segmented control in the toolbar (Lighter Mac 2), whose segments macOS
    /// reports as radio buttons; the accessibility-size header still uses buttons.
    @MainActor private func calendarModeControl(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        let segment = app.radioButtons[title].firstMatch
        return segment.waitForExistence(timeout: 5) ? segment : app.buttons[title].firstMatch
    }
    /// A segment reports its state as a value of 1 rather than as selected.
    @MainActor private func calendarModeSelected(_ app: XCUIApplication, _ title: String) -> Bool {
        let control = calendarModeControl(app, title)
        return control.isSelected || (control.value as? NSNumber)?.intValue == 1 || (control.value as? String) == "1"
    }

    /// mac-r2 CAL-1: with the widget setup banner forced on, it sits inside the detail column and never covers the
    /// week's day headers, at the default width and at 900 pt.
    @MainActor func testSetupBannerNeverCoversWeekHeaders() throws {
        for width in [1380, 900] {
            let app = XCUIApplication()
            app.launchArguments = ["--uitesting", "--day-drag-fixture", "--force-setup-banner", "--section=calendar", "--calendar-mode=week", "--window-width=\(width)"]
            app.launch(); defer { app.terminate() }
            let banner = app.descendants(matching: .any)["startupSharedStorageBanner"].firstMatch
            XCTAssertTrue(banner.waitForExistence(timeout: 10), "The forced banner should show at \(width) pt")
            sleep(1) // The window is resized shortly after launch.
            let formatter = DateFormatter(); formatter.calendar = Calendar(identifier: .gregorian); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
            let today = formatter.string(from: Date())
            let header = app.buttons["calendar-day-" + today].firstMatch
            XCTAssertTrue(header.waitForExistence(timeout: 5), "Today's week header should exist at \(width) pt")
            XCTAssertTrue(header.isHittable, "Today's week header should be hittable under the banner at \(width) pt")
            XCTAssertFalse(banner.frame.intersects(header.frame), "Banner \(banner.frame) overlaps header \(header.frame) at \(width) pt")
            let sidebarToday = app.outlines["Sidebar"].staticTexts["Today"].firstMatch
            if sidebarToday.exists { XCTAssertFalse(banner.frame.intersects(sidebarToday.frame), "The banner must stay out of the sidebar") }
            header.click()
            let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); shot.name = "Week with setup banner at \(width) pt"; shot.lifetime = .keepAlways; add(shot)
            app.buttons["dismissStartupSharedStorageStatus"].firstMatch.click()
            XCTAssertTrue(waitForDisappearance(banner, timeout: 5), "The banner closes with its ✕")
        }
    }

    /// mac-r2 L-1: after the sidebar had key focus, clicking a row moves focus to the task list, so Space completes it.
    @MainActor func testRowClickThenSpaceCompletesAfterSidebarFocus() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture"]; app.launch(); defer { app.terminate() }
        let row = app.staticTexts["title-drag-fixture-2"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        // The fixture has an overdue task, so the Today row reads "Today, 1 overdue" (sidebar overdue capsule, #252), not plain "Today".
        let sidebarToday = app.outlines["Sidebar"].staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'Today' OR label BEGINSWITH 'Today'")).firstMatch
        XCTAssertTrue(sidebarToday.waitForExistence(timeout: 5)); sidebarToday.click()
        row.click()
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(row, timeout: 5), "Space should complete the clicked task; focused: \(app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == 1")).allElementsBoundByIndex.map(\.identifier))")
        XCTAssertTrue(app.descendants(matching: .any)["undoConfirmation"].waitForExistence(timeout: 2))
    }

    /// mac-r2 IQ-1: Inspector ▸ Add ▸ Subtask moves focus to the subtask field, so typing never renames the task.
    @MainActor func testAddSubtaskFromInspectorDoesNotRenameTask() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture"]; app.launch(); defer { app.terminate() }
        let row = app.staticTexts["title-drag-fixture-1"]
        XCTAssertTrue(row.waitForExistence(timeout: 10)); row.doubleClick()  // a click only selects; double-click opens the details popover
        let title = app.descendants(matching: .any)["taskTitle"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5)); title.click()
        // macOS 27 reports the inspector's identifier on the Add menu button, so find it by its title.
        let add = app.menuButtons.matching(NSPredicate(format: "identifier == 'taskAddProperty' OR title == 'Add'")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5)); add.click()
        let item = app.menuItems["Subtask"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5)); item.click()
        let field = app.textFields["addSubtask"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        sleep(1)
        app.typeText("Child step")
        XCTAssertEqual(field.value as? String, "Child step", "Typing should go to the subtask field")
        XCTAssertEqual(title.value as? String, "Today first", "The task's title must not change")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.textNamed("Child step").waitForExistence(timeout: 5), "The subtask should be added")
        XCTAssertEqual(title.value as? String, "Today first")
    }

    /// Selecting a row and pressing Space completes it; ⌘Z brings it back through the system undo manager.
    @MainActor func testKeyboardCompletionAndUndo() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture"]; app.launch()
        let row = app.staticTexts["title-drag-fixture-1"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Fixture rows should appear\n" + app.debugDescription.prefix(6000))
        row.click()
        XCTAssertTrue(app.descendants(matching: .any)["taskTitle"].waitForExistence(timeout: 5), "Clicking a row selects it and opens its details popover")
        sleep(2) // Let native selection appearance settle before the visual attachment.
        let contrast = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        contrast.name = "Selected row contrast"; contrast.lifetime = .keepAlways; add(contrast)
        app.typeKey(" ", modifierFlags: [])
        // The popover opened by a click leaves the keyboard with the list, so Space still completes the row.
        XCTAssertTrue(waitForDisappearance(row, timeout: 5), "Space should complete the selected task and remove it from Today; quick add value: \(String(describing: app.textFields["quickAdd"].value))")
        XCTAssertTrue(app.descendants(matching: .any)["undoConfirmation"].waitForExistence(timeout: 2))
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(row.waitForExistence(timeout: 5), "⌘Z should reopen the task")
    }

    /// Dragging a task from Today onto Tomorrow reschedules it, preserving day placement, and it survives relaunch.
    @MainActor func testDayToDayDrag() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture"]; app.launch()
        app.typeKey("3", modifierFlags: .command) // Upcoming
        let source = app.staticTexts["title-drag-fixture-2"]
        let target = app.staticTexts["title-drag-fixture-3"]
        XCTAssertTrue(source.waitForExistence(timeout: 10), "Fixture rows should appear\n" + app.debugDescription.prefix(6000)); XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertLessThan(source.frame.minY, target.frame.minY)
        source.click(forDuration: 0.4, thenDragTo: target)
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd"; formatter.locale = Locale(identifier: "en_US_POSIX")
        let tomorrowHeader = app.descendants(matching: .any)["day-" + formatter.string(from: Calendar.current.date(byAdding: .day, value: 1, to: Date())!)]
        XCTAssertTrue(tomorrowHeader.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertGreaterThan(source.frame.minY, tomorrowHeader.frame.minY, "The dragged task should now sit inside Tomorrow\n" + app.debugDescription.components(separatedBy: "\n").filter { $0.contains("title-drag") || $0.contains("day-") }.joined(separator: "\n"))
        app.typeKey("1", modifierFlags: .command) // Today
        XCTAssertTrue(waitForDisappearance(app.staticTexts["title-drag-fixture-2"], timeout: 5))
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch()
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["title-drag-fixture-3"].waitForExistence(timeout: 10))
        XCTAssertGreaterThan(app.staticTexts["title-drag-fixture-2"].frame.minY, app.staticTexts["title-drag-fixture-3"].frame.minY)
    }

    /// Section drag fixture: the header and the title of a task in the project's list. The task's section is the last header above it.
    @MainActor private func sectionDragSection(_ app: XCUIApplication, _ task: String) -> String {
        let keys = ["none": "Tasks", "sd-a": "Alpha", "sd-b": "Beta", "sd-empty": "Empty"]
        let y = app.staticTexts["title-" + task].frame.minY
        let above = keys.compactMap { key, name -> (String, CGFloat)? in
            let header = app.buttons["section-collapse-group:sd-project:" + key]
            return header.exists && header.frame.minY < y ? (name, header.frame.minY) : nil
        }
        return above.max { $0.1 < $1.1 }?.0 ?? "?"
    }

    /// In a project's list, a task dragged onto a row of another section, into an empty section, and back out into "no section" changes its section.
    @MainActor func testProjectListSectionDrag() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--section-drag-fixture"]; app.launch(); defer { app.terminate() }
        let alphaOne = app.staticTexts["title-sd-a1"], betaOne = app.staticTexts["title-sd-b1"], loose = app.staticTexts["title-sd-loose"]
        XCTAssertTrue(alphaOne.waitForExistence(timeout: 10), "Fixture rows should appear\n" + app.debugDescription.prefix(6000)); XCTAssertTrue(betaOne.waitForExistence(timeout: 5))
        XCTAssertEqual(sectionDragSection(app, "sd-a1"), "Alpha")
        // Onto a row of another section.
        alphaOne.click(forDuration: 0.4, thenDragTo: betaOne)
        XCTAssertTrue(app.waitUntil(timeout: 8) { self.sectionDragSection(app, "sd-a1") == "Beta" }, "Alpha one moves into Beta\n" + app.debugDescription.components(separatedBy: "\n").filter { $0.contains("title-sd") || $0.contains("section-") || $0.contains("day-end") }.joined(separator: "\n"))
        // Into the empty section.
        let end = app.descendants(matching: .any)["day-end-group:sd-project:sd-empty"]
        XCTAssertTrue(end.waitForExistence(timeout: 5), "The empty section has a drop area")
        app.staticTexts["title-sd-a2"].click(forDuration: 0.4, thenDragTo: end)
        XCTAssertTrue(app.waitUntil(timeout: 8) { self.sectionDragSection(app, "sd-a2") == "Empty" }, "Alpha two moves into the empty section")
        // Out of a section into no section.
        XCTAssertTrue(loose.waitForExistence(timeout: 5))
        app.staticTexts["title-sd-b1"].click(forDuration: 0.4, thenDragTo: loose)
        XCTAssertTrue(app.waitUntil(timeout: 8) { self.sectionDragSection(app, "sd-b1") == "Tasks" }, "Beta one moves out of its section")
        // Onto a section header.
        app.staticTexts["title-sd-loose"].click(forDuration: 0.4, thenDragTo: app.buttons["section-collapse-group:sd-project:sd-a"])
        XCTAssertTrue(app.waitUntil(timeout: 8) { self.sectionDragSection(app, "sd-loose") == "Alpha" }, "A task dropped on a section header joins it")
    }

    /// A P3 task dragged above the P1 band lands at the top of its own band, not where the pointer was.
    @MainActor func testDropStaysInsidePriorityBand() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--priority-fixture"]; app.launch()
        let alpha = app.staticTexts["title-band-0"], beta = app.staticTexts["title-band-1"]
        let gamma = app.staticTexts["title-band-2"], delta = app.staticTexts["title-band-3"]
        XCTAssertTrue(delta.waitForExistence(timeout: 10))
        XCTAssertLessThan(beta.frame.minY, gamma.frame.minY, "Bands order P1 before P3")
        // Aim delta above the whole P1 band.
        delta.click(forDuration: 0.4, thenDragTo: alpha)
        sleep(1)
        XCTAssertGreaterThan(delta.frame.minY, beta.frame.minY, "The drop must stay below the P1 band")
        XCTAssertLessThan(delta.frame.minY, gamma.frame.minY, "Aimed above the band, the task lands at the top of its band")
        app.typeKey("z", modifierFlags: .command)
        sleep(1)
        XCTAssertGreaterThan(delta.frame.minY, gamma.frame.minY, "Undo restores the previous order in one step")
    }

    /// The composer shows the property chips; a manual choice replaces the parsed token and its words stay in the title.
    @MainActor func testQuickAddPropertyChipsAndManualPriority() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10))
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.textFields["quickAdd"].waitForExistence(timeout: 5))
        // The property bar always shows ghost Date / Priority / Labels buttons and "⋯" (a menu, so match any element type).
        XCTAssertTrue(app.buttons["quickChipDate"].exists)
        XCTAssertTrue(app.buttons["quickChipPriority"].exists)
        XCTAssertTrue(app.buttons["quickChipLabels"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["quickChipMore"].firstMatch.exists)
        app.typeText("Chip capture p1")
        XCTAssertTrue(app.buttons["decline-priority"].waitForExistence(timeout: 5))
        app.buttons["quickChipPriority"].click()
        app.buttons["taskPriority-2"].click()
        XCTAssertTrue(waitForDisappearance(app.buttons["decline-priority"], timeout: 3), "A chosen priority replaces the parsed token")
        XCTAssertTrue(app.buttons["quickChipPriority"].label.contains("P2"))
    }

    /// Declining the date chip keeps "tomorrow" in the title while the priority chip still applies.
    @MainActor func testDeclinedChipKeepsWordsInTitle() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture"]; app.launch()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10))
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        app.typeText("Call Sam tomorrow p1")
        XCTAssertTrue(app.buttons["decline-due_date"].waitForExistence(timeout: 5), "Date and priority chips appear while typing")
        XCTAssertTrue(app.buttons["decline-priority"].exists)
        app.buttons["decline-due_date"].click()
        XCTAssertTrue(waitForDisappearance(app.buttons["decline-due_date"], timeout: 3))
        XCTAssertTrue(app.buttons["decline-priority"].waitForExistence(timeout: 3), "Declining one group leaves the others")
        app.typeKey(.return, modifierFlags: [])
        // List rows expose their title and summary as the label ("Call Sam tomorrow, priority 1, ..."), not the value.
        let created = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ OR value BEGINSWITH %@", "Call Sam tomorrow", "Call Sam tomorrow")).firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 5), "The declined words stay in the title")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "tomorrow p1", "tomorrow p1")).firstMatch.exists, "The accepted priority left the title")
    }

    /// Clicking a link opens it (recorded in fixture mode) and leaves the row selection untouched.
    @MainActor func testLinkClickDoesNotSelectRow() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--link-fixture"]; app.launch()
        let linked = app.staticTexts["title-link-0"]
        XCTAssertTrue(linked.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["taskTitle"].exists)
        // "Read example.com › focus before Friday": the link starts after "Read ", so click a third of the way in.
        linked.coordinate(withNormalizedOffset: CGVector(dx: 0.33, dy: 0.5)).click()
        let opened = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "Would open")).firstMatch
        XCTAssertTrue(opened.waitForExistence(timeout: 5), "The click opened the link\n" + app.debugDescription.components(separatedBy: "\n").filter { $0.contains("title-link") || $0.contains("Would open") || $0.contains("taskTitle") }.joined(separator: "\n"))
        sleep(1)
        XCTAssertFalse(app.descendants(matching: .any)["taskTitle"].exists, "A link click must not select the row: \(opened.value.debugDescription)")
        app.staticTexts["title-link-1"].click()
        XCTAssertTrue(app.descendants(matching: .any)["taskTitle"].waitForExistence(timeout: 5), "A click outside the link opens the row's details popover")
    }

    /// Plan Your Day walks overdue and today's tasks; Space completes the current card and the list reflects it.
    @MainActor func testPlanSheetCompletesTask() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture"]; app.launch()
        let overdue = app.staticTexts["title-drag-fixture-0"]
        XCTAssertTrue(overdue.waitForExistence(timeout: 10))
        app.typeKey("p", modifierFlags: [.command, .option])
        let card = app.staticTexts["planCardTitle"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertEqual(card.value as? String, "Overdue sample")
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value == %@", "Today first")).firstMatch.waitForExistence(timeout: 5), "Space completes the card and advances; card now: \(card.value.debugDescription); focused: \(app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == 1")).allElementsBoundByIndex.map { $0.identifier + "/" + $0.elementType.rawValue.description })")
        app.typeKey(.rightArrow, modifierFlags: [])
        sleep(1)
        let afterFirstSkip = card.value as? String
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(app.descendants(matching: .any)["finishPlan"].waitForExistence(timeout: 5), "Skipping the rest reaches the summary; after first skip: \(afterFirstSkip ?? "nil"), now: \(card.exists ? (card.value as? String ?? "") : "no card")\n" + app.debugDescription.components(separatedBy: "\n").filter { $0.contains("Start the Day") || $0.contains("finishPlan") || $0.contains("planned") }.joined(separator: "\n"))
        app.descendants(matching: .any)["finishPlan"].click()
        XCTAssertTrue(waitForDisappearance(overdue, timeout: 5), "The completed task left Today")
        XCTAssertTrue(app.staticTexts["title-drag-fixture-1"].exists, "Skipped tasks are untouched")
    }

    /// Day ring (frames A, C, D): the hero figure, ⌘P opens Plan your day, planning a candidate shows the toast and Undo
    /// takes it back out of Today.
    @MainActor func testDayRingPlanTrayPlansAndUndoes() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-ring-fixture=a"]; app.launch()
        let figure = app.descendants(matching: .any)["todayRing"]
        XCTAssertTrue(figure.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(figure.label.contains("4 hours 30 minutes planned of 7 hours 30 minutes free"), figure.label)
        XCTAssertTrue(app.descendants(matching: .any)["duration-dr-sketch"].exists, "Today rows carry their estimate")
        app.typeKey("p", modifierFlags: .command)
        let tray = app.descendants(matching: .any)["planTray"]
        XCTAssertTrue(tray.waitForExistence(timeout: 5), "⌘P opens the tray")
        XCTAssertEqual(app.buttons["planDay"].label, "Done planning")
        let candidate = app.buttons["planCandidate-dr-newsletter"]
        XCTAssertTrue(candidate.waitForExistence(timeout: 5))
        candidate.click()
        let toast = app.descendants(matching: .any)["confirmationToast"]
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        // The toast lives 5 s and each wait costs about a second, so once it is up (it appears in the same change that plans the task)
        // the checks below read the current state, and Undo is pressed well inside its window.
        XCTAssertTrue(app.textNamed("Planned \u{201C}Draft the newsletter intro\u{201D} for today · 45m").exists, "The toast names the task and its estimate")
        XCTAssertTrue(app.staticTexts["title-dr-newsletter"].exists, "The task joins Today")
        XCTAssertFalse(candidate.exists, "and leaves the tray")
        app.buttons["undoConfirmation"].click()
        XCTAssertTrue(waitForDisappearance(app.staticTexts["title-dr-newsletter"], timeout: 5), "Undo takes it back out of Today")
        app.typeKey("p", modifierFlags: .command)
        XCTAssertTrue(waitForDisappearance(tray, timeout: 5), "⌘P again closes the tray")
    }

    /// Day ring (frame E): an overbooked day suggests the smallest task that brings it back under; Fix it moves it to tomorrow.
    @MainActor func testDayRingOverbookedFixMovesSuggestionToTomorrow() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-ring-fixture=e"]; app.launch()
        let suggestion = app.descendants(matching: .any)["overflowSuggestion"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(suggestion.shownText, "Move \u{201C}Rewrite the pitch deck\u{201D} to tomorrow?")
        app.buttons["fixOverbooked"].click()
        XCTAssertTrue(waitForDisappearance(app.staticTexts["title-dr-deck"], timeout: 5), "The suggested task leaves Today")
        XCTAssertTrue(app.descendants(matching: .any)["confirmationToast"].waitForExistence(timeout: 5))
        XCTAssertTrue(waitForDisappearance(app.buttons["fixOverbooked"], timeout: 5), "The day is back within its hours")
    }

    /// The welcome card offers "Show me" and "I know my way around"; Escape dismisses it and the list stays usable.
    @MainActor func testWelcomeCardDismisses() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture", "--onboarding"]; app.launch()
        let skip = app.buttons["skipOnboarding"]
        XCTAssertTrue(skip.waitForExistence(timeout: 10), "The welcome card appears on request")
        XCTAssertTrue(app.buttons["onboardingShowMe"].exists, "Show me is offered")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(skip, timeout: 5), "Escape dismisses the card")
        XCTAssertTrue(app.staticTexts["title-drag-fixture-1"].exists, "The list is usable afterwards")
    }

    /// "Set up your day" can be skipped or continued, and neither blocks the app.
    @MainActor func testSetUpYourDaySheetSkips() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture", "--onboarding-setup"]; app.launch()
        let skip = app.buttons["setupSkip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 10), "The sheet appears on request")
        XCTAssertTrue(app.buttons["setupContinue"].exists)
        skip.click()
        XCTAssertTrue(waitForDisappearance(skip, timeout: 5), "Skip closes the sheet")
        XCTAssertTrue(app.staticTexts["title-drag-fixture-1"].exists, "The list is usable afterwards")
    }

    /// A single click on a task opens its details popover on release; the list keeps the keyboard, modified clicks only
    /// change the selection, the row's check completes without opening, and a press that becomes a drag never opens it
    /// (and closes one that is open) while the drag still reorders.
    @MainActor func testClickOpensDetailsAndDragDoesNot() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture"]; app.launch(); defer { app.terminate() }
        let first = app.staticTexts["title-drag-fixture-1"], last = app.staticTexts["title-drag-fixture-2"]
        let title = app.descendants(matching: .any)["taskTitle"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10)); XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertLessThan(first.frame.minY, last.frame.minY)
        XCTAssertFalse(title.exists)

        // A click opens the popover for that task. (When the window is not active yet, the first click only activates
        // it, as for any table on the Mac; click again then.)
        first.click()
        if !title.waitForExistence(timeout: 3) { first.click() }
        XCTAssertTrue(title.waitForExistence(timeout: 5), "A click opens the details popover")
        XCTAssertTrue(app.waitUntil { (title.value as? String) == "Today first" }, "The popover shows the clicked task")
        // The keyboard stays with the list: ↓ moves the selection and the popover follows it.
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(app.waitUntil { (title.value as? String) == "Today last" }, "↓ moves the selection; the popover follows (title: \(String(describing: title.value)); focused: \(app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == 1")).allElementsBoundByIndex.map(\.identifier)))")
        // A click on another row moves the popover there.
        first.click()
        XCTAssertTrue(app.waitUntil { title.exists && (title.value as? String) == "Today first" }, "A click on another row shows that task")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(title, timeout: 5), "Esc closes the popover")

        // A ⌘-click adds to the selection and opens nothing.
        XCUIElement.perform(withKeyModifiers: .command) { first.click() }
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(title.exists, "A modified click only changes the selection")

        // A drag reorders and opens nothing: "Today last" dropped on the upper edge of "Today first" moves above it.
        last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .click(forDuration: 0.4, thenDragTo: first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(app.waitUntil { last.frame.minY < first.frame.minY }, "The drag reorders (\(last.frame.minY) vs \(first.frame.minY))")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(title.exists, "A drag never opens the details popover")

        // With a popover open on the lower row, dragging the upper row closes it and the drag still lands.
        first.click()
        XCTAssertTrue(app.waitUntil { title.exists && (title.value as? String) == "Today first" }, "A click on the lower row opens its popover")
        last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .click(forDuration: 0.4, thenDragTo: first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)), withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(waitForDisappearance(title, timeout: 5), "Starting a drag closes the open popover")
        XCTAssertTrue(app.waitUntil { last.frame.minY > first.frame.minY }, "The drag still reorders (\(last.frame.minY) vs \(first.frame.minY))")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(title.exists, "The popover stays closed after the drop")

        // The row's check completes the task without opening anything.
        let check = app.buttons["complete-drag-fixture-2"]
        XCTAssertTrue(check.waitForExistence(timeout: 5)); check.click()
        XCTAssertTrue(waitForDisappearance(last, timeout: 5), "The check completes the task")
        XCTAssertFalse(title.exists, "Clicking the check does not open the popover")

        // A double-click still opens it with the title focused, ready to type.
        first.doubleClick()
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Double-click opens the details popover")
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == 1 AND identifier == 'taskTitle'")).firstMatch
        XCTAssertTrue(focused.waitForExistence(timeout: 5), "Double-click focuses the title")
    }

    /// The Upcoming board's cards (a SwiftUI list): a click opens the card's popover, a drag to another day does not.
    @MainActor func testBoardCardClickOpensDetailsAndDragDoesNot() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture", "--section=upcoming"]; app.launch(); defer { app.terminate() }
        app.menuButtons["viewOptionsMenu"].click(); app.menuItems["Layout"].hover(); app.menuItems["Board"].click()
        XCTAssertTrue(app.scrollViews["upcomingBoard"].waitForExistence(timeout: 10))
        let card = app.staticTexts["title-drag-fixture-3"], title = app.descendants(matching: .any)["taskTitle"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.click()
        XCTAssertTrue(title.waitForExistence(timeout: 5), "A click on a card opens its details popover")
        XCTAssertTrue(app.waitUntil { (title.value as? String) == "Tomorrow sample" })
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(title, timeout: 5), "Esc closes the popover")
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd"; formatter.locale = Locale(identifier: "en_US_POSIX")
        let later = app.descendants(matching: .any)["day-end-" + formatter.string(from: Calendar.current.date(byAdding: .day, value: 2, to: Date())!)].firstMatch
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        let start = card.frame.midX
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click(forDuration: 0.4, thenDragTo: later.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(app.waitUntil(timeout: 8) { card.exists && abs(card.frame.midX - start) > 20 }, "The card moves to the later day")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(title.exists, "A drag never opens the details popover")
    }

    @MainActor func testNavigationPreservesDraftAndSelection() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture"]; app.launch()
        let row = app.staticTexts["title-drag-fixture-1"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["taskTitle"].exists)
        row.click()
        XCTAssertTrue(app.descendants(matching: .any)["taskTitle"].waitForExistence(timeout: 5), "A click opens the details popover")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(app.descendants(matching: .any)["taskTitle"].firstMatch, timeout: 5), "Esc closes the popover a click opened")
        row.doubleClick()
        XCTAssertTrue(app.descendants(matching: .any)["taskTitle"].waitForExistence(timeout: 5), "Double-click opens the details popover")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(app.descendants(matching: .any)["taskTitle"].firstMatch, timeout: 5), "Esc closes the popover")
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]
        input.click(); input.typeText("Unfinished today draft")
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("2", modifierFlags: .command)
        app.typeKey("n", modifierFlags: .command)
        XCTAssertEqual(input.value as? String, "")
        input.click(); input.typeText("Unfinished inbox draft")
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("1", modifierFlags: .command)
        app.typeKey("n", modifierFlags: .command)
        XCTAssertEqual(input.value as? String, "Unfinished today draft")
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("2", modifierFlags: .command)
        app.typeKey("n", modifierFlags: .command)
        XCTAssertEqual(input.value as? String, "Unfinished inbox draft")
    }

    @MainActor func testInlineDateChangeAndUndo() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture"]; app.launch()
        let row = app.staticTexts["title-drag-fixture-1"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        // Row actions live in the context menu (design review mac-r1 removed the hover buttons).
        row.rightClick()
        // The Task menu in the menu bar has its own Reschedule, so take the one in the row's context menu (the menu that offers "Edit “…”").
        let contextMenu = app.menus.containing(NSPredicate(format: "elementType == %d AND title BEGINSWITH %@", XCUIElement.ElementType.menuItem.rawValue, "Edit “")).firstMatch
        XCTAssertTrue(contextMenu.waitForExistence(timeout: 5), "The row's context menu opens")
        let reschedule = contextMenu.menuItems["Reschedule"].firstMatch
        XCTAssertTrue(reschedule.waitForExistence(timeout: 5)); reschedule.hover()
        let tomorrow = reschedule.menuItems["Tomorrow"].firstMatch
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 5)); tomorrow.click()
        XCTAssertTrue(waitForDisappearance(row, timeout: 5))
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
    }

    @MainActor func testFinderOpensCompletedTaskWithoutChangingListFilter() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--navigation-fixture"]; app.launch()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10))
        app.typeKey("f", modifierFlags: [.command, .shift])
        app.typeText("Navigation task 003")
        app.typeKey("f", modifierFlags: .command)
        let finder = app.textFields["commandBarField"]
        XCTAssertTrue(finder.waitForExistence(timeout: 5))
        finder.typeText("Archived navigation target")
        app.typeKey(.return, modifierFlags: [])
        let title = app.descendants(matching: .any)["taskTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Archived navigation target")
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "Navigation task 003")
        XCTAssertTrue(app.staticTexts["title-nav-3"].exists)
    }

    @MainActor func testFinderCancelRestoresDraftFocusAndProjectNavigation() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--navigation-fixture"]; app.launch()
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]
        XCTAssertTrue(input.waitForExistence(timeout: 10)); input.click(); input.typeText("Draft")
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(app.textFields["commandBarField"].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(app.textFields["commandBarField"], timeout: 5))
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.click(); app.typeKey(.rightArrow, modifierFlags: [])
        app.typeText(" continued")
        XCTAssertEqual(input.value as? String, "Draft continued")
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("f", modifierFlags: .command)
        let finder = app.textFields["commandBarField"]
        XCTAssertTrue(finder.waitForExistence(timeout: 5)); finder.typeText("Navigation Studio")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(finder, timeout: 5))
        XCTAssertFalse(input.exists)
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        // The placeholder is one teaching line now; the destination lives in the footer's button.
        XCTAssertEqual(input.placeholderValue, "New task — try “Call Sam tomorrow 3pm p1”")
        XCTAssertTrue(app.eventuallyLabel(app.buttons["quickDestination"], "Destination, Navigation Studio"), "The new task goes to the project the Finder opened: \(app.buttons["quickDestination"].label)")
    }

    @MainActor func testListScrollRestoresAcrossCalendarAndAfterDeletion() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--navigation-fixture"]; app.launch()
        let list = app.outlines["taskList"]
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let target = app.staticTexts["title-nav-40"]
        for _ in 0..<8 {
            if target.isHittable { break }
            list.scroll(byDeltaX: 0, deltaY: -400)
        }
        XCTAssertTrue(target.isHittable, "Long-list fixture should scroll to task 40")
        let beforeImage = app.windows.firstMatch.screenshot()
        let before = XCTAttachment(screenshot: beforeImage); before.name = "Before restore"; before.lifetime = .keepAlways; add(before)
        app.typeKey("4", modifierFlags: .command)
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(app.outlines["taskList"].waitForExistence(timeout: 5))
        let afterImage = app.windows.firstMatch.screenshot()
        let after = XCTAttachment(screenshot: afterImage); after.name = "After restore"; after.lifetime = .keepAlways; add(after)
        try assertSameListViewport(beforeImage, afterImage)
        target.click(); app.typeKey(.delete, modifierFlags: .command)
        XCTAssertTrue(waitForDisappearance(target, timeout: 5))
        let deletionImage = app.windows.firstMatch.screenshot()
        let deleted = XCTAttachment(screenshot: deletionImage); deleted.name = "After deletion"; deleted.lifetime = .keepAlways; add(deleted)
        let successor = app.staticTexts["title-nav-41"]
        XCTAssertTrue(successor.exists)
        app.typeKey("2", modifierFlags: .command)
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(successor.exists)
        let returnedImage = app.windows.firstMatch.screenshot()
        let returned = XCTAttachment(screenshot: returnedImage); returned.name = "Return after deletion"; returned.lifetime = .keepAlways; add(returned)
        try assertSameListViewport(deletionImage, returnedImage)
    }

    @MainActor func testFinderKeyboardSelectionAndCommand() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--navigation-fixture"]; app.launch()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10))
        app.typeKey("f", modifierFlags: .command)
        let finder = app.textFields["commandBarField"]
        XCTAssertTrue(finder.waitForExistence(timeout: 5)); finder.typeText("Navigation task 00")
        // Equal matches keep the store's order (priority first), so name the second result by what the list shows rather than by its number.
        let results = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'finder-task-'"))
        XCTAssertTrue(results.element(boundBy: 1).waitForExistence(timeout: 5))
        let second = results.element(boundBy: 1).label
        XCTAssertNotEqual(second, results.element(boundBy: 0).label)
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        let title = app.descendants(matching: .any)["taskTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, second, "Down then Return opens the second result")
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(finder.waitForExistence(timeout: 5)); finder.typeText("New Project")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.textFields["recordName"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].click()
    }

    @MainActor func testCompletedFilterBelongsToItsDestination() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--navigation-fixture"]; app.launch()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10))
        app.typeKey("5", modifierFlags: .command)
        let archived = app.staticTexts["title-nav-archived"]
        XCTAssertFalse(archived.exists)
        app.menuButtons["viewOptionsMenu"].click(); app.menuItems["Filter"].hover(); app.menuItems["Show Completed"].click()
        XCTAssertTrue(archived.waitForExistence(timeout: 5))
        app.typeKey("1", modifierFlags: .command)
        XCTAssertFalse(archived.exists, "Today should retain its own completed filter")
        app.typeKey("5", modifierFlags: .command)
        XCTAssertTrue(archived.waitForExistence(timeout: 5))
    }

    @MainActor func testAccountLoginAndTodoistAreReachableFromSidebar() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture"]; app.launch()
        // Local mode: the sidebar foot is a one-row "On this Mac" footer whose Sign In… opens the sign-in screen (it replaced the sidebar account menu).
        XCTAssertTrue(app.descendants(matching: .any)["localSignInCard"].waitForExistence(timeout: 10), app.debugDescription)
        let sidebarSignIn = app.buttons["sidebarSignIn"]
        XCTAssertTrue(sidebarSignIn.waitForExistence(timeout: 5)); sidebarSignIn.click()
        XCTAssertTrue(app.textFields["authEmail"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.secureTextFields["authPassword"].exists)
        XCTAssertTrue(app.buttons["googleSignIn"].exists)
        app.buttons["Cancel"].click()  // the sign-in sheet's only way out is Cancel (Esc)
        // The Account menu's Manage Account… shows the Account pane with its own Sign In….
        app.menuCommand("Account", "Manage Account…")
        XCTAssertTrue(app.buttons["accountSignIn"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["accountSignIn"].click()
        XCTAssertTrue(app.textFields["authEmail"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].click()  // the sign-in sheet's only way out is Cancel (Esc)
        app.menuBars.menuBarItems["Account"].click()
        app.menuBars.menuBarItems["Account"].menus.menuItems["Import…"].click(); app.buttons["importSource-todoist"].firstMatch.click()
        XCTAssertTrue(app.descendants(matching: .any)["todoistImportSettings"].waitForExistence(timeout: 5))
        // The Import pane's own Sign In… (the sidebar card has one with the same title, so exclude it by identifier).
        // Import is a sheet over Settings ▸ Account now; its own Sign In… is the one in the sheet.
        let importSignIn = app.sheets.buttons["Sign In…"].firstMatch
        XCTAssertTrue(importSignIn.waitForExistence(timeout: 5), app.debugDescription); importSignIn.click()
        XCTAssertTrue(app.textFields["authEmail"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].click()  // the sign-in sheet's only way out is Cancel (Esc)
    }

    @MainActor func testPastingCommentImageSavesAttachmentAndPreservesText() throws {
        let board = NSPasteboard.general
        let saved = board.pasteboardItems?.map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
        } ?? []
        var lastChange = board.changeCount
        defer {
            if board.changeCount == lastChange {
                board.clearContents()
                let restored = saved.map { values in let item = NSPasteboardItem(); for (type, data) in values { item.setData(data, forType: type) }; return item }
                board.writeObjects(restored)
            }
        }
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-drag-fixture"]; app.launch()
        let row = app.staticTexts["title-drag-fixture-1"]
        XCTAssertTrue(row.waitForExistence(timeout: 10)); row.doubleClick()  // a click only selects; double-click opens the details popover
        let editor = app.textViews["commentEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let form = app.scrollViews.containing(.textView, identifier: "commentEditor").firstMatch
        for _ in 0..<5 { if editor.isHittable { break }; form.scroll(byDeltaX: 0, deltaY: -400) }
        editor.click(); editor.typeText("Keep this text")
        let image = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in NSColor.systemBlue.setFill(); rect.fill(); return true }
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        board.clearContents(); board.setData(png, forType: .png); lastChange = board.changeCount
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(app.buttons["commentImageAttachment"].waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Keep this text")
        board.clearContents(); board.setString(" and more", forType: .string); lastChange = board.changeCount
        app.typeKey("v", modifierFlags: .command)
        XCTAssertEqual(editor.value as? String, "Keep this text and more")
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch()
        XCTAssertTrue(row.waitForExistence(timeout: 10)); row.doubleClick()
        XCTAssertTrue(app.buttons["commentImageAttachment"].waitForExistence(timeout: 5), "Image-only comment should be saved without submitting the text draft")
    }

    /// Renders the report screenshots into the runner's temporary directory (printed in the log) when
    /// TEST_RUNNER_TASKFOLD_SCREENSHOTS=1 is passed to xcodebuild.
    @MainActor func testCaptureScreenshots() throws {
        guard ProcessInfo.processInfo.environment["TASKFOLD_SCREENSHOTS"] == "1" else { throw XCTSkip("Screenshots not requested") }
        let directory = FileManager.default.temporaryDirectory.appending(path: "taskfold-screenshots").path
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        print("TASKFOLD_SCREENSHOT_DIR=\(directory)")
        let shots: [(String, [String])] = [
            ("today-light", ["--preview", "--section=today", "--appearance=light", "--select-title=Make time for the big idea"]),
            ("today-dark", ["--preview", "--section=today", "--appearance=dark", "--select-title=Make time for the big idea"]),
            ("upcoming-light", ["--preview", "--section=upcoming", "--appearance=light"]),
            ("calendar-week-light", ["--preview", "--section=calendar", "--calendar-mode=week", "--appearance=light", "--select-title=Review the onboarding flow"]),
            ("calendar-month-dark", ["--preview", "--section=calendar", "--calendar-mode=month", "--appearance=dark"]),
            ("calendar-year-light", ["--preview", "--section=calendar", "--calendar-mode=year", "--appearance=light"]),
            ("today-sky-accent", ["--preview", "--section=today", "--appearance=light", "--accent=sky", "--select-title=Make time for the big idea"]),
        ]
        for (name, arguments) in shots {
            let app = XCUIApplication(); app.launchArguments = arguments; app.launch()
            XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
            sleep(2)
            let png = app.windows.firstMatch.screenshot().pngRepresentation
            try png.write(to: URL(fileURLWithPath: directory).appending(path: "\(name).png"))
            app.terminate()
        }
        // The welcome card and "Set up your day".
        let tour = XCUIApplication(); tour.launchArguments = ["--preview", "--onboarding", "--appearance=light"]; tour.launch()
        XCTAssertTrue(tour.buttons["skipOnboarding"].waitForExistence(timeout: 10)); sleep(2)
        let sheet = tour.sheets.firstMatch.exists ? tour.sheets.firstMatch : tour.windows.firstMatch
        try sheet.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: directory).appending(path: "onboarding-welcome.png"))
        tour.terminate()
        // Quick-add with chips: type a sentence the parser understands, capture before submitting.
        let chips = XCUIApplication(); chips.launchArguments = ["--preview", "--section=today", "--appearance=light"]; chips.launch()
        XCTAssertTrue(chips.windows.firstMatch.waitForExistence(timeout: 10)); sleep(1)
        chips.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(chips.textFields["quickAdd"].waitForExistence(timeout: 5))
        chips.typeText("Call the studio tomorrow at 14.30 p2 #calls")
        sleep(1)
        try chips.windows.firstMatch.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: directory).appending(path: "quick-add-chips.png"))
        chips.terminate()
        // Settings ▸ Account with the security actions previewed.
        let settings = XCUIApplication(); settings.launchArguments = ["--preview", "--preview-account", "--appearance=light"]; settings.launch()
        XCTAssertTrue(settings.windows.firstMatch.waitForExistence(timeout: 10)); sleep(1)
        settings.menuButtons["accountMenu"].click()
        settings.menuItems["Account…"].click()
        let changeEmail = settings.descendants(matching: .any)["changeEmail"]
        XCTAssertTrue(changeEmail.waitForExistence(timeout: 10), "The Account tab should open in the Settings window"); sleep(1)
        let window = settings.windows.allElementsBoundByIndex.first { $0.descendants(matching: .any)["changeEmail"].exists } ?? settings.windows.firstMatch
        try window.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: directory).appending(path: "settings-account.png"))
        settings.terminate()
    }

    /// NSTableView accessibility can return estimated/stale row frames after rebuilding.
    /// Compare the actual rendered task-text region, excluding toolbar and sidebar.
    private func assertSameListViewport(_ before: XCUIScreenshot, _ after: XCUIScreenshot,
                                        file: StaticString = #filePath, line: UInt = #line) throws {
        let left = try XCTUnwrap(NSBitmapImageRep(data: before.pngRepresentation))
        let right = try XCTUnwrap(NSBitmapImageRep(data: after.pngRepresentation))
        XCTAssertEqual(left.pixelsWide, right.pixelsWide, file: file, line: line)
        XCTAssertEqual(left.pixelsHigh, right.pixelsHigh, file: file, line: line)
        guard left.pixelsWide == right.pixelsWide, left.pixelsHigh == right.pixelsHigh else { return }
        var ink = 0, different = 0
        for y in stride(from: left.pixelsHigh / 5, to: left.pixelsHigh * 9 / 10, by: 3) {
            for x in stride(from: left.pixelsWide / 3, to: left.pixelsWide * 7 / 10, by: 3) {
                guard let a = left.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      let b = right.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if min(a.redComponent, a.greenComponent, a.blueComponent, b.redComponent, b.greenComponent, b.blueComponent) > 0.7 { continue }
                ink += 1
                if max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent), abs(a.blueComponent - b.blueComponent)) > 0.08 { different += 1 }
            }
        }
        XCTAssertGreaterThan(ink, 100, "The comparison must include visible task text", file: file, line: line)
        XCTAssertLessThan(Double(different) / Double(max(ink, 1)), 0.08, "Returning should preserve the rendered list position", file: file, line: line)
    }

    private func renderedText(_ element: XCUIElement) -> String {
        if let value = element.value as? String, !value.isEmpty { return value }
        return element.label
    }

    private func retainWindow(_ app: XCUIApplication, name: String) {
        let capture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        capture.name = name; capture.lifetime = .keepAlways; add(capture)
    }

    private func waitForDisappearance(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "exists == false")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
    @MainActor func testPinnedNoteReadEditUnpinUndoAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--pinned-notes-seed", "--widget-action-testing", "--pinned-notes-testing"]; app.launch()
        XCTAssertTrue(app.staticTexts["noteProjection"].waitForExistence(timeout: 10)); XCTAssertEqual(renderedText(app.staticTexts["noteProjection"]), "Notes: 2 · Private: hidden")
        app.menuCommand("Window", "Pinned Notes"); XCTAssertTrue(app.buttons["pinnedNote-note-first"].waitForExistence(timeout: 5)); app.buttons["pinnedNote-note-first"].click()
        XCTAssertTrue(app.staticTexts["pinnedNoteText"].waitForExistence(timeout: 5)); XCTAssertTrue(renderedText(app.staticTexts["pinnedNoteText"]).contains("Final instruction"))
        app.buttons["editPinnedNote"].click()
        let input = app.descendants(matching: .any).matching(identifier: "taskDescription").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.click(); input.typeText("\nEdited on Mac.")
        XCTAssertTrue(app.buttons["Done"].exists, "Return in notes must insert a line break rather than close the editor")
        XCTAssertTrue((input.value as? String ?? "").contains("\nEdited on Mac."))
        app.buttons["Done"].click(); XCTAssertTrue(renderedText(app.staticTexts["pinnedNoteText"]).contains("Edited on Mac."))
        retainWindow(app, name: "Pinned note edited on Mac")
        app.buttons["unpinNote"].click(); app.buttons["closePinnedNotes"].click()
        XCTAssertEqual(renderedText(app.staticTexts["noteProjection"]), "Notes: 1 · Private: hidden")
        app.typeKey("z", modifierFlags: .command); XCTAssertEqual(renderedText(app.staticTexts["noteProjection"]), "Notes: 2 · Private: hidden")
        app.terminate(); app.launchArguments.removeAll { $0 == "--pinned-notes-seed" }; app.launch()
        XCTAssertTrue(app.staticTexts["noteProjection"].waitForExistence(timeout: 10)); XCTAssertEqual(renderedText(app.staticTexts["noteProjection"]), "Notes: 2 · Private: hidden")
        app.menuCommand("Window", "Pinned Notes"); app.buttons["pinnedNote-note-first"].click()
        XCTAssertTrue(app.staticTexts["pinnedNoteText"].waitForExistence(timeout: 5))
        XCTAssertTrue(renderedText(app.staticTexts["pinnedNoteText"]).contains("Edited on Mac."))
        retainWindow(app, name: "Pinned note edit survives Mac relaunch")
        app.terminate()
    }

}

extension TaskfoldMacUITests {
    @MainActor func testProjectPulseCurrentScopeRecordedHistoryAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--project-pulse-seed"]; app.launch()
        XCTAssertTrue(app.menuBars.menuBarItems["Window"].waitForExistence(timeout: 10)); app.menuCommand("Window", "Project Pulse")
        let picker = app.descendants(matching: .any).matching(identifier: "pulseProjectPicker").firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5)); picker.click(); picker.menuItems["Studio"].click()
        XCTAssertTrue(app.staticTexts["pulseProgress"].waitForExistence(timeout: 5)); XCTAssertEqual(renderedText(app.staticTexts["pulseProgress"]), "1 of 3 completed")
        let counts = app.staticTexts["pulseActivityCounts"]
        for _ in 0..<8 where !counts.isHittable { app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -350) }
        XCTAssertEqual(renderedText(counts), "2 completion events · 1 reopen event")
        XCTAssertTrue(renderedText(app.staticTexts["pulseHistoryCoverage"]).contains("Earlier work has no recorded timeline."))
        retainWindow(app, name: "Project pulse history on Mac")
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch()
        XCTAssertTrue(app.menuBars.menuBarItems["Window"].waitForExistence(timeout: 10)); app.menuCommand("Window", "Project Pulse")
        let again = app.descendants(matching: .any).matching(identifier: "pulseProjectPicker").firstMatch
        again.click(); again.menuItems["Studio"].click()
        XCTAssertEqual(renderedText(app.staticTexts["pulseProgress"]), "1 of 3 completed")
        for _ in 0..<8 where !counts.isHittable { app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -350) }
        XCTAssertEqual(renderedText(counts), "2 completion events · 1 reopen event"); app.terminate()
    }
}

extension TaskfoldMacUITests {
    @MainActor func testPulseWidgetPublicationAndCurrentProjectRoute() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--project-pulse-seed", "--widget-action-testing", "--pulse-widget-testing"]; app.launch()
        XCTAssertTrue(app.staticTexts["pulseProjection"].waitForExistence(timeout: 10)); XCTAssertEqual(app.staticTexts["pulseProjection"].shownText, "Pulse: 1/3 · 2 completion events · 1 reopen events")
        app.links["pulseWidgetOpen"].click()
        XCTAssertTrue(app.staticTexts["pulseProgress"].waitForExistence(timeout: 5)); XCTAssertEqual(app.staticTexts["pulseProgress"].shownText, "1 of 3 completed")
        let counts = app.staticTexts["pulseActivityCounts"]
        for _ in 0..<8 where !counts.isHittable { app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -300) }
        XCTAssertEqual(counts.shownText, "2 completion events · 1 reopen event")
        app.buttons["closeProjectPulse"].click(); app.terminate()
    }
}


extension TaskfoldMacUITests {
    @MainActor func testPendingReminderRouteEditorAndRejectedWorkspaceReentry() throws {
        let app=XCUIApplication(); app.launchArguments=["--uitesting","--reminder-route-testing","--widget-action-testing"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["holdReminderRoute"].waitForExistence(timeout:10)); app.buttons["holdReminderRoute"].click(); app.buttons["renewReminderWorkspace"].click(); app.buttons["releaseReminderRoute"].click()
        let ignored=XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@ OR label == %@","Ignored","Ignored"),object:app.staticTexts["reminderRouteOutcome"])
        XCTAssertEqual(XCTWaiter.wait(for:[ignored],timeout:5),.completed); XCTAssertFalse(app.descendants(matching:.any)["taskTitle"].exists)
        app.buttons["holdReminderRoute"].click(); app.buttons["releaseReminderRoute"].click()
        XCTAssertTrue(app.descendants(matching:.any)["taskTitle"].waitForExistence(timeout:5)); XCTAssertEqual(app.descendants(matching:.any)["taskTitle"].value as? String,"Reminder route check")
        app.buttons["endReminderRouteFixture"].click()
    }
}


extension TaskfoldMacUITests {
    @MainActor func testEarlierReminderSignatureOpensCurrentEditor() throws {
        let app=XCUIApplication(); app.launchArguments=["--uitesting","--reminder-route-testing","--widget-action-testing"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["openLegacyReminderRoute"].waitForExistence(timeout:10)); app.buttons["openLegacyReminderRoute"].click()
        let title=app.descendants(matching:.any)["taskTitle"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout:5)); XCTAssertEqual(title.value as? String,"Reminder route check")
        app.buttons["endReminderRouteFixture"].click()
    }
}

extension TaskfoldMacUITests {
    @MainActor func testEarlierReminderCannotOpenRecreatedTaskAndCurrentReminderStillWorks() throws {
        let app=XCUIApplication(); app.launchArguments=["--uitesting","--reminder-route-testing","--widget-action-testing"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["holdReminderRoute"].waitForExistence(timeout:10)); app.buttons["holdReminderRoute"].click()
        app.buttons["restoreReminderTask"].click(); app.buttons["releaseReminderRoute"].click()
        let ignored=XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@ OR label == %@","Ignored","Ignored"),object:app.staticTexts["reminderRouteOutcome"])
        XCTAssertEqual(XCTWaiter.wait(for:[ignored],timeout:5),.completed)
        XCTAssertFalse(app.descendants(matching:.any)["taskTitle"].firstMatch.exists)
        app.buttons["holdReminderRoute"].click(); app.buttons["releaseReminderRoute"].click()
        let title=app.descendants(matching:.any)["taskTitle"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout:5)); XCTAssertEqual(title.value as? String,"Reminder route check")
        app.buttons["endReminderRouteFixture"].click()  // the routed task opens in the inspector now, with no sheet to cancel
    }
}


extension TaskfoldMacUITests {
    @MainActor func testFocusSearchDuplicateContextCancelAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--focus-session-seed", "--focus-catalog-seed"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.menuBars.menuBarItems["Task"].waitForExistence(timeout: 10)); app.menuCommand("Task", "Start Focus Session…")
        app.buttons["focusTaskPicker"].click()
        let search = app.descendants(matching: .any)["focusTaskSearch"].firstMatch; XCTAssertTrue(search.waitForExistence(timeout: 5)); search.click(); search.typeText("proposal")
        let home = app.buttons["focusTaskChoice-aaaaaaaa-aaaa-4aaa-8aaa-000000001249"], studio = app.buttons["focusTaskChoice-aaaaaaaa-aaaa-4aaa-8aaa-000000001248"]
        XCTAssertTrue(home.waitForExistence(timeout: 5)); XCTAssertTrue(studio.exists); XCTAssertTrue(home.label.contains("Home")); XCTAssertTrue(studio.label.contains("Client launch"))
        home.click(); app.buttons["focusTaskPicker"].click(); app.buttons["cancelFocusTaskChoice"].click()
        XCTAssertTrue(app.buttons["focusTaskPicker"].label.contains("Home")); app.buttons["startFocus"].click()
        XCTAssertTrue(app.staticTexts["focusStatus"].waitForExistence(timeout: 5)); XCTAssertEqual(renderedText(app.staticTexts["focusTaskContext"]), "Home"); app.buttons["pauseResumeFocus"].click()
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch(); app.menuCommand("Task", "Start Focus Session…")
        XCTAssertEqual(renderedText(app.staticTexts["focusStatus"]), "Paused"); XCTAssertEqual(renderedText(app.staticTexts["focusTaskContext"]), "Home")
        retainWindow(app, name: "Focus paused context after Mac relaunch")
    }
}

extension TaskfoldMacUITests {
    @MainActor func testElapsedFilterMinuteRefreshValidationAndRelaunch() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--clock-window-testing", "--clock-window-fixture"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.menuBars.menuBarItems["File"].waitForExistence(timeout: 10)); app.menuCommand("File", "New Filter…")
        let name = "Next minute " + String(UUID().uuidString.prefix(6))
        let field = app.textFields["savedViewName"]; XCTAssertTrue(field.waitForExistence(timeout: 5)); field.click(); field.typeText(name)
        app.descendants(matching: .any)["advancedFilter"].click()
        let expression = app.textFields["filterExpression"]; XCTAssertTrue(expression.waitForExistence(timeout: 5)); app.buttons["clearFilterExpression"].click(); expression.click(); expression.typeText("date before:+169 hours")
        XCTAssertFalse(app.buttons["saveSavedView"].isEnabled)
        app.buttons["clearFilterExpression"].click(); expression.click(); expression.typeText("date before:+1 minute"); XCTAssertTrue(app.buttons["saveSavedView"].isEnabled); app.buttons["saveSavedView"].click()
        let view = app.outlines["Sidebar"].staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", name, name)).firstMatch; XCTAssertTrue(view.waitForExistence(timeout: 5)); view.click()  // sidebar only: the selected filter's name is also the window title
        XCTAssertTrue(app.buttons["Complete Window past"].waitForExistence(timeout: 5)); XCTAssertFalse(app.buttons["Complete Window boundary"].exists)
        app.buttons["calendarFixtureAdvanceWindow"].click()
        XCTAssertTrue(app.buttons["Complete Window boundary"].waitForExistence(timeout: 5)); XCTAssertFalse(app.buttons["Complete Window later"].exists)
        XCTAssertEqual(app.staticTexts["calendarFixtureWindowStatus"].shownText, "Task plans unchanged")
        app.terminate(); app.launchArguments = ["--uitesting", "--clock-window-testing", "--clock-window-shifted"]; app.launch(); XCTAssertTrue(view.waitForExistence(timeout: 5)); view.click()
        XCTAssertTrue(app.buttons["Complete Window boundary"].waitForExistence(timeout: 5)); for title in ["Window later", "Window all day", "Window deadline only"] { XCTAssertFalse(app.buttons["Complete " + title].exists) }
        view.rightClick(); app.menuItems["Edit Filter…"].click()
        let value = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@", "filterConditionValue-")).firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 5)); XCTAssertEqual(value.value as? String, "+1 minute"); app.buttons["Cancel"].click()
    }
}


extension TaskfoldMacUITests {
    @MainActor func testDatePhrasePreferencesGeneralSettingsPersist() throws {
        let app=XCUIApplication();app.launchArguments=["--uitesting","--date-phrase-testing","--date-phrase-fixture","--open-settings=general"];app.launch();defer { app.terminate() }
        let week=app.popUpButtons["datePhraseNextWeek"].firstMatch
        XCTAssertTrue(week.waitForExistence(timeout:8));week.click();app.menuItems["Friday"].firstMatch.click()
        let weekend=app.popUpButtons["datePhraseWeekend"].firstMatch;weekend.click();app.menuItems["Sunday"].firstMatch.click()
        XCTAssertTrue(week.value as? String=="Friday");XCTAssertTrue(weekend.value as? String=="Sunday")
        app.terminate();app.launchArguments.removeAll { $0=="--date-phrase-fixture" };app.launch()
        XCTAssertTrue(week.waitForExistence(timeout:8));XCTAssertTrue(week.value as? String=="Friday");XCTAssertTrue(weekend.value as? String=="Sunday")
    }
}


extension TaskfoldMacUITests {
    @MainActor func testLiveLocalToCloudProfileAndPhoneEditReceive() throws {
        let fixtureURL = URL(fileURLWithPath: "/private/tmp/taskfold-live-verification.json")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else { throw XCTSkip("Disposable continuity account not configured") }
        let fixture = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: fixtureURL))
        let account = try XCTUnwrap(fixture["userID"])
        guard UUID(uuidString: account) != nil,
              fixture["email"] == "taskfold-continuity-" + account + "@example.invalid" else {
            throw XCTSkip("Native cloud walk requires the disposable account namespace")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--live-auth-ui-test"]
        app.launch(); defer { app.terminate() }
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Account"].firstMatch.waitForExistence(timeout: 8))
        app.buttons["Account"].firstMatch.click()
        let login = app.buttons["accountSignIn"]
        XCTAssertTrue(login.waitForExistence(timeout: 5)); login.click()
        let email = app.textFields["authEmail"], password = app.secureTextFields["authPassword"]
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        email.click(); email.typeText(try XCTUnwrap(fixture["email"]))
        password.click(); password.typeText(try XCTUnwrap(fixture["password"]))
        app.buttons["nativeSignIn"].click()
        XCTAssertTrue(app.buttons["Save Profile"].waitForExistence(timeout: 25), "Cloud account must replace the local Account form")
        let name = app.windows["Account"].textFields.firstMatch
        XCTAssertTrue(name.exists, "Account form must expose its profile-name field")
        XCTAssertEqual(name.value as? String, "Native Handoff Test", "Untouched profile draft must follow the signed-in account")
        retainWindow(app, name: "Local to cloud profile draft on Mac")
        app.typeKey("w", modifierFlags: .command)
        app.typeKey("2", modifierFlags: .command)
        let title = "Continuity 9a8bfc3d revised"
        let row = app.descendants(matching: .any)["title-101fbaab-af99-480c-97a6-4876bc3e7389"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15)); row.click()
        let editor = app.descendants(matching: .any)["taskTitle"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5)); XCTAssertEqual(editor.value as? String, title)
        let notes = app.descendants(matching: .any)["taskDescription"].firstMatch
        XCTAssertEqual(notes.value as? String, "Created in the native Mac app for device-switch verification.")
        retainWindow(app, name: "Phone edit received in native Mac inspector")
        XCTAssertEqual(notesPinned(app), 0, "Disposable task should begin unpinned")
        togglePinnedNotes(app); XCTAssertEqual(notesPinned(app), 1)
        app.menuCommand("Task", "Start Focus Session…")
        app.buttons["focusTaskPicker"].click()
        let search = app.descendants(matching: .any)["focusTaskSearch"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5)); search.click(); search.typeText("Continuity")
        let choice = app.buttons["focusTaskChoice-101fbaab-af99-480c-97a6-4876bc3e7389"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5)); choice.click()
        app.buttons["startFocus"].click(); app.buttons["pauseResumeFocus"].click()
        XCTAssertEqual(renderedText(app.staticTexts["focusStatus"]), "Paused")
        retainWindow(app, name: "Cloud task pinned and Focus paused on Mac")
        app.buttons["closeFocusSession"].click()
        app.typeKey("r", modifierFlags: .command)
    }
}


extension TaskfoldMacUITests {
    @MainActor func testLivePhoneNoteAndEndedFocusReturnToMac() throws {
        let fixtureURL = URL(fileURLWithPath: "/private/tmp/taskfold-live-verification.json")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else { throw XCTSkip("Disposable continuity account not configured") }
        let fixture = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: fixtureURL))
        guard fixture["userID"] == "9a8bfc3d-42ec-4c89-8f1d-c830b2215152",
              fixture["email"] == "taskfold-continuity-9a8bfc3d-42ec-4c89-8f1d-c830b2215152@example.invalid" else { throw XCTSkip("Disposable fixture required") }
        let app = XCUIApplication(); app.launchArguments = []; app.launch(); defer { app.terminate() }
        for pass in 0..<2 {
            app.typeKey("2", modifierFlags: .command)
            let row = app.descendants(matching: .any)["title-101fbaab-af99-480c-97a6-4876bc3e7389"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20)); row.click()
            let notes = app.descendants(matching: .any)["taskDescription"].firstMatch
            XCTAssertTrue(notes.waitForExistence(timeout: 5))
            let received = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "Phone added a durable handoff note."), object: notes)
            XCTAssertEqual(XCTWaiter.wait(for: [received], timeout: 20), .completed)
            XCTAssertTrue((notes.value as? String ?? "").contains("Created in the native Mac app for device-switch verification."))
            XCTAssertEqual(notesPinned(app), 1)
            retainWindow(app, name: "Phone note and Mac pin retained — pass \(pass)")
            app.menuCommand("Task", "Start Focus Session…")
            let status = app.staticTexts["focusStatus"]
            XCTAssertTrue(status.waitForExistence(timeout: 5))
            let ended = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@ OR label == %@", "Session ended", "Session ended"), object: status)
            XCTAssertEqual(XCTWaiter.wait(for: [ended], timeout: 20), .completed)
            XCTAssertEqual(renderedText(app.staticTexts["focusTaskTitle"]), "Continuity 9a8bfc3d revised")
            retainWindow(app, name: "Phone-ended Focus received on Mac — pass \(pass)")
            app.buttons["closeFocusSession"].click()
            if pass == 0 { app.terminate(); app.launch() }
        }
    }

    /// Checks the native-created cloud organization without rebuilding or seeding data.
    @MainActor func testLiveOrganizationAndFilterPersistAfterMacRelaunch() throws {
        let fixtureURL = URL(fileURLWithPath: "/private/tmp/taskfold-live-verification.json")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else { throw XCTSkip("Disposable continuity account not configured") }
        let fixture = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: fixtureURL))
        guard fixture["userID"] == "9a8bfc3d-42ec-4c89-8f1d-c830b2215152" else { throw XCTSkip("Dedicated organization fixture required") }
        let app = XCUIApplication(); app.launchArguments = []; app.launch(); defer { app.terminate() }
        for pass in 0..<2 {
            let project = app.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", "Continuity Studio", "Continuity Studio")).firstMatch
            XCTAssertTrue(project.waitForExistence(timeout: 15)); project.click()
            let row = app.descendants(matching: .any)["title-101fbaab-af99-480c-97a6-4876bc3e7389"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10)); row.click()
            openDestination(app)
            let section = app.popUpButtons.matching(NSPredicate(format: "value == %@", "Ready")).firstMatch
            XCTAssertTrue(section.waitForExistence(timeout: 5)); XCTAssertEqual(section.value as? String, "Ready")
            XCTAssertTrue(app.popUpButtons.matching(NSPredicate(format: "value == %@", "Continuity Studio")).firstMatch.exists)
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(detailsScroll(app).staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", "handoff", "handoff")).firstMatch.exists)
            XCTAssertEqual(notesPinned(app), 1)
            XCTAssertEqual(app.descendants(matching: .any)["taskDescription"].firstMatch.value as? String, "\nPhone added a durable handoff note.Created in the native Mac app for device-switch verification.")
            retainWindow(app, name: "Native Mac project section label and notes — pass \(pass)")
            let filter = app.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", "Handoff priorities", "Handoff priorities")).firstMatch
            XCTAssertTrue(filter.exists); filter.click()
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            retainWindow(app, name: "Native Mac label priority filter — pass \(pass)")
            if pass == 0 { app.terminate(); app.launch() }
        }
    }

    @MainActor func testLivePhoneOfflineOrganizationRenameReturnsToMac() throws {
        let fixtureURL = URL(fileURLWithPath: "/private/tmp/taskfold-live-verification.json")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else { throw XCTSkip("Disposable continuity account not configured") }
        let fixture = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: fixtureURL))
        guard fixture["userID"] == "9a8bfc3d-42ec-4c89-8f1d-c830b2215152" else { throw XCTSkip("Dedicated organization fixture required") }
        let app = XCUIApplication(); app.launchArguments = []; app.launch(); defer { app.terminate() }
        for pass in 0..<2 {
            let project = app.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", "Continuity Studio revised", "Continuity Studio revised")).firstMatch
            XCTAssertTrue(project.waitForExistence(timeout: 20)); project.click()
            let row = app.descendants(matching: .any)["title-101fbaab-af99-480c-97a6-4876bc3e7389"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10)); row.click()
            openDestination(app)
            XCTAssertTrue(app.popUpButtons.matching(NSPredicate(format: "value == %@", "Ready on phone")).firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(app.popUpButtons.matching(NSPredicate(format: "value == %@", "Continuity Studio revised")).firstMatch.exists)
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertEqual(app.descendants(matching: .any)["taskDescription"].firstMatch.value as? String, "\nPhone added a durable handoff note.Created in the native Mac app for device-switch verification.")
            XCTAssertEqual(notesPinned(app), 1)
            retainWindow(app, name: "Phone offline project and section renames received on Mac — pass \(pass)")
            let label = app.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", "handoff-ready", "handoff-ready")).firstMatch
            XCTAssertTrue(label.exists); label.click(); XCTAssertTrue(row.waitForExistence(timeout: 5))
            let filter = app.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", "Handoff priorities", "Handoff priorities")).firstMatch
            XCTAssertTrue(filter.exists); filter.click(); XCTAssertTrue(row.waitForExistence(timeout: 5))
            retainWindow(app, name: "Mac filter retains original task after phone label rename — pass \(pass)")
            if pass == 0 { app.terminate(); app.launch() }
        }
    }

    @MainActor func testLiveRichPlanningCaptureOnMac() throws {
        let fixtureURL = URL(fileURLWithPath: "/private/tmp/taskfold-live-verification.json")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else { throw XCTSkip("Disposable continuity account not configured") }
        let fixture = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: fixtureURL))
        guard fixture["userID"] == "9a8bfc3d-42ec-4c89-8f1d-c830b2215152" else { throw XCTSkip("Dedicated planning fixture required") }
        let app = XCUIApplication(); app.launchArguments = []; app.launch(); defer { app.terminate() }
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.click()
        input.typeText(#"Planning 9a8bfc3d #"Continuity Studio revised" /"Ready on phone" @"handoff-ready" p1 every day from 3 January 2028 until 5 January 2028 for 3 occurrences at 09:00 ~45m {6 January 2028} !15mb !30mb"#)
        for field in ["project_id", "section_id", "labels", "priority", "recurrence", "due_time", "duration_minutes", "deadline_date"] {
            XCTAssertTrue(app.buttons["decline-" + field].waitForExistence(timeout: 5), "Missing capture chip: \(field)")
        }
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "decline-reminder_specs:")).count, 2)
        let summary = renderedText(app.descendants(matching: .any)["quickRepeatSummary"].firstMatch)
        for phrase in ["Every day", "2028-01-05", "3 left"] { XCTAssertTrue(summary.contains(phrase), summary) }
        retainWindow(app, name: "Native Mac rich planning capture preview")
        app.buttons["quickAddSubmit"].click()
        let complete = app.buttons["Complete Planning 9a8bfc3d"]
        XCTAssertTrue(complete.waitForExistence(timeout: 10))
        let taskID = String(complete.identifier.dropFirst("complete-".count))
        XCTAssertNotNil(UUID(uuidString: taskID))
        for pass in 0..<2 {
            let row = app.descendants(matching: .any)["title-" + taskID].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10)); row.click()
            XCTAssertTrue(app.buttons["taskDuration"].label.contains("45 min"), app.buttons["taskDuration"].label)
            XCTAssertTrue(app.descendants(matching: .any)["taskDeadline"].firstMatch.exists)
            openDestination(app)
            XCTAssertTrue(app.popUpButtons.matching(NSPredicate(format: "value == %@", "Ready on phone")).firstMatch.exists)
            app.typeKey(.escape, modifierFlags: [])
            retainWindow(app, name: "Native Mac rich planning inspector — pass \(pass)")
            let reminders = inspectorProperty(app, "taskReminders")
            for _ in 0..<8 where !reminders.isHittable { detailsScroll(app).swipeUp() }
            XCTAssertTrue(reminders.isHittable); reminders.click()
            XCTAssertTrue(app.buttons["15 min before"].waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["30 min before"].exists)
            retainWindow(app, name: "Native Mac multiple planning reminders — pass \(pass)")
            app.buttons["Done"].click()
            if pass == 0 { app.terminate(); app.launch() }
        }
    }

    @MainActor func testLiveResolvedPlanningSuggestionOnMac() throws {
        let fixtureURL = URL(fileURLWithPath: "/private/tmp/taskfold-live-verification.json")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else { throw XCTSkip("Disposable continuity account not configured") }
        let fixture = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: fixtureURL))
        guard fixture["userID"] == "9a8bfc3d-42ec-4c89-8f1d-c830b2215152" else { throw XCTSkip("Dedicated planning fixture required") }
        let app = XCUIApplication(); app.launchArguments = []; app.launch(); defer { app.terminate() }
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.click()
        input.typeText(#"Preview #"Continuity Studio revised" /"Ready on phone" tomorrow at 09:00 !30mb"#)
        let option = app.buttons["referenceSuggestion-reminder_specs:planning:!30mb"]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        XCTAssertFalse(option.label.contains("Choose a section"), option.label)
        XCTAssertTrue(app.buttons["decline-section_id"].exists)
        retainWindow(app, name: "Resolved section reminder preview on Mac")
        app.typeKey(.escape, modifierFlags: [])
    }

    @MainActor private func inspectReturnedPlanningOccurrence(_ app: XCUIApplication, id: String, remaining: Int) {
        let row = app.descendants(matching: .any)["title-" + id].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15)); row.click()
        XCTAssertTrue(app.buttons["taskDuration"].label.contains("45 min"), app.buttons["taskDuration"].label)
        XCTAssertEqual(app.descendants(matching: .any)["taskDeadline"].firstMatch.exists, remaining == 3)
        openChip(app, "taskDate")
        let rule = app.buttons["taskRepeat"]
        XCTAssertTrue(rule.waitForExistence(timeout: 5)); rule.click()
        let ruleText = [rule.label, rule.value as? String ?? "", renderedText(app.descendants(matching: .any)["repeatRuleSummary"].firstMatch)].joined(separator: " ")
        for phrase in ["Every day", "2028-01-05", "\(remaining) left"] { XCTAssertTrue(ruleText.contains(phrase), ruleText) }
        retainWindow(app, name: "Phone completion returned to Mac — \(remaining) left")
        app.typeKey(.escape, modifierFlags: [])
        let reminders = inspectorProperty(app, "taskReminders")
        for _ in 0..<8 where !reminders.isHittable { detailsScroll(app).swipeUp() }
        XCTAssertTrue(reminders.isHittable); reminders.click()
        XCTAssertTrue(app.buttons["15 min before"].waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["30 min before"].exists)
        retainWindow(app, name: "Returned occurrence retains multiple reminders — \(remaining) left")
        let availability = app.staticTexts["remoteReminderAvailability"]
        XCTAssertTrue(availability.exists)
        XCTAssertFalse(renderedText(availability).contains("continue on this device"), renderedText(availability))
        XCTAssertFalse(app.staticTexts["remoteReminderStatus"].exists, "Unavailable remote status must appear once")
        app.buttons["Done"].click()
    }

    @MainActor func testLivePhonePlanningCompletionReturnsToMac() throws {
        let fixtureURL = URL(fileURLWithPath: "/private/tmp/taskfold-live-verification.json")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else { throw XCTSkip("Disposable continuity account not configured") }
        let fixture = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: fixtureURL))
        guard fixture["userID"] == "9a8bfc3d-42ec-4c89-8f1d-c830b2215152" else { throw XCTSkip("Dedicated planning fixture required") }
        let original = try XCTUnwrap(fixture["planningTaskID"]), successor = try XCTUnwrap(fixture["planningSuccessorID"])
        XCTAssertNotNil(UUID(uuidString: original)); XCTAssertNotNil(UUID(uuidString: successor)); XCTAssertNotEqual(original, successor)
        let app = XCUIApplication(); app.launchArguments = []; app.launch(); defer { app.terminate() }
        for pass in 0..<2 {
            let project = app.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", "Continuity Studio revised", "Continuity Studio revised")).firstMatch
            XCTAssertTrue(project.waitForExistence(timeout: 15)); project.click()
            XCTAssertEqual(app.buttons.matching(identifier: "Complete Planning 9a8bfc3d").count, 1)
            inspectReturnedPlanningOccurrence(app, id: successor, remaining: 2)
            let completed = app.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", "Completed", "Completed")).firstMatch
            XCTAssertTrue(completed.exists); completed.click()
            XCTAssertTrue(app.buttons["Reopen Planning 9a8bfc3d"].waitForExistence(timeout: 10))
            inspectReturnedPlanningOccurrence(app, id: original, remaining: 3)
            if pass == 0 { app.terminate(); app.launch() }
        }
    }
}


extension TaskfoldMacUITests {
    @MainActor func testCompactCalendarCardsOwnKeyboardFocus() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--planner-fixture", "-localMode", "YES", "--window-width=1040"]
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(calendarModeControl(app, "Week").waitForExistence(timeout: 10)); calendarModeControl(app, "Week").click()
        // The window is sized at launch (--window-width): corner-drag resizing no longer works on macOS 27.
        XCTAssertLessThanOrEqual(app.windows.firstMatch.frame.width, 1100)
        XCTAssertFalse(app.descendants(matching: .any)["calendarDayPanel"].firstMatch.exists)
        let report = app.buttons["calendar-card-planner-report"]
        XCTAssertTrue(report.waitForExistence(timeout: 5)); report.click()
        XCTAssertEqual(report.value as? String, "Open")
        let title = app.textFields["taskTitle"]
        if title.exists { app.typeKey("i", modifierFlags: [.command, .option]) }
        report.click(); XCTAssertFalse(title.exists)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(title.waitForExistence(timeout: 5)); XCTAssertEqual(title.value as? String, "Prepare report")
        app.typeKey("i", modifierFlags: [.command, .option])
        report.click(); app.typeKey(" ", modifierFlags: [])
        XCTAssertEqual(report.value as? String, "Completed")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertEqual(report.value as? String, "Open")
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "calendar-card-"))
        XCTAssertGreaterThanOrEqual(cards.count, 2)
        // Top-to-bottom order, not query order: the card list settles a moment after the undo.
        let ordered = cards.allElementsBoundByIndex.sorted { $0.frame.minY < $1.frame.minY }
        let firstID = ordered[0].identifier, secondID = ordered[1].identifier
        func selected(_ id: String) -> Bool {
            for _ in 0..<50 { if app.buttons[id].isSelected { return true }; usleep(100_000) }
            return false
        }
        app.buttons[firstID].click(); sleep(1); app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(selected(secondID), "cards: " + ordered.map { "\($0.identifier)=\($0.isSelected)" }.joined(separator: ", ") + " first \(firstID) second \(secondID)")
        app.typeKey(.upArrow, modifierFlags: []); XCTAssertTrue(selected(firstID))
        app.typeKey(.escape, modifierFlags: []); XCTAssertFalse(app.buttons[firstID].isSelected)
        retainWindow(app, name: "Compact Calendar cards keep their own keyboard focus")
    }
}


extension TaskfoldMacUITests {
    @MainActor func testCompactMonthOpensSelectedDayTasks() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--planner-fixture", "-localMode", "YES", "--window-width=1040"]
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(calendarModeControl(app, "Month").waitForExistence(timeout: 10)); calendarModeControl(app, "Month").click()
        // The window is sized at launch (--window-width): corner-drag resizing no longer works on macOS 27.
        XCTAssertLessThanOrEqual(app.windows.firstMatch.frame.width, 1100)
        XCTAssertFalse(app.descendants(matching: .any)["calendarDayPanel"].firstMatch.exists)
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
        let today = formatter.string(from: Date())
        let day = app.buttons["calendar-day-" + today]
        XCTAssertTrue(day.waitForExistence(timeout: 5)); day.click()
        XCTAssertTrue(calendarModeSelected(app, "Day"), "Calendar view should be Day")
        XCTAssertTrue(app.descendants(matching: .any)["hourlyPlanner"].firstMatch.waitForExistence(timeout: 5))
        app.plannerMenuCommand("plannerShowAllDay")
        let task = app.buttons["Prepare report"]
        XCTAssertTrue(task.waitForExistence(timeout: 5)); task.click()
        let title = app.textFields["taskTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5)); XCTAssertEqual(title.value as? String, "Prepare report")
        retainWindow(app, name: "Compact Month opens its selected day's tasks")
    }
}


extension TaskfoldMacUITests {
    @MainActor func testWidgetQueueRecoveryClearsLocalWarningWithoutRelaunch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--widget-action-testing", "--widget-action-seed", "--widget-action-fail-save", "-localMode", "YES"]
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["widgetQueueFixture"].waitForExistence(timeout: 10))
        app.buttons["widgetQueueFixture"].click()
        app.buttons["widgetConsumeFixture"].click()
        let failure = app.sheets.firstMatch.buttons["OK"]
        XCTAssertTrue(failure.waitForExistence(timeout: 5), "The failed save raises the \"Something needs attention\" alert"); failure.click()
        let notice = app.staticTexts["widgetNoticeFixture"]
        XCTAssertTrue(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Widget actions need attention:", "Widget actions need attention:").evaluate(with: notice))
        app.buttons["widgetRecoverFixture"].click()
        let clear = NSPredicate(format: "label == %@ OR value == %@", "No widget warning", "No widget warning")
        expectation(for: clear, evaluatedWith: notice)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", "Original: completed", "Original: completed").evaluate(with: app.staticTexts["widgetRootState"]))
    }
}


extension TaskfoldMacUITests {
    @MainActor func testMonthGridKeyboardMovesDatesAcrossBoundary() throws {
        let app = XCUIApplication()
        // The window is sized at launch (--window-width): corner-drag resizing no longer works on macOS 27.
        app.launchArguments = ["--uitesting", "--planner-fixture", "-localMode", "YES", "--window-width=1400"]
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(calendarModeControl(app, "Month").waitForExistence(timeout: 10)); calendarModeControl(app, "Month").click()
        // The day panel is off until the toolbar's toggle (or ⌥⌘I) shows it, and it needs a wide window.
        let panel = app.descendants(matching: .any)["calendarDayPanel"].firstMatch
        if !panel.waitForExistence(timeout: 2) { app.descendants(matching: .any)["toggleDayPanel"].firstMatch.click() }
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "The day panel shows in a wide window")
        let calendar = Calendar.current
        let start = try XCTUnwrap(calendar.dateInterval(of: .month, for: Date())?.start)
        let next = try XCTUnwrap(calendar.date(byAdding: .month, value: 1, to: start))
        let last = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: next))
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
        func day(_ date: Date) -> XCUIElement { app.buttons["calendar-day-" + formatter.string(from: date)] }
        XCTAssertTrue(day(last).waitForExistence(timeout: 5)); day(last).click()
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(day(next).waitForExistence(timeout: 5)); XCTAssertTrue(day(next).isSelected)
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(day(last).waitForExistence(timeout: 5)); XCTAssertTrue(day(last).isSelected)
        app.typeKey(.upArrow, modifierFlags: [])
        let earlier = try XCTUnwrap(calendar.date(byAdding: .day, value: -7, to: last))
        XCTAssertTrue(day(earlier).isSelected)
        app.typeKey(.downArrow, modifierFlags: []); XCTAssertTrue(day(last).isSelected)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(calendarModeSelected(app, "Day"), "Calendar view should be Day")
        XCTAssertTrue(app.descendants(matching: .any)["hourlyPlanner"].firstMatch.waitForExistence(timeout: 5))
        retainWindow(app, name: "Month date keyboard movement opens exact day")
    }
}


extension TaskfoldMacUITests {
    @MainActor func testYearGridKeyboardSelectsMonthsAcrossYears() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--planner-fixture", "-localMode", "YES"]
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(calendarModeControl(app, "Year").waitForExistence(timeout: 10)); calendarModeControl(app, "Year").click()
        let calendar = Calendar.current
        let current = try XCTUnwrap(calendar.dateInterval(of: .month, for: Date())?.start)
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
        func month(_ date: Date) -> XCUIElement { app.buttons["calendar-month-" + formatter.string(from: date)] }
        XCTAssertTrue(month(current).waitForExistence(timeout: 5)); XCTAssertTrue(month(current).isSelected)
        app.typeKey(.downArrow, modifierFlags: [])
        let next = try XCTUnwrap(calendar.date(byAdding: .month, value: 1, to: current))
        app.typeKey(.rightArrow, modifierFlags: []); XCTAssertTrue(month(next).isSelected)
        let rowDown = try XCTUnwrap(calendar.date(byAdding: .month, value: 4, to: next))
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(month(rowDown).waitForExistence(timeout: 5)); XCTAssertTrue(month(rowDown).isSelected)
        app.typeKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(month(next).waitForExistence(timeout: 5)); XCTAssertTrue(month(next).isSelected)
        app.typeKey(.leftArrow, modifierFlags: []); XCTAssertTrue(month(current).isSelected)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(calendarModeSelected(app, "Month"), "Calendar view should be Month")
        let today = app.buttons["calendar-day-" + formatter.string(from: Date())]
        XCTAssertTrue(today.waitForExistence(timeout: 5)); XCTAssertTrue(today.isSelected)
        retainWindow(app, name: "Year keyboard month selection opens populated current month")
    }
}


extension TaskfoldMacUITests {
    @MainActor func testFocusKeyboardSearchEmptyCancelAndRelaunch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--focus-session-seed", "--focus-catalog-seed"]
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.menuBars.menuBarItems["Task"].waitForExistence(timeout: 10))
        app.menuCommand("Task", "Start Focus Session…"); app.buttons["focusTaskPicker"].click()
        let search = app.descendants(matching: .any)["focusTaskSearch"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.typeText("proposal")
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.upArrow, modifierFlags: [])
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        let picker = app.buttons["focusTaskPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(picker.label.contains("Studio · Client launch"))
        XCTAssertTrue(renderedText(app.staticTexts["focusSelectedTaskFixture"]).contains("aaaaaaaa-aaaa-4aaa-8aaa-000000001248"))
        picker.click(); XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.typeText("zzzz-no-task")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(search.exists, "Empty search must not activate a stale selection")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(picker.label.contains("Studio · Client launch"))
        app.buttons["startFocus"].click()
        XCTAssertTrue(app.buttons["pauseResumeFocus"].waitForExistence(timeout: 5))
        app.buttons["pauseResumeFocus"].click()
        app.terminate(); app.launchArguments = ["--uitesting"]; app.launch()
        XCTAssertTrue(app.menuBars.menuBarItems["Task"].waitForExistence(timeout: 10))
        app.menuCommand("Task", "Start Focus Session…")
        XCTAssertTrue(app.staticTexts["focusStatus"].waitForExistence(timeout: 5))
        XCTAssertEqual(renderedText(app.staticTexts["focusStatus"]), "Paused")
        XCTAssertEqual(renderedText(app.staticTexts["focusTaskContext"]), "Studio · Client launch")
        retainWindow(app, name: "Keyboard-selected Focus task after Mac relaunch")
    }
    @MainActor func testBackupProviderWaitCancelRetryAndNormalRelaunch() throws {
        guard Bundle(for: Self.self).bundleIdentifier == "com.dbakp.taskfold.mac.backupcanceltests.runner" else {
            throw XCTSkip("Dedicated backup cancellation app required")
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Taskfold-mac-backup-cancel-" + UUID().uuidString + ".json")
        let task: [String: Any] = ["id": UUID().uuidString.lowercased(), "user_id": "synthetic", "title": "Synthetic backup preview task", "completed": false, "priority": 4]
        let backup: [String: Any] = ["format": "com.taskfold.workspace", "version": 1, "id": UUID().uuidString.lowercased(), "createdAt": ISO8601DateFormatter().string(from: Date()), "sourceAccount": "synthetic", "tables": ["tasks": [task]], "unsyncedChanges": 0, "legacy": false]
        try JSONSerialization.data(withJSONObject: backup).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--quick-entry-fixture", "--backup-provider-wait-testing", "--section=inbox"]
        app.launch(); defer { app.terminate() }
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.typeText("Backup wait preserves Mac task")
        app.buttons["quickAddSubmit"].click()
        XCTAssertTrue(app.descendants(matching: .any)["taskTitle"].firstMatch.waitForExistence(timeout: 5))
        let cache = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.backupcanceltests/Data/Library/Application Support/Taskfold/ui-testing.json")
        let before = try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as! NSDictionary
        app.typeKey(",", modifierFlags: .command)
        app.buttons["Account"].firstMatch.click()
        func choose() {
            app.buttons["backupImport"].click()
            XCTAssertTrue(app.sheets.buttons["Open"].firstMatch.waitForExistence(timeout: 5))
            app.typeKey("g", modifierFlags: [.command, .shift])
            let path = app.sheets.comboBoxes.firstMatch.exists ? app.sheets.comboBoxes.firstMatch : app.sheets.textFields.firstMatch
            XCTAssertTrue(path.waitForExistence(timeout: 5), app.debugDescription)
            path.click(); app.typeKey("a", modifierFlags: .command); path.typeText(file.path)
            app.typeKey(.return, modifierFlags: [])
            let fileRow = app.sheets.textFields.matching(NSPredicate(format: "value == %@", file.lastPathComponent)).firstMatch
            XCTAssertTrue(fileRow.waitForExistence(timeout: 5)); fileRow.click()
            let open = app.sheets.buttons["Open"].firstMatch
            let available = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: open)
            XCTAssertEqual(XCTWaiter.wait(for: [available], timeout: 5), .completed)
            open.click()
        }
        choose()
        let cancel = app.buttons["backupReadCancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), app.debugDescription)
        retainWindow(app, name: "Mac backup provider wait offers cancellation")
        let state = XCTAttachment(string: app.debugDescription); state.name = "Mac backup wait accessibility"; state.lifetime = .keepAlways; add(state)
        XCTAssertTrue(cancel.isEnabled, "Backup cancel must be enabled")
        XCTAssertFalse(app.buttons["backupImport"].isEnabled)
        // XCTest reports this visible Settings footer as non-hittable even though
        // native AX activation works. Click its real frame and verify the effect.
        cancel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let cancelled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: cancel)
        XCTAssertEqual(XCTWaiter.wait(for: [cancelled], timeout: 5), .completed)
        XCTAssertTrue(app.buttons["backupImport"].isEnabled)
        choose()
        XCTAssertTrue(app.descendants(matching: .any)["restoreAdded"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        retainWindow(app, name: "Mac backup retry opens restore review")
        let sheet = app.sheets.firstMatch
        let apply = sheet.buttons["restoreApply"].firstMatch
        let reviewCancel = sheet.buttons["Cancel"].firstMatch
        XCTAssertTrue(apply.waitForExistence(timeout: 5))
        XCTAssertTrue(apply.isHittable, "Restore must be reachable without resizing the review")
        XCTAssertTrue(reviewCancel.isHittable, "Cancel must remain reachable")
        let desktopTop = try XCTUnwrap(NSScreen.screens.first).frame.maxY
        let visibleScreens = NSScreen.screens.map { screen in
            CGRect(x: screen.visibleFrame.minX, y: desktopTop - screen.visibleFrame.maxY,
                   width: screen.visibleFrame.width, height: screen.visibleFrame.height)
        }
        XCTAssertTrue(visibleScreens.contains { $0.insetBy(dx: -1, dy: -1).contains(sheet.frame) },
                      "The complete restore sheet must fit a visible display: \(sheet.frame)")
        let capture = XCTAttachment(screenshot: sheet.screenshot())
        capture.name = "Complete Mac restore review and reachable actions"; capture.lifetime = .keepAlways
        add(capture)
        reviewCancel.click()
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as! NSDictionary, before)
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        app.launchArguments = ["--uitesting", "--section=inbox"]
        app.launch()
        XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as! NSDictionary, before)
        retainWindow(app, name: "Mac backup cancellation retains workspace after normal Quit")
    }
    @MainActor func testBackupProviderFailureRetryPreservesWorkspace() throws {
        guard Bundle(for: Self.self).bundleIdentifier == "com.dbakp.taskfold.mac.backupcanceltests.runner" else {
            throw XCTSkip("Dedicated backup cancellation app required")
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Taskfold-mac-backup-cancel-" + UUID().uuidString + ".json")
        let task: [String: Any] = ["id": UUID().uuidString.lowercased(), "user_id": "synthetic", "title": "Synthetic backup preview task", "completed": false, "priority": 4]
        let backup: [String: Any] = ["format": "com.taskfold.workspace", "version": 1, "id": UUID().uuidString.lowercased(), "createdAt": ISO8601DateFormatter().string(from: Date()), "sourceAccount": "synthetic", "tables": ["tasks": [task]], "unsyncedChanges": 0, "legacy": false]
        try JSONSerialization.data(withJSONObject: backup).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--quick-entry-fixture", "--backup-provider-failure-testing", "--section=inbox"]
        app.launch(); defer { app.terminate() }
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.typeText("Backup wait preserves Mac task")
        app.buttons["quickAddSubmit"].click()
        XCTAssertTrue(app.descendants(matching: .any)["taskTitle"].firstMatch.waitForExistence(timeout: 5))
        let cache = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.backupcanceltests/Data/Library/Application Support/Taskfold/ui-testing.json")
        let before = try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as! NSDictionary
        app.typeKey(",", modifierFlags: .command)
        app.buttons["Account"].firstMatch.click()
        func choose() {
            app.buttons["backupImport"].click()
            XCTAssertTrue(app.sheets.buttons["Open"].firstMatch.waitForExistence(timeout: 5))
            app.typeKey("g", modifierFlags: [.command, .shift])
            let path = app.sheets.comboBoxes.firstMatch.exists ? app.sheets.comboBoxes.firstMatch : app.sheets.textFields.firstMatch
            XCTAssertTrue(path.waitForExistence(timeout: 5), app.debugDescription)
            path.click(); app.typeKey("a", modifierFlags: .command); path.typeText(file.path)
            app.typeKey(.return, modifierFlags: [])
            let fileRow = app.sheets.textFields.matching(NSPredicate(format: "value == %@", file.lastPathComponent)).firstMatch
            XCTAssertTrue(fileRow.waitForExistence(timeout: 5)); fileRow.click()
            let open = app.sheets.buttons["Open"].firstMatch
            let available = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: open)
            XCTAssertEqual(XCTWaiter.wait(for: [available], timeout: 5), .completed)
            open.click()
        }
        choose()
        let error = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Your current work is unchanged.", "Your current work is unchanged.")).firstMatch
        let ok = app.buttons["OK"].firstMatch
        XCTAssertTrue(ok.waitForExistence(timeout: 10), app.debugDescription)
        retainWindow(app, name: "Mac coordinated backup read failure")
        XCTAssertTrue(error.exists, "File-provider errors need recovery guidance and preservation reassurance")
        XCTAssertFalse(app.descendants(matching: .any)["restoreAdded"].exists)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as! NSDictionary, before)
        // Return activates the alert's default action without selecting its Touch Bar duplicate.
        app.typeKey(.return, modifierFlags: [])
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: error)], timeout: 5), .completed)
        XCTAssertTrue(app.buttons["backupImport"].isEnabled)
        XCTAssertFalse(app.buttons["backupReadCancel"].exists)
        choose()
        XCTAssertTrue(app.descendants(matching: .any)["restoreAdded"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        retainWindow(app, name: "Mac backup retry opens restore review")
        let sheet = app.sheets.firstMatch
        let apply = sheet.buttons["restoreApply"].firstMatch
        let reviewCancel = sheet.buttons["Cancel"].firstMatch
        XCTAssertTrue(apply.waitForExistence(timeout: 5))
        XCTAssertTrue(apply.isHittable, "Restore must be reachable without resizing the review")
        XCTAssertTrue(reviewCancel.isHittable, "Cancel must remain reachable")
        let desktopTop = try XCTUnwrap(NSScreen.screens.first).frame.maxY
        let visibleScreens = NSScreen.screens.map { screen in
            CGRect(x: screen.visibleFrame.minX, y: desktopTop - screen.visibleFrame.maxY,
                   width: screen.visibleFrame.width, height: screen.visibleFrame.height)
        }
        XCTAssertTrue(visibleScreens.contains { $0.insetBy(dx: -1, dy: -1).contains(sheet.frame) },
                      "The complete restore sheet must fit a visible display: \(sheet.frame)")
        let capture = XCTAttachment(screenshot: sheet.screenshot())
        capture.name = "Complete Mac restore review and reachable actions"; capture.lifetime = .keepAlways
        add(capture)
        reviewCancel.click()
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as! NSDictionary, before)
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        app.launchArguments = ["--uitesting", "--section=inbox"]
        app.launch()
        XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as! NSDictionary, before)
        retainWindow(app, name: "Mac backup cancellation retains workspace after normal Quit")
    }
    @MainActor func testBackupProviderWaitNavigationAndWorkspaceReturn() throws {
        guard Bundle(for: Self.self).bundleIdentifier == "com.dbakp.taskfold.mac.backupcanceltests.runner" else {
            throw XCTSkip("Dedicated backup cancellation app required")
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Taskfold-mac-backup-cancel-" + UUID().uuidString + ".json")
        let task: [String: Any] = ["id": UUID().uuidString.lowercased(), "user_id": "synthetic", "title": "Synthetic backup preview task", "completed": false, "priority": 4]
        let backup: [String: Any] = ["format": "com.taskfold.workspace", "version": 1, "id": UUID().uuidString.lowercased(), "createdAt": ISO8601DateFormatter().string(from: Date()), "sourceAccount": "synthetic", "tables": ["tasks": [task]], "unsyncedChanges": 0, "legacy": false]
        try JSONSerialization.data(withJSONObject: backup).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--quick-entry-fixture", "--backup-provider-wait-testing", "--section=inbox"]
        app.launch(); defer { app.terminate() }
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.typeText("Backup workspace return proof")
        app.buttons["quickAddSubmit"].click()
        XCTAssertTrue(app.descendants(matching: .any)["taskTitle"].firstMatch.waitForExistence(timeout: 5))
        let cache = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.backupcanceltests/Data/Library/Application Support/Taskfold/ui-testing.json")
        let before = try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as! NSDictionary
        app.typeKey(",", modifierFlags: .command)
        app.buttons["Account"].firstMatch.click()
        func choose() {
            app.buttons["backupImport"].click()
            XCTAssertTrue(app.sheets.buttons["Open"].firstMatch.waitForExistence(timeout: 5))
            app.typeKey("g", modifierFlags: [.command, .shift])
            let path = app.sheets.comboBoxes.firstMatch.exists ? app.sheets.comboBoxes.firstMatch : app.sheets.textFields.firstMatch
            XCTAssertTrue(path.waitForExistence(timeout: 5), app.debugDescription)
            path.click(); app.typeKey("a", modifierFlags: .command); path.typeText(file.path)
            app.typeKey(.return, modifierFlags: [])
            let fileRow = app.sheets.textFields.matching(NSPredicate(format: "value == %@", file.lastPathComponent)).firstMatch
            XCTAssertTrue(fileRow.waitForExistence(timeout: 5)); fileRow.click()
            let open = app.sheets.buttons["Open"].firstMatch
            let available = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: open)
            XCTAssertEqual(XCTWaiter.wait(for: [available], timeout: 5), .completed)
            open.click()
        }
        choose()
        XCTAssertTrue(app.buttons["backupReadCancel"].waitForExistence(timeout: 10))
        retainWindow(app, name: "Mac held backup before leaving Account settings")
        app.buttons["General"].firstMatch.click()
        app.buttons["Account"].firstMatch.click()
        let leave = app.buttons["Close Local Workspace…"]
        for _ in 0..<5 where !leave.isHittable { app.windows["Account"].scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -400) }
        XCTAssertTrue(leave.isHittable); leave.click()
        XCTAssertTrue(app.sheets.buttons["Close"].firstMatch.waitForExistence(timeout: 5)); app.sheets.buttons["Close"].firstMatch.click()
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as! NSDictionary, before)
        app.windows["Account"].buttons["_XCUI:CloseWindow"].click()
        let local = app.buttons["useLocally"]
        XCTAssertTrue(local.waitForExistence(timeout: 5)); local.click()
        XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as! NSDictionary, before)
        app.typeKey(",", modifierFlags: .command); app.buttons["Account"].firstMatch.click()
        for _ in 0..<5 where !app.buttons["backupImport"].isHittable { app.windows["Account"].scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: 400) }
        choose()
        XCTAssertTrue(app.descendants(matching: .any)["restoreAdded"].firstMatch.waitForExistence(timeout: 10), "The old view must release its coordinated read before retry")
        retainWindow(app, name: "Mac backup retry after navigation and workspace return")
        app.sheets.buttons["Cancel"].firstMatch.click()
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as! NSDictionary, before)
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        app.launchArguments = ["--uitesting"]; app.launch()
        XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as! NSDictionary, before)
        retainWindow(app, name: "Mac returned workspace preserved after backup wait and normal Quit")
    }

    @MainActor func testBackupWaitCannotFollowAuthenticatedAccountSwitch() throws {
        guard Bundle(for: Self.self).bundleIdentifier == "com.dbakp.taskfold.mac.backupcanceltests.runner" else { throw XCTSkip("Dedicated backup app required") }

        let config = try JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: URL(fileURLWithPath: "/private/tmp/taskfold-backup-account-switch.json")))
        let first = try XCTUnwrap(config["first"]), second = try XCTUnwrap(config["second"])
        for account in [first, second] {
            let id = try XCTUnwrap(account["userID"])
            guard UUID(uuidString: id) != nil, account["email"]?.hasSuffix("@example.invalid") == true else { throw XCTSkip("Disposable accounts required") }
        }
        XCTAssertNotEqual(first["userID"], second["userID"])
        let app = XCUIApplication(); defer { app.terminate() }
        let defaults = ["-onboardingSeen", "YES", "-dailyBackups." + first["userID"]!, "NO", "-dailyBackups." + second["userID"]!, "NO"]
        app.launchArguments = ["--live-auth-ui-test", "--backup-provider-wait-testing"] + defaults
        app.launch()

        func signIn(_ account: [String: String]) throws {
            let email = app.textFields["authEmail"], secret = app.secureTextFields["authPassword"]
            XCTAssertTrue(email.waitForExistence(timeout: 10)); email.click(); app.typeKey("a", modifierFlags: .command); email.typeText(try XCTUnwrap(account["email"]))
            secret.click()
            let clipboard = NSPasteboard.general
            let saved = (clipboard.pasteboardItems ?? []).map { item in item.types.compactMap { type in item.data(forType:type).map { (type,$0) } } }
            clipboard.clearContents(); clipboard.setString(try XCTUnwrap(account["password"]),forType:.string)
            app.typeKey("v",modifierFlags:.command)
            clipboard.clearContents(); clipboard.writeObjects(saved.map { values in let item = NSPasteboardItem(); for (type,data) in values { item.setData(data,forType:type) };return item })
            app.buttons["nativeSignIn"].click()
            XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout: 30))
        }
        func settings() {
            app.typeKey(",", modifierFlags: .command); XCTAssertTrue(app.buttons["Account"].firstMatch.waitForExistence(timeout: 8)); app.buttons["Account"].firstMatch.click()
        }
        func signOut() {
            let leave = app.buttons["Sign Out…"]
            let scroll = app.windows["Account"].scrollViews.firstMatch
            // macOS can report clipped controls as hittable. Check the actual viewport.
            for _ in 0..<10 {
                if scroll.frame.contains(leave.frame) { break }
                scroll.scroll(byDeltaX: 0, deltaY: -300)
            }
            XCTAssertTrue(scroll.frame.contains(leave.frame))
            leave.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            let confirm = app.sheets.buttons["Sign Out"].firstMatch
            XCTAssertTrue(confirm.waitForExistence(timeout: 5)); confirm.click()
            app.windows["Account"].buttons["_XCUI:CloseWindow"].click()
            XCTAssertTrue(app.textFields["authEmail"].waitForExistence(timeout: 10))
        }
        let folder = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.backupcanceltests/Data/Library/Application Support/Taskfold")
        func cache(_ account: [String: String]) throws -> NSDictionary {
            try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(account["userID"]! + ".json"))) as! NSDictionary
        }
        func settled(_ account: [String: String]) throws -> NSDictionary {
            let path = folder.appendingPathComponent(account["userID"]! + ".json")
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _,_ in
                guard let data = try? Data(contentsOf: path), let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let tables = value["tables"] as? [String: Any], let tasks = tables["tasks"] as? [[String: Any]], let pending = value["pending"] as? [Any] else { return false }
                return !tasks.isEmpty && pending.isEmpty
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
            return try cache(account)
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Taskfold-account-backup-" + UUID().uuidString + ".json")
        let backup: [String: Any] = ["format":"com.taskfold.workspace", "version":1, "id":UUID().uuidString.lowercased(), "createdAt":ISO8601DateFormatter().string(from:Date()), "sourceAccount":"synthetic", "tables":["tasks":[["id":UUID().uuidString.lowercased(),"user_id":"synthetic","title":"Account-isolated backup proof","completed":false,"priority":4]]], "unsyncedChanges":0, "legacy":false]
        try JSONSerialization.data(withJSONObject: backup).write(to:file); defer { try? FileManager.default.removeItem(at:file) }
        func choose() {
            let restore = app.buttons["backupImport"]
            let scroll = app.windows["Account"].scrollViews.firstMatch
            for _ in 0..<2 {
                if scroll.frame.contains(restore.frame) { break }
                scroll.scroll(byDeltaX: 0, deltaY: restore.frame.midY > scroll.frame.maxY ? -300 : 300)
            }
            if scroll.frame.contains(restore.frame) {
                restore.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            } else {
                // Use the settings window rather than the task window behind it.
                // The actual Open panel and saved-account checks still prove the action.
                restore.click()
            }
            XCTAssertTrue(app.sheets.buttons["Open"].firstMatch.waitForExistence(timeout:5))
            app.typeKey("g",modifierFlags:[.command,.shift])
            let path = app.sheets.comboBoxes.firstMatch.exists ? app.sheets.comboBoxes.firstMatch : app.sheets.textFields.firstMatch
            XCTAssertTrue(path.waitForExistence(timeout:5)); path.click(); app.typeKey("a",modifierFlags:.command); path.typeText(file.path); app.typeKey(.return,modifierFlags:[])
            let row = app.sheets.textFields.matching(NSPredicate(format:"value == %@",file.lastPathComponent)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout:5)); row.click(); app.sheets.buttons["Open"].firstMatch.click()
        }
        try signIn(first); let beforeA = try settled(first); settings(); choose()
        XCTAssertTrue(app.buttons["backupReadCancel"].waitForExistence(timeout:10)); retainWindow(app,name:"Mac held backup in account A")
        signOut(); try signIn(second); let beforeB = try settled(second); settings()
        XCTAssertFalse(app.buttons["backupReadCancel"].exists); XCTAssertFalse(app.descendants(matching:.any)["restoreAdded"].exists)
        XCTAssertEqual(try cache(first),beforeA)
        choose(); XCTAssertTrue(app.descendants(matching:.any)["restoreAdded"].firstMatch.waitForExistence(timeout:10),"Same-file retry must be independent in account B")
        retainWindow(app,name:"Mac account B fresh backup review")
        app.sheets.buttons["Cancel"].firstMatch.click(); XCTAssertEqual(try cache(second),beforeB); signOut()
        try signIn(first); _ = try settled(first); XCTAssertEqual(try cache(first),beforeA); XCTAssertEqual(try cache(second),beforeB)
        app.typeKey("q",modifierFlags:.command); XCTAssertTrue(app.wait(for:.notRunning,timeout:5))
        app.launchArguments = defaults; app.launch(); XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout:15)); _ = try settled(first)
        XCTAssertEqual(try cache(first),beforeA); XCTAssertEqual(try cache(second),beforeB)
        retainWindow(app,name:"Mac account A work retained after backup switch and relaunch")
        settings(); signOut()
    }

    @MainActor func testPendingSignInCanOpenLocalWorkspaceAndRetainNewWork() throws {
        let reserved = "com.dbakp.taskfold.mac.backupcanceltests"
        guard [reserved + ".uitests", reserved + ".runner", reserved + ".runner.xctrunner"].contains(Bundle.main.bundleIdentifier ?? "") || [reserved + ".uitests", reserved + ".runner"].contains(Bundle(for: Self.self).bundleIdentifier ?? "") else {
            throw XCTSkip("Requires the reserved backupcanceltests Mac host: its sign-in transport is held there; in the ordinary build this test would send a real sign-in request to the hosted backend")
        }
        let app = XCUIApplication(); defer { app.terminate() }
        let defaults = ["-ApplePersistenceIgnoreState", "YES", "-onboardingSeen", "YES", "-dailyBackups.local", "NO"]
        app.launchArguments = ["--live-auth-ui-test", "--auth-response-wait-testing"] + defaults
        app.launch()
        let folder = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.backupcanceltests/Data/Library/Application Support/Taskfold")
        let path = folder.appendingPathComponent("local.json")
        // The runner can read but cannot write the other app's sandbox on macOS.
        // Fixture removal belongs to the isolated-build orchestration, after termination.
        let local = app.buttons["useLocally"]
        XCTAssertTrue(local.waitForExistence(timeout: 10)); XCTAssertTrue(local.isEnabled)
        app.textFields["authEmail"].click(); app.textFields["authEmail"].typeText("pending@example.invalid")
        app.secureTextFields["authPassword"].click(); app.secureTextFields["authPassword"].typeText("synthetic-password")
        app.buttons["nativeSignIn"].click()
        let pending = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: app.buttons["googleSignIn"])
        XCTAssertEqual(XCTWaiter.wait(for: [pending], timeout: 5), .completed)
        XCTAssertTrue(local.isEnabled)
        retainWindow(app, name:"Mac local choice remains available during sign-in")
        local.click()
        XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["authEmail"].exists)
        let title = "Local connection recovery " + String(UUID().uuidString.prefix(6))
        app.textNamed("Inbox").firstMatch.click()
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]; XCTAssertTrue(input.waitForExistence(timeout: 5)); input.typeText(title)
        app.buttons["quickAddSubmit"].click()
        XCTAssertTrue(app.textNamed(title).firstMatch.waitForExistence(timeout: 5))
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! NSDictionary
        retainWindow(app, name:"Mac work saved after cancelling sign-in")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        app.launchArguments = defaults; app.launch()
        XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout: 10))
        app.textNamed("Inbox").firstMatch.click()
        XCTAssertTrue(app.textNamed(title).firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! NSDictionary, saved)
        XCTAssertFalse(app.textFields["authEmail"].exists)
        retainWindow(app, name:"Mac local work retained after normal relaunch")
        // Leave the isolated app signed out before external fixture cleanup.
        app.terminate(); app.launchArguments = ["--live-auth-ui-test", "--auth-response-wait-testing"] + defaults; app.launch()
        XCTAssertTrue(local.waitForExistence(timeout: 10)); XCTAssertTrue(local.isEnabled)
    }

}

// Run these live phases individually in the order recorded in
// docs/live-native-task-conflict-evidence.json, with the guarded private fixture.
// The ordinary runner skips them; credentials never belong in the repository.
private struct LiveConflictFixture: Decodable {
    let account: [String: String]
    let taskID: String
    let originalTitle: String
    let offlineTitle: String
    let remoteTitle: String
    let remoteNotes: String
}
extension TaskfoldMacUITests {
    @MainActor private func liveConflictFixture(keepLocal: Bool = false) throws -> LiveConflictFixture {
        guard Bundle(for: Self.self).bundleIdentifier == "com.dbakp.taskfold.mac.backupcanceltests.runner" else { throw XCTSkip("Dedicated native conflict app required") }
        let f = try JSONDecoder().decode(LiveConflictFixture.self, from: Data(contentsOf: URL(fileURLWithPath: keepLocal ? "/private/tmp/taskfold-keep-conflict-native-v1.json" : "/private/tmp/taskfold-live-conflict-native.json")))
        guard f.account["userID"] == "9a8bfc3d-42ec-4c89-8f1d-c830b2215152", f.account["email"] == "taskfold-continuity-" + f.account["userID"]! + "@example.invalid", UUID(uuidString: f.taskID) != nil else { throw XCTSkip("Disposable continuity fixture required") }
        return f
    }
    @MainActor private func liveConflictCache(_ f: LiveConflictFixture) throws -> NSDictionary {
        let path = "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.backupcanceltests/Data/Library/Application Support/Taskfold/" + f.account["userID"]! + ".json"
        return try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! NSDictionary
    }
    @MainActor private func waitLiveConflict(_ f: LiveConflictFixture, _ condition: @escaping (NSDictionary) -> Bool) throws -> NSDictionary {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let cache = try? self.liveConflictCache(f) else { return false }; return condition(cache)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 35), .completed)
        return try liveConflictCache(f)
    }
    @MainActor private func liveConflictTask(_ cache: NSDictionary, _ f: LiveConflictFixture) -> NSDictionary? {
        (cache["tables"] as? NSDictionary)?["tasks"].flatMap { $0 as? [NSDictionary] }?.first { $0["id"] as? String == f.taskID }
    }
    @MainActor private func liveConflictLaunch(_ app: XCUIApplication) {
        app.launch()
        // A Dock-style reopen is needed when XCTest restores an app with no window.
        if let url = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.dbakp.taskfold.mac.backupcanceltests" })?.bundleURL {
            let configuration = NSWorkspace.OpenConfiguration(); configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in }
        }
        app.activate()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 30))
    }
    @MainActor private func liveConflictArguments(_ f: LiveConflictFixture) -> [String] {
        ["-ApplePersistenceIgnoreState", "YES", "-onboardingSeen", "YES", "-dailyBackups." + f.account["userID"]!, "NO"]
    }
    @MainActor private func liveConflictRow(_ app: XCUIApplication, _ taskID: String) -> XCUIElement {
        app.staticTexts["title-" + taskID]
    }
    @MainActor func testLiveMacQueuesTwoOfflineEditsAndRetainsThemAfterRelaunch() throws { try queueLiveConflict(keepLocal: false) }
    @MainActor func testLiveMacQueuesKeepLocalConflict() throws { try queueLiveConflict(keepLocal: true) }
    @MainActor private func queueLiveConflict(keepLocal: Bool) throws {
        continueAfterFailure = false
        let f = try liveConflictFixture(keepLocal: keepLocal), app = XCUIApplication(); defer { app.terminate() }
        let args = liveConflictArguments(f)
        app.launchArguments = ["--live-auth-ui-test"] + args; liveConflictLaunch(app)
        let email = app.textFields["authEmail"], password = app.secureTextFields["authPassword"]
        XCTAssertTrue(email.waitForExistence(timeout: 30)); email.click(); email.typeText(f.account["email"]!)
        password.click()
        password.typeText(f.account["password"]!)
        app.buttons["nativeSignIn"].click(); XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout: 30))
        app.textNamed("Inbox").firstMatch.click(); XCTAssertTrue(liveConflictRow(app, f.taskID).waitForExistence(timeout: 30))
        _ = try waitLiveConflict(f) { self.liveConflictTask($0, f)?["title"] as? String == f.originalTitle && ($0["pending"] as? [Any])?.isEmpty == true }
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        app.launchArguments = ["--continuity-offline"] + args; liveConflictLaunch(app); app.textNamed("Inbox").firstMatch.click()
        liveConflictRow(app, f.taskID).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let title = app.descendants(matching: .any)["taskTitle"].firstMatch
        if !title.waitForExistence(timeout: 3) { app.typeKey(.return, modifierFlags: []) }
        XCTAssertTrue(title.waitForExistence(timeout: 5)); title.click(); app.typeKey("a", modifierFlags: .command); title.typeText(f.offlineTitle); app.typeKey(.tab, modifierFlags: [])
        _ = try waitLiveConflict(f) { self.liveConflictTask($0, f)?["title"] as? String == f.offlineTitle && ($0["pending"] as? [Any])?.count == 1 }
        // Priority is in the row's context menu.
        liveConflictRow(app, f.taskID).rightClick()
        app.menuItems["Priority"].firstMatch.hover(); app.menuItems["Priority 1"].firstMatch.click()
        let queued = try waitLiveConflict(f) { self.liveConflictTask($0, f)?["priority"] as? Int == 1 && ($0["pending"] as? [Any])?.count == 2 }
        retainWindow(app, name: "Mac two real offline edits queued")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5)); liveConflictLaunch(app)
        XCTAssertTrue(liveConflictRow(app, f.taskID).waitForExistence(timeout: 10)); XCTAssertEqual(try liveConflictCache(f), queued)
        retainWindow(app, name: "Mac offline queue retained after normal Quit")
    }
    @MainActor func testLiveMacMergesCollisionAndKeepsOfflineTitleAndPhoneNotes() throws { try mergeLiveConflict() }
    /// Real phone and Mac collision: the Mac's later title wins, the phone's notes and the later offline priority stay.
    @MainActor private func mergeLiveConflict() throws {
        continueAfterFailure = false
        let f = try liveConflictFixture(keepLocal: true), app = XCUIApplication(); defer { app.terminate() }
        app.launchArguments = liveConflictArguments(f); liveConflictLaunch(app)
        let settled = try waitLiveConflict(f) { cache in
            let task = self.liveConflictTask(cache, f)
            return task?["title"] as? String == f.offlineTitle && task?["description"] as? String == f.remoteNotes && task?["priority"] as? Int == 1 && (cache["pending"] as? [Any])?.isEmpty == true
        }
        XCTAssertFalse(app.links["reviewSyncConflict"].exists)
        app.textNamed("Inbox").firstMatch.click(); XCTAssertTrue(liveConflictRow(app, f.taskID).waitForExistence(timeout: 10)); liveConflictRow(app, f.taskID).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertEqual(app.textViews["taskDescription"].value as? String, f.remoteNotes)
        retainWindow(app, name: "Mac merged phone notes and kept its later title and priority")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5)); liveConflictLaunch(app)
        XCTAssertTrue(liveConflictRow(app, f.taskID).waitForExistence(timeout: 10)); XCTAssertEqual(try liveConflictCache(f), settled)
    }
    @MainActor func testLiveMacRemovesOnlySyntheticCollisionTask() throws { try removeLiveConflict(keepLocal: false) }
    @MainActor func testLiveMacRemovesKeepLocalSyntheticTask() throws { try removeLiveConflict(keepLocal: true) }
    @MainActor private func removeLiveConflict(keepLocal: Bool) throws {
        continueAfterFailure = false
        let f = try liveConflictFixture(keepLocal: keepLocal), app = XCUIApplication(); defer { app.terminate() }
        app.launchArguments = liveConflictArguments(f); liveConflictLaunch(app); app.textNamed("Inbox").firstMatch.click()
        let row = liveConflictRow(app, f.taskID); XCTAssertTrue(row.waitForExistence(timeout: 20)); row.click()
        app.typeKey(.delete, modifierFlags: .command)
        _ = try waitLiveConflict(f) { self.liveConflictTask($0, f) == nil && ($0["pending"] as? [Any])?.isEmpty == true }
        XCTAssertFalse(row.exists)
        retainWindow(app, name: "Mac removes only the synthetic collision task")
    }
}


// Run these phases explicitly and in order with the private disposable fixture.
// The owner revokes membership between phases; a full-suite run cannot seed it.
extension TaskfoldMacUITests {
    @MainActor private func newCreationFixture() throws -> NSDictionary {
        guard Bundle(for: Self.self).bundleIdentifier == "com.dbakp.taskfold.mac.backupcanceltests.runner" else { throw XCTSkip("Dedicated recovery app required") }
        let f = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "/Users/davidbakposada/.codex/workspaces/taskfold-acceptance/new-task-revocation-native-v1.json"))) as! NSDictionary
        let a = f["account"] as! [String: String]
        guard a["userID"] == "9a8bfc3d-42ec-4c89-8f1d-c830b2215152", a["email"] == "taskfold-continuity-" + a["userID"]! + "@example.invalid", UUID(uuidString: f["project"] as! String) != nil else { throw XCTSkip("Disposable recovery fixture required") }
        return f
    }
    @MainActor private func newCreationCache(_ f: NSDictionary) throws -> NSDictionary {
        let a = f["account"] as! [String: String]
        let url = URL(fileURLWithPath: "/Users/" + NSUserName()).appendingPathComponent("Library/Containers/com.dbakp.taskfold.mac.backupcanceltests/Data/Library/Application Support/Taskfold/" + a["userID"]! + ".json")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! NSDictionary
    }
    @MainActor private func waitNewCreation(_ f: NSDictionary, _ condition: @escaping (NSDictionary) -> Bool) throws -> NSDictionary {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let cache = try? self.newCreationCache(f) else { return false }; return condition(cache)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 40), .completed)
        return try newCreationCache(f)
    }
    @MainActor private func newCreationTasks(_ c: NSDictionary, _ f: NSDictionary) -> [NSDictionary] {
        ((c["tables"] as? NSDictionary)?["tasks"] as? [NSDictionary] ?? []).filter { $0["title"] as? String == f["title"] as? String }
    }
    @MainActor private func newCreationArguments(_ f: NSDictionary) -> [String] {
        let a = f["account"] as! [String: String]
        return ["-ApplePersistenceIgnoreState", "YES", "-onboardingSeen", "YES", "-dailyBackups." + a["userID"]!, "NO"]
    }
    @MainActor func testLiveMacCreatesSharedTaskOfflineBeforeRevocation() throws {
        continueAfterFailure = false
        let f = try newCreationFixture(), a = f["account"] as! [String: String], app = XCUIApplication()
        defer { app.terminate() }
        let args = newCreationArguments(f)
        // A driver retry must keep the draft offline instead of signing in and flushing it.
        let existing = try? newCreationCache(f)
        let resume = existing.flatMap { newCreationTasks($0, f).first }
        if resume == nil {
            app.launchArguments = ["--live-auth-ui-test"] + args; liveConflictLaunch(app)
            let email = app.textFields["authEmail"], password = app.secureTextFields["authPassword"]
            XCTAssertTrue(email.waitForExistence(timeout: 30)); email.click(); email.typeText(a["email"]!)
            password.click()
            let board = NSPasteboard.general
            let saved = (board.pasteboardItems ?? []).map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
            board.clearContents(); board.setString(a["password"]!, forType: .string); app.typeKey("v", modifierFlags: .command)
            board.clearContents(); board.writeObjects(saved.map { values in let item = NSPasteboardItem(); for (type, data) in values { item.setData(data, forType: type) }; return item })
            app.buttons["nativeSignIn"].click(); XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout: 30))
            let loadedProject = app.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", f["projectName"] as! String, f["projectName"] as! String)).firstMatch
            XCTAssertTrue(loadedProject.waitForExistence(timeout: 30))
            _ = try waitNewCreation(f) { ($0["pending"] as? [Any])?.isEmpty == true && (($0["tables"] as? NSDictionary)?["projects"] as? [NSDictionary])?.contains(where: { $0["id"] as? String == f["project"] as? String }) == true }
            app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        }
        app.launchArguments = ["--continuity-offline"] + args; liveConflictLaunch(app)
        let project = app.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", f["projectName"] as! String, f["projectName"] as! String)).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10)); project.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        if let resume {
            let row = app.staticTexts["title-" + (resume["id"] as! String)]
            XCTAssertTrue(row.waitForExistence(timeout: 10)); row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        } else {
            app.typeKey("n", modifierFlags: .command)
            let input = app.textFields["quickAdd"]
            XCTAssertTrue(input.waitForExistence(timeout: 5)); input.typeText((f["title"] as! String) + " ~25m"); app.buttons["quickAddSubmit"].click()
        }
        let notes = app.textViews["taskDescription"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5)); notes.click(); app.typeKey("a", modifierFlags: .command); notes.typeText(f["notes"] as! String); app.textFields["taskTitle"].click()
        let queued = try waitNewCreation(f) { c in
            guard let t = self.newCreationTasks(c, f).first else { return false }
            return t["project_id"] as? String == f["project"] as? String && t["description"] as? String == f["notes"] as? String && t["duration_minutes"] as? Int == 25 && (c["pending"] as? [NSDictionary])?.contains(where: { $0["recordID"] as? String == t["id"] as? String && $0["method"] as? String == "POST" }) == true
        }
        XCTAssertEqual(newCreationTasks(queued, f).count, 1)
        retainWindow(app, name: "New shared task and notes saved offline")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5)); liveConflictLaunch(app)
        XCTAssertEqual(try newCreationCache(f), queued)
        retainWindow(app, name: "New task pending POST retained after normal Quit")
    }
    @MainActor func testLiveMacRestoresNewTaskAfterOwnerRevokesAccess() throws {
        continueAfterFailure = false
        let f = try newCreationFixture(), a = f["account"] as! [String: String], app = XCUIApplication()
        defer { app.terminate() }
        XCTAssertNotNil(f["taskID"], "Run owner revocation before this phase")
        app.launchArguments = newCreationArguments(f); liveConflictLaunch(app)
        let review = app.buttons["reviewAccessRecovery"]
        XCTAssertTrue(review.waitForExistence(timeout: 40))
        _ = try waitNewCreation(f) { self.newCreationTasks($0, f).isEmpty && ($0["pending"] as? [Any])?.isEmpty == true }
        retainWindow(app, name: "Actual forbidden new task retained in encrypted recovery")
        review.click()
        let copy = app.menuButtons["recovery-Access removed"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 10)); copy.click(); app.menuItems["Preview restore"].firstMatch.click()
        let apply = app.buttons["restoreApply"].firstMatch
        XCTAssertTrue(apply.waitForExistence(timeout: 10)); XCTAssertTrue(apply.isEnabled)
        retainWindow(app, name: "New task encrypted restore preview")
        apply.click()
        let ok = app.buttons["OK"].firstMatch
        XCTAssertTrue(ok.waitForExistence(timeout: 20)); app.typeKey(.return, modifierFlags: [])
        let restored = try waitNewCreation(f) { c in
            guard let t = self.newCreationTasks(c, f).first, let projects = (c["tables"] as? NSDictionary)?["projects"] as? [NSDictionary] else { return false }
            return t["description"] as? String == f["notes"] as? String && t["duration_minutes"] as? Int == 25 && t["user_id"] as? String == a["userID"] && projects.contains { $0["id"] as? String == t["project_id"] as? String && $0["user_id"] as? String == a["userID"] && $0["id"] as? String != f["project"] as? String } && (c["pending"] as? [Any])?.isEmpty == true
        }
        XCTAssertEqual(newCreationTasks(restored, f).count, 1)
        app.buttons["Done"].firstMatch.click()
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5)); liveConflictLaunch(app)
        _ = try waitNewCreation(f) { self.newCreationTasks($0, f) == self.newCreationTasks(restored, f) && ($0["pending"] as? [Any])?.isEmpty == true }
        XCTAssertTrue(app.buttons["reviewAccessRecovery"].exists)
        retainWindow(app, name: "Restored new task persists after normal Quit")
    }
}


extension TaskfoldMacUITests {
    @MainActor private func phoneRecoveryReceiptFixture() throws -> (LiveConflictFixture, String) {
        guard Bundle(for: Self.self).bundleIdentifier == "com.dbakp.taskfold.mac.backupcanceltests.runner" else { throw XCTSkip("Dedicated Mac receipt app required") }
        let f = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "/private/tmp/taskfold-phone-creation-receipt-v1.json"))) as! NSDictionary
        let a = f["account"] as! [String: String]
        guard a["userID"] == "9a8bfc3d-42ec-4c89-8f1d-c830b2215152", a["email"] == "taskfold-continuity-" + a["userID"]! + "@example.invalid", UUID(uuidString: f["restoredTaskID"] as! String) != nil, UUID(uuidString: f["restoredProjectID"] as! String) != nil else { throw XCTSkip("Disposable phone recovery receipt required") }
        return (LiveConflictFixture(account: a, taskID: f["restoredTaskID"] as! String, originalTitle: f["title"] as! String, offlineTitle: f["title"] as! String, remoteTitle: f["title"] as! String, remoteNotes: f["notes"] as! String), f["restoredProjectID"] as! String)
    }
    @MainActor func testLiveMacReceivesPhoneRecoveredNewTaskAndRelaunches() throws {
        continueAfterFailure = false
        let (f, projectID) = try phoneRecoveryReceiptFixture(), app = XCUIApplication()
        defer { app.terminate() }
        app.launchArguments = liveConflictArguments(f); liveConflictLaunch(app)
        let received = try waitLiveConflict(f) { c in
            guard let t = self.liveConflictTask(c, f), let projects = (c["tables"] as? NSDictionary)?["projects"] as? [NSDictionary] else { return false }
            return t["title"] as? String == f.originalTitle && t["description"] as? String == f.remoteNotes && t["duration_minutes"] as? Int == 45 && t["priority"] as? Int == 2 && t["project_id"] as? String == projectID && t["user_id"] as? String == f.account["userID"] && projects.contains { $0["id"] as? String == projectID && $0["user_id"] as? String == f.account["userID"] } && (c["pending"] as? [Any])?.isEmpty == true
        }
        // Acknowledge only the previous disposable Mac case's retained notice.
        if app.buttons["dismissAccessRecovery"].exists { app.buttons["dismissAccessRecovery"].click() }
        func inspect() {
            app.typeKey("5", modifierFlags: .command)
            let row = liveConflictRow(app, f.taskID)
            XCTAssertTrue(row.waitForExistence(timeout: 15)); row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            let title = app.textFields["taskTitle"]
            if !title.waitForExistence(timeout: 3) { app.typeKey(.return, modifierFlags: []) }
            XCTAssertTrue(title.waitForExistence(timeout: 5)); XCTAssertEqual(title.value as? String, f.originalTitle)
            XCTAssertEqual(app.textViews["taskDescription"].value as? String, f.remoteNotes)
        }
        inspect(); retainWindow(app, name: "Mac opens phone-owned recovery copy with full notes and estimate")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5)); liveConflictLaunch(app)
        _ = try waitLiveConflict(f) { self.liveConflictTask($0, f) == self.liveConflictTask(received, f) && ($0["pending"] as? [Any])?.isEmpty == true }
        inspect(); retainWindow(app, name: "Mac signed-in normal Quit retains phone recovery copy")
    }
    @MainActor func testLiveMacReceivesPhoneRecoverySyntheticCleanup() throws {
        continueAfterFailure = false
        let (f, projectID) = try phoneRecoveryReceiptFixture(), app = XCUIApplication()
        defer { app.terminate() }
        app.launchArguments = liveConflictArguments(f); liveConflictLaunch(app)
        _ = try waitLiveConflict(f) { c in
            self.liveConflictTask(c, f) == nil && !((c["tables"] as? NSDictionary)?["projects"] as? [NSDictionary] ?? []).contains { $0["id"] as? String == projectID } && (c["pending"] as? [Any])?.isEmpty == true
        }
        app.typeKey("5", modifierFlags: .command); XCTAssertFalse(liveConflictRow(app, f.taskID).exists)
        retainWindow(app, name: "Mac receives exact synthetic phone recovery cleanup")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
    }
}

extension TaskfoldMacUITests {

    @MainActor private func labelFixture() throws -> (LiveConflictFixture, [String: String]) {
        guard Bundle(for: Self.self).bundleIdentifier == "com.dbakp.taskfold.mac.backupcanceltests.runner" else { throw XCTSkip("Dedicated label continuity runner required") }
        let values = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "/private/tmp/taskfold-label-native-v1.json"))) as! [String: Any]
        let account = values["account"] as! [String: String], labels = values["labels"] as! [String: String]
        guard account["userID"] == "9a8bfc3d-42ec-4c89-8f1d-c830b2215152", account["email"] == "taskfold-continuity-" + account["userID"]! + "@example.invalid", UUID(uuidString: values["taskID"] as! String) != nil, labels.count == 4, labels.values.allSatisfy({ UUID(uuidString: $0) != nil }) else { throw XCTSkip("Disposable label fixture required") }
        let title = values["title"] as! String
        return (LiveConflictFixture(account: account, taskID: values["taskID"] as! String, originalTitle: title, offlineTitle: title, remoteTitle: title, remoteNotes: values["notes"] as! String), labels)
    }
    @MainActor private func hasLabels(_ cache: NSDictionary, _ f: LiveConflictFixture, _ ids: [String]) -> Bool {
        Set(liveConflictTask(cache, f)?["labels"] as? [String] ?? []) == Set(ids)
    }

    /// Return opens the selected task's details popover (a 440 pt NSPopover that hosts the same form the inspector pane did); a click opens it too.
    @MainActor private func openDetails(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let title = app.descendants(matching: .any)["taskTitle"].firstMatch
        if title.exists { return }
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Return opens the selected task's details popover", file: file, line: line)
    }
    /// With several tasks selected, the toolbar's Details button opens the batch editor; its Deadline row opens the deadline sheet.
    @MainActor private func openBatchDeadlines(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let details = app.descendants(matching: .any)["detailsButton"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 5), "The Details button is in the toolbar", file: file, line: line); details.click()
        XCTAssertTrue(app.descendants(matching: .any)["batchEditor"].firstMatch.waitForExistence(timeout: 5), "Details opens the batch editor for the selection", file: file, line: line)
        let row = app.buttons["batchDeadline"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "The batch editor has a Deadline row", file: file, line: line); row.click()
    }
    /// The details popover's scroll view (the one that holds the title field).
    @MainActor private func detailsScroll(_ app: XCUIApplication) -> XCUIElement { app.scrollViews.containing(.textField, identifier: "taskTitle").firstMatch }
    /// Closes the details popover (Esc), leaving the task selected.
    @MainActor private func closeDetails(_ app: XCUIApplication) { app.typeKey(.escape, modifierFlags: []) }
    /// Opens a property chip's popover from the task detail's chip row.
    @MainActor private func openChip(_ app: XCUIApplication, _ id: String) {
        let chip = inspectorProperty(app, id)
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "Missing property \(id)"); chip.click()
    }
    /// The inspector shows only properties that are set (design review mac-r1); an unset one is added from "Add ⌄".
    /// Adding opens its editor, which is dismissed here so callers can click the row as before.
    @MainActor private func inspectorProperty(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        let row = app.buttons[id]
        if row.waitForExistence(timeout: 3) { return row }
        let titles = ["taskDate": "Date", "taskPriority": "Priority", "taskLabels": "Labels", "taskReminders": "Reminder", "taskDuration": "Estimate", "taskDeadline": "Deadline"]
        guard let title = titles[id] else { return row }
        let add = app.descendants(matching: .any)["taskAddProperty"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5)); add.click()
        let item = app.menuItems[title].firstMatch; XCTAssertTrue(item.waitForExistence(timeout: 5)); item.click()
        _ = row.waitForExistence(timeout: 5); app.typeKey(.escape, modifierFlags: [])
        return row
    }
    /// Opens the destination popover (project and section pickers) below the chips.
    @MainActor private func openDestination(_ app: XCUIApplication) {
        guard !app.popUpButtons["taskProjectPicker"].exists else { return }
        let destination = app.buttons["taskDestination"]
        XCTAssertTrue(destination.waitForExistence(timeout: 5)); destination.click()
    }
    /// Assigns through the Assignee chip, or through "+" then Assignee when the task is unassigned.
    @MainActor private func openAssigneePicker(_ app: XCUIApplication) {
        let chip = app.buttons["taskAssignee"]
        if chip.waitForExistence(timeout: 3) { chip.click(); return }
        let plus = app.descendants(matching: .any)["taskAddProperty"].firstMatch
        XCTAssertTrue(plus.waitForExistence(timeout: 5)); plus.click()
        let item = app.menuItems.matching(NSPredicate(format: "title == %@ AND enabled == true", "Assignee")).firstMatch; XCTAssertTrue(item.waitForExistence(timeout: 5)); item.click()
    }
    /// "Show notes in widgets" now lives in the header's "…" menu. Reads 1 or 0, then closes the menu.
    @MainActor private func notesPinned(_ app: XCUIApplication) -> Int? {
        let menu = app.descendants(matching: .any)["taskMoreMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5)); menu.click()
        let item = app.menuItems["pinTaskNotes"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        let value = item.value
        app.typeKey(.escape, modifierFlags: [])
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return ["1", "✓", "on", "true"].contains(text.lowercased()) ? 1 : 0 }
        return 0
    }
    @MainActor private func togglePinnedNotes(_ app: XCUIApplication) {
        let menu = app.descendants(matching: .any)["taskMoreMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5)); menu.click()
        let item = app.menuItems["pinTaskNotes"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5)); item.click()
    }
    @MainActor private func labelControl(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        let control = app.descendants(matching: .any)["taskLabel-" + id].firstMatch
        if !control.exists {
            let unset = app.buttons["taskLabels"]
            (unset.exists ? unset : app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "taskLabelChip-")).firstMatch).click()
        }
        for _ in 0..<12 { if control.exists && control.isHittable { break }; detailsScroll(app).swipeUp() }
        XCTAssertTrue(control.exists); XCTAssertTrue(control.isHittable); return control
    }
    @MainActor private func openLabelTask(_ app: XCUIApplication, _ f: LiveConflictFixture) {
        app.textNamed("Inbox").firstMatch.click()
        let row = liveConflictRow(app, f.taskID); XCTAssertTrue(row.waitForExistence(timeout: 30)); row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        if !app.descendants(matching: .any)["taskTitle"].firstMatch.waitForExistence(timeout: 3) { app.typeKey(.return, modifierFlags: []) }
    }
    @MainActor func testLiveMacQueuesIndependentLabelMembership() throws {
        continueAfterFailure = false
        let (f, labels) = try labelFixture(), app = XCUIApplication(); defer { app.terminate() }
        app.launchArguments = ["--live-auth-ui-test"] + liveConflictArguments(f); liveConflictLaunch(app)
        let email = app.textFields["authEmail"], password = app.secureTextFields["authPassword"]
        XCTAssertTrue(email.waitForExistence(timeout: 30)); email.click(); email.typeText(f.account["email"]!); password.click(); password.typeText(f.account["password"]!); app.buttons["nativeSignIn"].click()
        XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout: 30))
        _ = try waitLiveConflict(f) { self.hasLabels($0, f, [labels["shared"]!]) && ($0["pending"] as? [Any])?.isEmpty == true }
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        app.launchArguments = ["--continuity-offline"] + liveConflictArguments(f); liveConflictLaunch(app); openLabelTask(app, f)
        labelControl(app, labels["mac"]!).click()
        _ = try waitLiveConflict(f) { self.hasLabels($0, f, [labels["shared"]!, labels["mac"]!]) && ($0["pending"] as? [Any])?.count == 1 }
        labelControl(app, labels["later"]!).click()
        let queued = try waitLiveConflict(f) { self.hasLabels($0, f, [labels["shared"]!, labels["mac"]!, labels["later"]!]) && ($0["pending"] as? [Any])?.count == 2 }
        retainWindow(app, name: "Two offline label memberships queued")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5)); liveConflictLaunch(app)
        XCTAssertEqual(try liveConflictCache(f), queued)
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
    }
    @MainActor func testLiveMacKeepsLabelsWithoutLosingPhoneMembership() throws {
        continueAfterFailure = false
        let (f, labels) = try labelFixture(), app = XCUIApplication(); defer { app.terminate() }
        app.launchArguments = liveConflictArguments(f); liveConflictLaunch(app)
        try verifyResolvedLabels(app, f, labels)
        XCTAssertFalse(app.links["reviewSyncConflict"].exists)
    }
    @MainActor func testLiveMacRetainsResolvedLabelMembershipAfterRelaunch() throws {
        continueAfterFailure = false
        let (f, labels) = try labelFixture(), app = XCUIApplication(); defer { app.terminate() }
        app.launchArguments = liveConflictArguments(f); liveConflictLaunch(app)
        try verifyResolvedLabels(app, f, labels)
    }
    @MainActor private func verifyResolvedLabels(_ app: XCUIApplication, _ f: LiveConflictFixture, _ labels: [String: String]) throws {
        let settled = try waitLiveConflict(f) { self.hasLabels($0, f, Array(labels.values)) && self.liveConflictTask($0, f)?["description"] as? String == f.remoteNotes && ($0["pending"] as? [Any])?.isEmpty == true }
        openLabelTask(app, f)
        XCTAssertEqual(app.textViews["taskDescription"].value as? String, f.remoteNotes)
        // Native macOS switches return NSNumber; iOS switches return String.
        for id in labels.values { XCTAssertEqual((labelControl(app, id).value as? NSNumber)?.intValue, 1) }
        retainWindow(app, name: "All independent labels preserved after Keep my edit")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5)); liveConflictLaunch(app)
        _ = try waitLiveConflict(f) { self.hasLabels($0, f, Array(labels.values)) && ($0["pending"] as? [Any])?.isEmpty == true }
        XCTAssertEqual(try liveConflictCache(f), settled)
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
    }
}

// Scoped read-only regression for retained cold cloud/Settings runtime findings.
// No fixture records are created, edited or removed. Run explicitly with the
// existing guarded account and a fresh private server baseline.
extension TaskfoldMacUITests {
    @MainActor func testLiveMacColdCloudSettingsReadOnlyAndRelaunch() throws {
        continueAfterFailure = false
        let f = try liveConflictFixture(), app = XCUIApplication(); defer { app.terminate() }
        let server = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "/private/tmp/taskfold-cold-cloud-settings-server-before.json"))) as! NSDictionary
        let expectedIDs = Set((server["tasks"] as! [NSDictionary]).compactMap { $0["id"] as? String })
        XCTAssertFalse(expectedIDs.isEmpty)
        func settled() throws -> NSDictionary {
            try waitLiveConflict(f) { cache in
                let tables = cache["tables"] as? NSDictionary
                let tasks = tables?["tasks"] as? [NSDictionary] ?? []
                return Set(tasks.compactMap { $0["id"] as? String }) == expectedIDs && (cache["pending"] as? [Any])?.isEmpty == true
            }
        }
        func stableTables(_ cache: NSDictionary) throws -> [String: [String]] {
            let tables = cache["tables"] as! NSDictionary
            return try Dictionary(uniqueKeysWithValues: (server.allKeys as! [String]).map { table in
                let rows = try XCTUnwrap(tables[table] as? [NSDictionary], "Missing synced table")
                return (table, try rows.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]).base64EncodedString() }.sorted())
            })
        }
        app.launchArguments = ["--live-auth-ui-test"] + liveConflictArguments(f); liveConflictLaunch(app)
        let email = app.textFields["authEmail"], password = app.secureTextFields["authPassword"]
        XCTAssertTrue(email.waitForExistence(timeout: 20)); email.click(); email.typeText(f.account["email"]!)
        password.click(); password.typeText(f.account["password"]!); app.buttons["nativeSignIn"].click()
        XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout: 30))
        let before = try stableTables(settled())
        app.typeKey("5", modifierFlags: .command)
        let id = try XCTUnwrap(expectedIDs.sorted().first), row = liveConflictRow(app, id)
        XCTAssertTrue(row.waitForExistence(timeout: 15)); row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let title = app.descendants(matching: .any)["taskTitle"].firstMatch
        if !title.waitForExistence(timeout: 3) { app.typeKey(.return, modifierFlags: []) }
        XCTAssertTrue(title.waitForExistence(timeout: 5)); retainWindow(app, name: "Cold cloud list and inspector without edits")
        func settingsWalk(_ name: String) {
            app.typeKey(",", modifierFlags: .command)
            for tab in ["General", "Appearance", "Account"] {
                let button = app.buttons[tab].firstMatch; XCTAssertTrue(button.waitForExistence(timeout: 8)); button.click()
            }
            XCTAssertTrue(app.buttons["Save Profile"].waitForExistence(timeout: 5))
            let restore = app.buttons["backupImport"]; XCTAssertTrue(restore.exists)
            retainWindow(app, name: name)
            restore.click(); XCTAssertTrue(app.sheets.buttons["Cancel"].firstMatch.waitForExistence(timeout: 5)); app.sheets.buttons["Cancel"].firstMatch.click()
            XCTAssertTrue(restore.waitForExistence(timeout: 5))
            app.windows["Account"].buttons["_XCUI:CloseWindow"].click()
        }
        settingsWalk("Cloud Account and recovery controls before normal Quit")
        XCTAssertEqual(try stableTables(settled()), before)
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        app.launchArguments = liveConflictArguments(f); liveConflictLaunch(app)
        XCTAssertEqual(try stableTables(settled()), before)
        settingsWalk("Cloud Account and recovery controls after ordinary relaunch")
        XCTAssertEqual(try stableTables(settled()), before)
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
    }
}

// Read-only original imported-account startup and open-Settings relaunch probe.
// Explicit private fixture and runner guards prevent ordinary suite execution.
extension TaskfoldMacUITests {
    @MainActor func testImportedWorkspaceStartupAndOpenSettingsRelaunchReadOnly() throws {
        continueAfterFailure = false
        guard Bundle(for: Self.self).bundleIdentifier == "com.dbakp.taskfold.mac.backupcanceltests.runner" else { throw XCTSkip("Dedicated isolated app required") }
        let account = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: URL(fileURLWithPath: "/private/tmp/taskfold-provider-import-native.txt")))
        guard account["userID"] == "316d6706-449c-4ab8-8480-db12e7d92642",
              account["email"]?.hasPrefix("taskfold-todoist-readonly-") == true,
              account["email"]?.hasSuffix("@example.invalid") == true else { throw XCTSkip("Original disposable imported owner required") }
        let baselineURL = URL(fileURLWithPath: "/Users/" + NSUserName() + "/.codex/workspaces/taskfold-acceptance/mac-imported-runtime-server-before-v1.json")
        let server = try JSONSerialization.jsonObject(with: Data(contentsOf: baselineURL)) as! NSDictionary
        let taskCount = (server["tasks"] as! [NSDictionary]).count
        XCTAssertGreaterThanOrEqual(taskCount, 256)
        let cacheURL = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.backupcanceltests/Data/Library/Application Support/Taskfold/" + account["userID"]! + ".json")
        func cache() throws -> NSDictionary { try JSONSerialization.jsonObject(with: Data(contentsOf: cacheURL)) as! NSDictionary }
        func tables(_ snapshot: NSDictionary) throws -> [String: [String]] {
            let source = snapshot["tables"] as! NSDictionary
            return try Dictionary(uniqueKeysWithValues: (source.allKeys as! [String]).map { table in
                let rows = try XCTUnwrap(source[table] as? [NSDictionary])
                return (table, try rows.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]).base64EncodedString() }.sorted())
            })
        }
        func settled() throws -> NSDictionary {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard let snapshot = try? cache(), let t = snapshot["tables"] as? NSDictionary else { return false }
                return (t["tasks"] as? [Any])?.count == taskCount && (snapshot["pending"] as? [Any])?.isEmpty == true
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 40), .completed)
            return try cache()
        }
        let app = XCUIApplication(); defer { app.terminate() }
        let arguments = ["-ApplePersistenceIgnoreState", "NO", "-onboardingSeen", "YES", "-dailyBackups." + account["userID"]!, "NO"]
        app.launchArguments = ["--live-auth-ui-test"] + arguments; liveConflictLaunch(app)
        let email = app.textFields["authEmail"], password = app.secureTextFields["authPassword"]
        XCTAssertTrue(email.waitForExistence(timeout: 25)); email.click(); email.typeText(account["email"]!)
        password.click(); password.typeText(account["password"]!); app.buttons["nativeSignIn"].click()
        XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout: 30))
        // Open Account while initial cloud loading may still be in progress.
        app.typeKey(",", modifierFlags: .command)
        let accountTab = app.buttons["Account"].firstMatch; XCTAssertTrue(accountTab.waitForExistence(timeout: 8)); accountTab.click()
        XCTAssertTrue(app.buttons["Save Profile"].waitForExistence(timeout: 8))
        let before = try tables(settled())
        XCTAssertEqual(before.count, 14)
        retainWindow(app, name: "Imported Account open during initial cloud startup")
        // Leave Settings open; do not override OS window restoration on relaunch.
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
        app.launchArguments = arguments; liveConflictLaunch(app)
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 30))
        let restoredAccount = app.buttons["Save Profile"].waitForExistence(timeout: 3)
        let receipt = XCTAttachment(string: "Account controls restored automatically: \(restoredAccount); OS restoration enabled; Settings left open at Quit")
        receipt.name = "Settings restoration observation"; receipt.lifetime = .keepAlways; add(receipt)
        XCTAssertEqual(try tables(settled()), before)
        if !restoredAccount {
            app.typeKey(",", modifierFlags: .command)
            let tab = app.buttons["Account"].firstMatch; XCTAssertTrue(tab.waitForExistence(timeout: 8)); tab.click()
        }
        XCTAssertTrue(app.buttons["Save Profile"].waitForExistence(timeout: 8))
        retainWindow(app, name: "Imported Account after open-Settings normal relaunch")
        app.windows["Account"].buttons["_XCUI:CloseWindow"].click()
        app.typeKey("5", modifierFlags: .command)
        XCTAssertTrue(app.outlines.firstMatch.exists)
        XCTAssertEqual(try tables(settled()), before)
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
    }
}

// Exercise the actual local Account -> authenticated Account transition and
// unsaved profile draft during sync. The server profile must never be saved.
extension TaskfoldMacUITests {
    @MainActor func testLiveLocalAccountDirtyProfileSyncAndRelaunchReadOnly() throws {
        continueAfterFailure = false
        let f = try liveConflictFixture(), app = XCUIApplication(); defer { app.terminate() }
        let server = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "/private/tmp/taskfold-cold-cloud-settings-server-before.json"))) as! NSDictionary
        let profile = try XCTUnwrap((server["profiles"] as? [NSDictionary])?.first { $0["user_id"] as? String == f.account["userID"] })
        // This guarded continuity account has Native Handoff Test in sign-in metadata;
        // a null profile display_name legitimately falls back to that identity.
        let storedName = profile["display_name"] as? String ?? ""
        let savedName = storedName.isEmpty ? "Native Handoff Test" : storedName
        let draft = "Unsaved isolated profile runtime check"
        func cacheTables() throws -> NSDictionary { try XCTUnwrap(try liveConflictCache(f)["tables"] as? NSDictionary) }
        app.launchArguments = ["--uitesting", "--live-auth-ui-test"] + liveConflictArguments(f); liveConflictLaunch(app)
        app.typeKey(",", modifierFlags: .command)
        let account = app.buttons["Account"].firstMatch; XCTAssertTrue(account.waitForExistence(timeout: 8)); account.click()
        let login = app.buttons["accountSignIn"]; XCTAssertTrue(login.waitForExistence(timeout: 5)); login.click()
        let email = app.textFields["authEmail"], password = app.secureTextFields["authPassword"]
        XCTAssertTrue(email.waitForExistence(timeout: 8)); email.click(); email.typeText(f.account["email"]!)
        password.click(); password.typeText(f.account["password"]!); app.buttons["nativeSignIn"].click()
        XCTAssertTrue(app.buttons["Save Profile"].waitForExistence(timeout: 30))
        let name = app.windows["Account"].textFields.firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in name.value as? String == savedName }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
        _ = try waitLiveConflict(f) { snapshot in
            guard let tables = snapshot["tables"] as? NSDictionary else { return false }
            return (snapshot["pending"] as? [Any])?.isEmpty == true && Set(server.allKeys as! [String]).isSubset(of: Set(tables.allKeys as! [String]))
        }
        let before = try cacheTables()
        name.click(); name.typeKey("a", modifierFlags: .command); name.typeText(draft)
        let sync = app.buttons["Sync Now"]; XCTAssertTrue(sync.waitForExistence(timeout: 15)); sync.click()
        XCTAssertTrue(sync.waitForExistence(timeout: 15))
        let idle = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in sync.isEnabled }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [idle], timeout: 25), .completed)
        XCTAssertEqual(name.value as? String, draft)
        XCTAssertEqual(try cacheTables(), before)
        retainWindow(app, name: "Unsaved profile draft retained through live sync")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
        app.launchArguments = liveConflictArguments(f); liveConflictLaunch(app)
        app.typeKey(",", modifierFlags: .command)
        let tab = app.buttons["Account"].firstMatch; XCTAssertTrue(tab.waitForExistence(timeout: 8)); tab.click()
        XCTAssertTrue(app.buttons["Save Profile"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.windows["Account"].textFields.firstMatch.value as? String, savedName)
        XCTAssertEqual(try cacheTables(), before)
        retainWindow(app, name: "Saved cloud profile restored after unsaved draft Quit")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
    }
}

// Mirrors the human listening sequence and checks durable state, not just speech
// or an Undo menu's enabled state. Isolated runner only; no cloud records.
extension TaskfoldMacUITests {
    @MainActor func testKeyboardUndoAfterAutosavedTitleAndCompletionFeedbackExpires() throws {
        continueAfterFailure = false
        guard Bundle(for: Self.self).bundleIdentifier == "com.dbakp.taskfold.mac.backupcanceltests.runner" else { throw XCTSkip("Dedicated local keyboard app required") }
        let modeFile = URL(fileURLWithPath: "/private/tmp/taskfold-keyboard-undo-expected-voiceover.json")
        let expectsVoiceOver = FileManager.default.fileExists(atPath: modeFile.path) ? try JSONDecoder().decode(Bool.self, from: Data(contentsOf: modeFile)) : false
        XCTAssertEqual(NSWorkspace.shared.isVoiceOverEnabled, expectsVoiceOver)
        defer { XCTAssertEqual(NSWorkspace.shared.isVoiceOverEnabled, expectsVoiceOver, "VoiceOver mode must remain stable through the native case") }
        let modeReceipt = XCTAttachment(string: "Expected VoiceOver enabled: \(expectsVoiceOver); observed: \(NSWorkspace.shared.isVoiceOverEnabled)")
        modeReceipt.name = "Native VoiceOver mode"; modeReceipt.lifetime = .keepAlways; add(modeReceipt)
        let app = XCUIApplication(); defer { app.terminate() }
        app.launchArguments = ["--uitesting", "--live-auth-ui-test", "--quick-entry-fixture", "-onboardingSeen", "YES"]
        liveConflictLaunch(app)
        XCTAssertTrue(app.buttons["addTask"].waitForExistence(timeout: 20), "Local workspace must be ready before capture")
        app.typeKey("n", modifierFlags: .command)
        let input = app.textFields["quickAdd"]; XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.typeText("Keyboard capture proof"); app.buttons["quickAddSubmit"].click()
        let title = app.textFields["taskTitle"]; XCTAssertTrue(title.waitForExistence(timeout: 8))
        title.click(); title.typeKey("a", modifierFlags: .command); title.typeText("Keyboard editing proof")
        let cacheURL = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.backupcanceltests/Data/Library/Application Support/Taskfold/ui-testing.json")
        func cache() throws -> NSDictionary { try JSONSerialization.jsonObject(with: Data(contentsOf: cacheURL)) as! NSDictionary }
        func sample() throws -> NSDictionary {
            let tables = try XCTUnwrap(try cache()["tables"] as? NSDictionary)
            let tasks = try XCTUnwrap(tables["tasks"] as? [NSDictionary]); XCTAssertEqual(tasks.count, 1)
            return try XCTUnwrap(tasks.first)
        }
        func waitCompleted(_ completed: Bool) throws {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard let task = try? sample() else { return false }
                return task["title"] as? String == "Keyboard editing proof" && (task["completed"] as? NSNumber)?.boolValue == completed
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed)
        }
        try waitCompleted(false)
        let id = try XCTUnwrap(try sample()["id"] as? String)
        let row = app.staticTexts["title-" + id]
        XCTAssertTrue(row.waitForExistence(timeout: 8)); row.click()
        app.typeKey(" ", modifierFlags: []); try waitCompleted(true)
        XCTAssertTrue(waitForDisappearance(row, timeout: 8))
        let feedback = app.descendants(matching: .any)["undoConfirmation"]
        XCTAssertTrue(feedback.waitForExistence(timeout: 2))
        XCTAssertTrue(waitForDisappearance(feedback, timeout: 8), "Undo must survive feedback dismissal while the user listens")
        app.typeKey("z", modifierFlags: .command); try waitCompleted(false)
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let reopened = try sample()
        let undoReceipt = XCTAttachment(string: "Saved title: \(reopened["title"] ?? NSNull()); completed: \(reopened["completed"] ?? NSNull())")
        undoReceipt.name = "Keyboard Undo durable state after feedback expiry"; undoReceipt.lifetime = .keepAlways; add(undoReceipt)
        app.typeKey("z", modifierFlags: [.command, .shift]); try waitCompleted(true)
        app.typeKey("z", modifierFlags: .command); try waitCompleted(false)
        let before = try cache()
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
        app.launchArguments = ["--uitesting", "-onboardingSeen", "YES"]; liveConflictLaunch(app)
        XCTAssertTrue(app.buttons["addTask"].waitForExistence(timeout: 20))
        app.typeKey("5", modifierFlags: .command)
        XCTAssertTrue(row.waitForExistence(timeout: 10)); try waitCompleted(false)
        XCTAssertEqual(try cache(), before)
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
    }
}

extension TaskfoldMacUITests {

    @MainActor private func collectionFixture() throws -> (LiveConflictFixture, [String: Any]) {
        guard Bundle(for: Self.self).bundleIdentifier == "com.dbakp.taskfold.mac.backupcanceltests.runner" else { throw XCTSkip("Dedicated collection test app required") }
        let v = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "/private/tmp/taskfold-collection-native-v1.json"))) as! [String: Any]
        let a = v["account"] as! [String: String]
        guard a["userID"] == "9a8bfc3d-42ec-4c89-8f1d-c830b2215152", a["email"] == "taskfold-continuity-" + a["userID"]! + "@example.invalid", UUID(uuidString: v["taskID"] as! String) != nil, (v["originalTitle"] as! String).hasPrefix("Collection continuity proof ") else { throw XCTSkip("Disposable collection fixture required") }
        return (LiveConflictFixture(account: a, taskID: v["taskID"] as! String, originalTitle: v["originalTitle"] as! String, offlineTitle: v["offlineTitle"] as! String, remoteTitle: v["remoteTitle"] as! String, remoteNotes: v["remoteNotes"] as! String), v)
    }
    @MainActor private func collectionTexts(_ cache: NSDictionary, _ f: LiveConflictFixture) -> [String] {
        (liveConflictTask(cache, f)?["comments"] as? [NSDictionary] ?? []).map { $0["text"] as? String ?? "" }
    }
    @MainActor private func expectedCollectionTexts(_ v: [String: Any]) -> [String] {
        [v["remoteComment"] as! String] + ((v["keepLocal"] as! Bool) ? [v["firstComment"] as! String] : []) + [v["laterComment"] as! String]
    }

    @MainActor private func openCollectionTask(_ app: XCUIApplication, _ f: LiveConflictFixture) {
        app.textNamed("Inbox").firstMatch.click()
        let row = liveConflictRow(app, f.taskID); XCTAssertTrue(row.waitForExistence(timeout: 30)); row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        if !app.descendants(matching: .any)["taskTitle"].firstMatch.waitForExistence(timeout: 3) { app.typeKey(.return, modifierFlags: []) }
        XCTAssertTrue(app.descendants(matching: .any)["taskTitle"].firstMatch.waitForExistence(timeout: 5))
    }
    @MainActor private func revealCollectionComments(_ app: XCUIApplication) -> XCUIElement {
        let editor = app.textViews["commentEditor"]
        if !editor.waitForExistence(timeout: 2) {
            // Comments appear when added from "Add ⌄" (or once the task has one).
            app.descendants(matching: .any)["taskAddProperty"].firstMatch.click(); app.menuItems["Comment"].firstMatch.click()
        }
        let form = app.scrollViews.containing(.textView, identifier: "commentEditor").firstMatch
        for _ in 0..<15 { if editor.exists && editor.isHittable { break }; form.scroll(byDeltaX: 0, deltaY: -400) }
        XCTAssertTrue(editor.exists); XCTAssertTrue(editor.isHittable); return editor
    }
    @MainActor func testLiveMacAddsIndependentCommentWhilePhoneHasTwoOfflineEdits() throws {
        continueAfterFailure = false
        let (f, v) = try collectionFixture(), app = XCUIApplication(); defer { app.terminate() }
        app.launchArguments = ["--live-auth-ui-test"] + liveConflictArguments(f); liveConflictLaunch(app)
        let email = app.textFields["authEmail"], password = app.secureTextFields["authPassword"]
        XCTAssertTrue(email.waitForExistence(timeout: 30)); email.click(); email.typeText(f.account["email"]!); password.click(); password.typeText(f.account["password"]!); app.buttons["nativeSignIn"].click()
        openCollectionTask(app, f)
        let title = app.descendants(matching: .any)["taskTitle"].firstMatch
        title.click(); title.typeKey("a", modifierFlags: .command); title.typeText(f.remoteTitle); app.typeKey(.tab, modifierFlags: [])
        _ = try waitLiveConflict(f) { self.liveConflictTask($0, f)?["title"] as? String == f.remoteTitle && ($0["pending"] as? [Any])?.isEmpty == true }
        let notes = app.descendants(matching: .any)["taskDescription"].firstMatch
        notes.click(); notes.typeKey("a", modifierFlags: .command); notes.typeText(f.remoteNotes); title.click()
        _ = try waitLiveConflict(f) { self.liveConflictTask($0, f)?["description"] as? String == f.remoteNotes && ($0["pending"] as? [Any])?.isEmpty == true }
        let editor = revealCollectionComments(app); editor.click(); editor.typeText(v["remoteComment"] as! String); app.buttons["Add comment"].click()
        let settled = try waitLiveConflict(f) { self.collectionTexts($0, f) == [v["remoteComment"] as! String] && ($0["pending"] as? [Any])?.isEmpty == true }
        retainWindow(app, name: "Mac independent comment before phone review")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
        app.launchArguments = liveConflictArguments(f); liveConflictLaunch(app)
        let restored = try waitLiveConflict(f) { self.collectionTexts($0, f) == [v["remoteComment"] as! String] && ($0["pending"] as? [Any])?.isEmpty == true }
        XCTAssertEqual(liveConflictTask(restored, f), liveConflictTask(settled, f))
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
    }
    @MainActor func testLiveMacReceivesReviewedCollectionAndRetainsWholeTaskAfterRelaunch() throws {
        continueAfterFailure = false
        let (f, v) = try collectionFixture(), app = XCUIApplication(); defer { app.terminate() }
        app.launchArguments = liveConflictArguments(f); liveConflictLaunch(app)
        let expected = expectedCollectionTexts(v), title = (v["keepLocal"] as! Bool) ? f.offlineTitle : f.remoteTitle
        let settled = try waitLiveConflict(f) { self.collectionTexts($0, f) == expected && self.liveConflictTask($0, f)?["title"] as? String == title && self.liveConflictTask($0, f)?["description"] as? String == f.remoteNotes && ($0["pending"] as? [Any])?.isEmpty == true }
        openCollectionTask(app, f)
        XCTAssertEqual(app.descendants(matching: .any)["taskTitle"].firstMatch.value as? String, title)
        _ = revealCollectionComments(app)
        for text in expected { XCTAssertTrue(app.textNamed(text).exists) }
        retainWindow(app, name: "Mac receives preserved reviewed comments")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8)); liveConflictLaunch(app)
        let restored = try waitLiveConflict(f) { self.collectionTexts($0, f) == expected && ($0["pending"] as? [Any])?.isEmpty == true }
        XCTAssertEqual(liveConflictTask(restored, f), liveConflictTask(settled, f))
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
    }
}


extension TaskfoldMacUITests {
    @MainActor func testWidgetRecordWorkspaceGuardAndMatchingRoutesPreserveWork() throws {
        guard Bundle(for: Self.self).bundleIdentifier == "com.dbakp.taskfold.mac.backupcanceltests.runner" else { throw XCTSkip("Requires isolated backup acceptance workspace") }
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--widget-list-fixture", "-onboardingSeen", "YES"]
        liveConflictLaunch(app); defer { app.terminate() }
        let cache = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.backupcanceltests/Data/Library/Application Support/Taskfold/ui-testing.json")
        func saved() throws -> NSDictionary { try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as! NSDictionary }
        let before = try saved()
        let bundle = try XCTUnwrap(NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.dbakp.taskfold.mac.backupcanceltests" }?.bundleURL)
        func route(_ host: String, _ id: String, _ owner: String) {
            var parts = URLComponents(); parts.scheme = "taskfold"; parts.host = host; parts.path = "/" + id; parts.queryItems = [URLQueryItem(name: "account", value: owner)]
            NSWorkspace.shared.open([parts.url!], withApplicationAt: bundle, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
        }
        let project = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee01", task = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee04"
        for (host, id) in [("project", project), ("label", "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee02"), ("view", "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee03"), ("task", task)] {
            route(host, id, "other-workspace")
            XCTAssertTrue(app.sheets.buttons["OK"].firstMatch.waitForExistence(timeout: 10))
            XCTAssertTrue(app.textNamed("This widget belongs to another workspace or is unavailable. Open a task or list in your current workspace.").exists)
            app.sheets.buttons["OK"].firstMatch.click(); XCTAssertEqual(try saved(), before)
            XCTAssertFalse(app.textFields["taskTitle"].exists)
        }
        route("project", project, "ui-testing")
        let projectShown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "title CONTAINS %@", "Widget Studio"), object: app.windows.firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [projectShown], timeout: 10), .completed)
        route("task", task, "ui-testing")
        XCTAssertTrue(app.textFields["taskTitle"].waitForExistence(timeout: 10)); XCTAssertEqual(app.textFields["taskTitle"].value as? String, "Sketch widget concept")
        XCTAssertEqual(try saved(), before)
        retainWindow(app, name: "Matching widget task opens only its workspace")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
        app.launchArguments = ["--uitesting", "-onboardingSeen", "YES"]; liveConflictLaunch(app)
        XCTAssertEqual(try saved(), before)
    }
}

// Explicit installed-host acceptance only. This driver preserves the normal app
// launch and existing desktop configurations; it never seeds or edits task data.
extension TaskfoldMacUITests {
    @MainActor func testInstalledWidgetHostCloudPhaseReadOnly() throws {
        guard Bundle(for: Self.self).bundleIdentifier == "com.dbakp.taskfold.mac.p0widgethosts.runner" else {
            throw XCTSkip("Dedicated installed widget host runner required")
        }
        continueAfterFailure = false
        let controlURL = URL(fileURLWithPath: "/private/tmp/taskfold-widget-cloud-control.json")
        guard FileManager.default.fileExists(atPath: controlURL.path) else { throw XCTSkip("Explicit private control required") }
        let control = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: controlURL))
        XCTAssertEqual(control["bundleID"], "com.dbakp.taskfold.mac.p0widgethosts")
        let phase = try XCTUnwrap(control["phase"])
        XCTAssertTrue(["first", "second", "local"].contains(phase))
        let accounts = try JSONDecoder().decode([String: [String: String]].self,
            from: Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(control["credentialsPath"]))))
        for key in ["first", "second"] {
            let account = try XCTUnwrap(accounts[key])
            XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(account["userID"])))
            XCTAssertTrue(account["email"]?.hasSuffix("@example.invalid") == true)
        }
        XCTAssertNotEqual(accounts["first"]?["userID"], accounts["second"]?["userID"])
        let directory = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.p0widgethosts/Data/Library/Application Support/Taskfold")
        let baseline = try JSONSerialization.jsonObject(with: Data(contentsOf:
            URL(fileURLWithPath: try XCTUnwrap(control["localBaselinePath"])))) as! NSDictionary
        func localUnchanged() throws {
            let local = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("local.json"))) as! NSDictionary
            XCTAssertEqual(local, baseline, "Normal local workspace must remain exact")
        }
        try localUnchanged()
        let app = XCUIApplication(bundleIdentifier: "com.dbakp.taskfold.mac.p0widgethosts")
        app.launchArguments = []; app.launchEnvironment = [:]
        XCTAssertEqual(app.state, .notRunning, "Start only after prior normal Quit")
        app.launch()
        // Leave the current readable workspace using the real confirmation.
        app.typeKey(",", modifierFlags: .command)
        let settings = app.windows["Account"]
        let accountTab = app.buttons["Account"].firstMatch
        XCTAssertTrue(accountTab.waitForExistence(timeout: 10)); accountTab.click()
        let label = phase == "first" ? "Close Local Workspace…" : "Sign Out…"
        let leave = settings.buttons[label]
        XCTAssertTrue(leave.waitForExistence(timeout: 10))
        let scroll = settings.scrollViews.firstMatch
        for _ in 0..<10 {
            if scroll.frame.contains(leave.frame) { break }
            scroll.scroll(byDeltaX: 0, deltaY: -300)
        }
        XCTAssertTrue(scroll.frame.contains(leave.frame))
        leave.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let confirmation = app.sheets.buttons[phase == "first" ? "Close" : "Sign Out"].firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5)); confirmation.click()
        let close = settings.buttons["_XCUI:CloseWindow"]
        XCTAssertTrue(close.waitForExistence(timeout: 10)); close.click()
        XCTAssertTrue(app.textFields["authEmail"].waitForExistence(timeout: 15))
        if phase == "local" {
            app.buttons["useLocally"].click()
            XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout: 20))
            try localUnchanged()
        } else {
            let account = try XCTUnwrap(accounts[phase])
            let email = app.textFields["authEmail"], secret = app.secureTextFields["authPassword"]
            email.click(); email.typeText(try XCTUnwrap(account["email"]))
            secret.click()
            // Keep credentials out of test typing logs; restore the clipboard.
            let clipboard = NSPasteboard.general
            let saved = (clipboard.pasteboardItems ?? []).map { item in
                item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
            }
            clipboard.clearContents(); clipboard.setString(try XCTUnwrap(account["password"]), forType: .string)
            app.typeKey("v", modifierFlags: .command)
            clipboard.clearContents(); clipboard.writeObjects(saved.map { values in
                let item = NSPasteboardItem(); for (type, data) in values { item.setData(data, forType: type) }; return item
            })
            app.buttons["nativeSignIn"].click()
            XCTAssertTrue(app.outlines.firstMatch.waitForExistence(timeout: 40))
            let server = try JSONSerialization.jsonObject(with: Data(contentsOf:
                URL(fileURLWithPath: try XCTUnwrap(control["baselinePath"])))) as! [String: Any]
            let expected = server[phase] as! [String: Any]
            let tables = expected["tables"] as! [String: Any]
            let expectedIDs = Set((tables["tasks"] as! [[String: Any]]).compactMap { $0["id"] as? String })
            let accountID = try XCTUnwrap(account["userID"])
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard let data = try? Data(contentsOf: directory.appendingPathComponent(accountID + ".json")),
                      let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let savedTables = value["tables"] as? [String: Any],
                      let tasks = savedTables["tasks"] as? [[String: Any]],
                      let pending = value["pending"] as? [Any] else { return false }
                return Set(tasks.compactMap { $0["id"] as? String }) == expectedIDs && pending.isEmpty
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 60), .completed)
            try localUnchanged()
        }
        retainWindow(app, name: "Installed widget host normal workspace phase " + phase)
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        try localUnchanged()
    }
}

extension TaskfoldMacUITests {
    @MainActor func testProjectWorkflowMultiLineTemplateArchiveAndRelaunch() throws {
        guard Bundle(for: Self.self).bundleIdentifier?.contains("workflowtests") == true else { throw XCTSkip("Requires a disposable workflow test app") }
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--workflow-fixture", "--section=inbox"]
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.menuBars.menuBarItems["File"].waitForExistence(timeout: 8)); app.menuCommand("File", "Add Multiple Tasks…")
        let input = app.textViews["multiLineText"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.click(); input.typeText("- Capture Mac workflow idea\n- Review Mac workflow sketch tomorrow p1")
        app.buttons["reviewMultiLine"].click()
        XCTAssertTrue(app.buttons["saveMultiLine"].waitForExistence(timeout: 5)); app.buttons["saveMultiLine"].click()
        app.textNamed("Inbox").firstMatch.click()
        XCTAssertTrue(app.textNamed("Capture Mac workflow idea").waitForExistence(timeout: 8))
        app.menuCommand("Window", "Templates")
        let name = app.textFields["templateName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5)); name.click(); name.typeText("Weekly Mac launch")
        app.buttons["saveWorkflowTemplate"].click()
        let template = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "workflowTemplate-")).firstMatch
        XCTAssertTrue(template.waitForExistence(timeout: 8)); template.click()
        XCTAssertTrue(app.buttons["applyWorkflowTemplate"].waitForExistence(timeout: 5)); app.buttons["applyWorkflowTemplate"].click()
        XCTAssertTrue(NSPredicate(format: "exists == false").evaluate(with: app.buttons["applyWorkflowTemplate"]) || XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["applyWorkflowTemplate"])], timeout: 5) == .completed)
        app.buttons["Done"].firstMatch.click()
        let root = app.descendants(matching: .any)["project-f0742000-1111-4111-8111-000000000001"].firstMatch
        XCTAssertTrue(root.waitForExistence(timeout: 5)); root.rightClick(); app.menuItems["Edit Project…"].click()
        let archived = app.checkBoxes["projectArchived"]
        XCTAssertTrue(archived.waitForExistence(timeout: 5)); archived.click(); app.buttons["saveRecord"].click()
        app.menuCommand("Window", "Archived Projects")
        XCTAssertTrue(app.textNamed("Design studio").waitForExistence(timeout: 5))
        app.buttons["restoreProject-f0742000-1111-4111-8111-000000000001"].click()
        app.buttons["Done"].firstMatch.click()
        app.terminate(); app.launchArguments = ["--uitesting", "--section=inbox"]; app.launch()
        app.textNamed("Inbox").firstMatch.click()
        XCTAssertTrue(app.textNamed("Capture Mac workflow idea").waitForExistence(timeout: 8))
        XCTAssertTrue(app.textNamed("Weekly Mac launch").exists)
    }
}

/// Native controls and durable recovery in the exact, network-isolated Mac host.
final class TeamWorkflowMacUITests: XCTestCase {
    override func setUp() { super.setUp(); continueAfterFailure = false }
    private let bundle = "com.dbakp.taskfold.mac.workflowteststeameditbridge"
    private let definition = "ec240000-0000-4000-8000-000000000061"
    @MainActor private func support() throws -> URL {
        // Resolve the app's reserved container independently of the runner's home.
        let user = try XCTUnwrap(getpwuid(getuid()))
        return URL(fileURLWithPath: String(cString: user.pointee.pw_dir), isDirectory: true)
            .appendingPathComponent("Library/Containers/" + bundle + "/Data/Library/Application Support")
    }
    @MainActor private func cache() throws -> [String:Any] { try JSONSerialization.jsonObject(with: Data(contentsOf: support().appendingPathComponent("Taskfold/ec240000-0000-4000-8000-000000000001.json"))) as! [String:Any] }
    private func rows(_ cache: [String:Any], _ table: String) -> NSArray { ((cache["tables"] as? [String:[[String:Any]]])?[table] ?? []) as NSArray }
    @MainActor private func stateFile() throws -> URL { try support().appendingPathComponent("TaskfoldTeamLibraryNativeFixture-workflowteststeameditbridge/state.json") }
    @MainActor private func state() throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(contentsOf: stateFile())) as! [String: Any] }
    @MainActor private func launch(_ app: XCUIApplication, reset: Bool = true, lost: Bool = false, headings: Bool = false, capabilityOff: Bool = false) throws {
        guard Bundle(for: Self.self).bundleIdentifier == bundle + ".runner" else { throw XCTSkip("Requires the reserved isolated Mac host") }
        app.launchArguments = ["--team-editor-testing", "--team-library-testing", "-appearance", "light"] + (reset ? ["--team-editor-reset"] : []) + (lost ? ["--workflow-run-lose-reply"] : []) + (headings ? ["--team-heading-testing", "--workflow-heading-testing"] : []) + (capabilityOff ? ["--team-heading-capability-off"] : [])
        app.launch(); app.activate()
        XCTAssertTrue(app.buttons["openTeamTemplateLibraryFixture"].waitForExistence(timeout: 15), app.debugDescription)
    }
    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
    }
    @MainActor private func reveal(_ element: XCUIElement, app: XCUIApplication) {
        let form = app.descendants(matching: .scrollView).matching(identifier: "sharedWorkflowForm").firstMatch
        for _ in 0..<12 {
            if element.exists, element.isHittable { return }
            XCTAssertTrue(form.exists, app.debugDescription); form.scroll(byDeltaX: 0, deltaY: -250)
        }
        XCTFail("Workflow control could not be reached: " + app.debugDescription)
    }
    @MainActor private func choose(_ id: String, title: String, app: XCUIApplication) {
        let picker = app.popUpButtons[id]; XCTAssertTrue(picker.waitForExistence(timeout: 12), app.debugDescription); picker.click()
        let item = app.menuItems[title].firstMatch; XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription); item.click()
    }
    @MainActor private func review(_ app: XCUIApplication, personal: Bool = false, available: Bool = true) {
        if personal {
            app.buttons["openPrivateWorkflowRunFixture"].click()
            let run = app.buttons["runPrivateTemplateShared"]; XCTAssertTrue(run.waitForExistence(timeout: 10)); run.click()
        } else {
            app.buttons["openTeamTemplateLibraryFixture"].click()
            let item = app.buttons["teamTemplate-" + definition]; XCTAssertTrue(item.waitForExistence(timeout: 12)); item.click()
            let run = app.buttons["runTeamTemplate"]; XCTAssertTrue(run.waitForExistence(timeout: 10)); run.click()
        }
        choose("sharedWorkflowTeam", title: "Widget Studio", app: app)
        choose("sharedWorkflowProject", title: "Design board", app: app)
        let preview = app.buttons["reviewSharedWorkflow"]; reveal(preview, app: app); preview.click()
        if !available { return }
        let create = app.buttons["createSharedWorkflow"]; reveal(create, app: app); XCTAssertTrue(create.exists); XCTAssertFalse(create.isEnabled)
    }
    @MainActor private func create(_ app: XCUIApplication) {
        let acknowledge = app.switches["acknowledgeSharedWorkflow"]; reveal(acknowledge, app: app); acknowledge.click()
        let create = app.buttons["createSharedWorkflow"]; reveal(create, app: app); XCTAssertTrue(create.isEnabled); create.click()
    }
    @MainActor func testReviewAndBackCreateNothing() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app); review(app)
        shot(app, "mac-shared-workflow-review")
        let back = app.buttons["backSharedWorkflow"]; reveal(back, app: app); back.click()
        XCTAssertTrue(app.buttons["reviewSharedWorkflow"].waitForExistence(timeout: 5))
        let value = try state(); XCTAssertEqual(value["workflowCalls"] as? Int, 0); XCTAssertTrue((value["workflowRequests"] as? [String: Any])?.isEmpty == true)
    }
    @MainActor func testChangedSourceRefusesBeforeSend() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app); review(app)
        var value = try state(), items = try XCTUnwrap(value["items"] as? [[String: Any]])
        let index = try XCTUnwrap(items.firstIndex { $0["id"] as? String == definition })
        var document = try XCTUnwrap(items[index]["document"] as? [String: Any]), tasks = try XCTUnwrap((items[index]["document"] as? [String: Any])?["tasks"] as? [[String: Any]])
        tasks[0]["title"] = "Changed shared review"; document["tasks"] = tasks
        items[index]["document"] = document; items[index]["revision"] = (items[index]["revision"] as? Int ?? 0) + 1
        value["items"] = items; value["revision"] = (value["revision"] as? Int ?? 0) + 1
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]).write(to: stateFile(), options: .atomic)
        create(app); XCTAssertTrue(app.staticTexts["sharedWorkflowMessage"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(try state()["workflowCalls"] as? Int, 0); shot(app, "mac-shared-workflow-source-changed")
    }
    @MainActor func testPrivateTemplateCreatesInSharedProject() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app); review(app, personal: true); create(app)
        XCTAssertTrue(app.staticTexts["sharedWorkflowSuccess"].waitForExistence(timeout: 12), app.debugDescription)
        let requests = try XCTUnwrap(state()["workflowRequests"] as? [String: [String: Any]]); XCTAssertEqual(requests.count, 1)
        let body = try XCTUnwrap(requests.values.first?["_body"] as? [String: Any]); XCTAssertEqual((body["source"] as? [String: Any])?["kind"] as? String, "personal")
        shot(app, "mac-private-template-shared-workflow")
    }
    @MainActor func testLostReplyRelaunchAndExactRecovery() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app, lost: true); review(app); create(app)
        XCTAssertTrue(app.staticTexts["sharedWorkflowRecoveryMessage"].waitForExistence(timeout: 12), app.debugDescription)
        let original = try XCTUnwrap(state()["workflowRequests"] as? NSDictionary); XCTAssertEqual(original.count, 1); shot(app, "mac-shared-workflow-saved")
        app.terminate(); try launch(app, reset: false)
        app.buttons["openWorkflowRecoveryFixture"].click()
        let entry = app.buttons["savedTeamWorkflowRequest"]; XCTAssertTrue(entry.waitForExistence(timeout: 12)); entry.click()
        let retry = app.buttons["retrySharedWorkflow"]; XCTAssertTrue(retry.waitForExistence(timeout: 10)); retry.click()
        let confirm = app.buttons.matching(identifier: "confirmSharedWorkflowRetry").firstMatch; XCTAssertTrue(confirm.waitForExistence(timeout: 5)); confirm.click()
        XCTAssertTrue(app.staticTexts["sharedWorkflowSuccess"].waitForExistence(timeout: 12), app.debugDescription)
        let result = try state(); XCTAssertEqual(result["workflowRequests"] as? NSDictionary, original); XCTAssertEqual((result["workflowReceipts"] as? [String: Any])?.count, 1); XCTAssertEqual(result["workflowCalls"] as? Int, 2)
        shot(app, "mac-shared-workflow-original-confirmed")
    }
}

/// Recovery acceptance in the reserved, signed Mac host only.
final class TeamCompletionRecoveryMacUITests: XCTestCase {
    private let bundle = "com.dbakp.taskfold.mac.workflowteststeameditbridge"
    override func setUp() { super.setUp(); continueAfterFailure = false }
    private func support() throws -> URL {
        // Foundation resolves the current user's home to the runner's sandbox.
        // The passwd record locates the separate, reserved app container instead.
        let user = try XCTUnwrap(getpwuid(getuid()))
        let home = URL(fileURLWithPath: String(cString: user.pointee.pw_dir), isDirectory: true)
        return home.appendingPathComponent("Library/Containers/" + bundle + "/Data/Library/Application Support")
    }
    private func saved() throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: support().appendingPathComponent("Taskfold/ec240000-0000-4000-8000-000000000001.json"))) as! [String: Any]
    }
    private func pending(_ value: [String: Any]) -> [[String: Any]] { value["pending"] as? [[String: Any]] ?? [] }
    private func canonical(_ value: [String: Any]) -> NSDictionary {
        var result = value
        if var cache = result["teamWorkspace"] as? [String: Any] {
            for key in ["knownTasks", "quarantined"] { if let ids = cache[key] as? [String] { cache[key] = ids.sorted() } }; result["teamWorkspace"] = cache
        }
        return result as NSDictionary
    }
    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let capture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); capture.name = name; capture.lifetime = .keepAlways; add(capture)
    }
    private func attach(_ value: Any, _ name: String) throws {
        let proof = XCTAttachment(data: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), uniformTypeIdentifier: "public.json"); proof.name = name; proof.lifetime = .keepAlways; add(proof)
    }
    /// XCTest starts the process; Launch Services supplies the user-open event
    /// that Finder/Dock normally send. Never create a second app instance.
    @MainActor private func open(_ app: XCUIApplication) throws {
        app.launch()
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        XCTAssertEqual(instances.count, 1)
        let url = try XCTUnwrap(instances.first?.bundleURL)
        let opened = expectation(description: "Open the reserved Mac workspace")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            XCTAssertNil(error); opened.fulfill()
        }
        wait(for: [opened], timeout: 10)
        app.activate()
    }
    @MainActor private func launch(_ app: XCUIApplication, mode: String, single: Bool, refresh: Bool = false, recorded: Bool = true, storage: String? = nil, race: String? = nil, dependent: Bool = true, recordedDraft: Bool = false, mentions: Bool = false, preferences: Bool = false, cancelling: Bool = false, cancellationRace: Bool = false, capturedMentions: Bool = false, connectedProvisional: Bool = false) throws {
        guard Bundle(for: Self.self).bundleIdentifier == bundle + ".runner" else { throw XCTSkip("Reserved isolated Mac host required") }
        app.launchArguments = ["--team-editor-testing", "--team-editor-reset", "--team-batch-testing", "--team-batch-recovery-testing", "--team-batch-recovery-recorded", "--team-batch-recovery-" + mode, "-appearance", "light"]
        if !recorded { app.launchArguments.removeAll { $0 == "--team-batch-recovery-recorded" } }
        if let storage { app.launchArguments.append("--team-recovery-storage=" + storage) }
        if recordedDraft { app.launchArguments.append("--team-recorded-draft-testing") }
        if mentions { app.launchArguments.append("--team-recorded-mention-testing") }
        if capturedMentions { app.launchArguments.append("--team-captured-mention-testing") }
        if connectedProvisional { app.launchArguments += ["--team-connected-provisional-testing", "--team-batch-recovery-recurring"] }
        if preferences { app.launchArguments.append("--team-recorded-order-testing") }
        if cancelling { app.launchArguments.append("--team-cancelled-draft-testing") }
        if cancellationRace { app.launchArguments.append("--team-cancelled-draft-recorded-race") }
        if let race { app.launchArguments.append("--team-recovery-race=" + race) }
        if single { app.launchArguments.append("--team-single-recovery-testing") }
        if refresh { app.launchArguments.append("--team-single-recovery-refresh") }
        else if dependent { app.launchArguments.append("--team-batch-recovery-dependent") }
        try open(app)
        XCTAssertTrue(app.buttons["openMacCompletionRecovery"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(app.windows.count, 1)
    }
    @MainActor private func cold(_ mode: String, single: Bool) throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app, mode: mode, single: single)
        app.buttons["openMacCompletionRecovery"].click()
        let confirm = app.buttons[single ? "continueTeamCompletionReview" : "continueTeamBatchRecovery"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 12), app.debugDescription)
        let before = try saved(), tail = Array(pending(before).dropFirst())
        XCTAssertFalse(tail.isEmpty)
        app.buttons[single ? "Later" : "laterTeamBatchRecovery"].click()
        XCTAssertTrue(app.buttons["openMacCompletionRecovery"].waitForExistence(timeout: 8))
        app.terminate(); app.launchArguments.removeAll { $0 == "--team-editor-reset" }; app.launchArguments.append("--team-batch-recovery-blocked-sync"); try open(app)
        let reviewAppeared = confirm.waitForExistence(timeout: 15)
        if !reviewAppeared {
            try attach(try saved(), "Mac cold discovery failed snapshot")
            if let data = try? Data(contentsOf: support().appendingPathComponent("taskfold-cold-discovery-diagnostic.json")), let diagnostic = try? JSONSerialization.jsonObject(with: data) { try attach(diagnostic, "Mac cold discovery diagnostic") }
            let traceURL = try support().appendingPathComponent("taskfold-cold-discovery-trace.json")
            if let data = try? Data(contentsOf: traceURL), let trace = try? JSONSerialization.jsonObject(with: data) { try attach(trace, "Mac cold discovery failed trace") }
        }
        XCTAssertTrue(reviewAppeared, app.debugDescription)
        let discovered = try saved()
        XCTAssertEqual(pending(discovered) as NSArray, pending(before) as NSArray)
        XCTAssertEqual(discovered["tables"] as? NSDictionary, before["tables"] as? NSDictionary)
        let trace = try JSONSerialization.jsonObject(with: Data(contentsOf: support().appendingPathComponent("taskfold-cold-discovery-trace.json"))) as! [[String: String]]
        XCTAssertEqual(trace, [["method": "POST", "path": "/rest/v1/rpc/taskfold_workspace_boundary"], ["method": "POST", "path": "/rest/v1/rpc/taskfold_review_team_completion" + (single ? "" : "_batch")]])
        try attach(trace, "Mac recovery read trace " + (single ? "single " : "group ") + mode)
        shot(app, "Mac recorded recovery " + (single ? "single " : "group ") + mode)
        XCTAssertTrue(confirm.isEnabled); confirm.click()
        XCTAssertTrue(app.buttons["openMacCompletionRecovery"].waitForExistence(timeout: 12))
        let after = try saved()
        XCTAssertEqual(pending(after) as NSArray, tail as NSArray)
        XCTAssertEqual(after["tables"] as? NSDictionary, before["tables"] as? NSDictionary)
        let cache = try XCTUnwrap(after["teamWorkspace"] as? [String: Any]), boundary = try XCTUnwrap(cache["boundary"] as? [String: Any]), raw = try XCTUnwrap(boundary["raw"] as? [String: Any])
        XCTAssertEqual((raw["projects"] as? [[String: Any]])?.first?["can_send_tasks"] as? Bool, false)
        XCTAssertEqual((raw["projects"] as? [[String: Any]])?.first?["archived"] as? Bool, mode == "archived")
        XCTAssertEqual(raw["setup_paused"] as? Bool, mode == "paused")
        XCTAssertEqual(app.windows.count, 1)
        app.terminate(); app.launchArguments.removeAll { $0 == "--team-batch-recovery-blocked-sync" }; try open(app)
        XCTAssertTrue(app.buttons["openMacCompletionRecovery"].waitForExistence(timeout: 12))
        let restarted = try saved(); XCTAssertEqual(canonical(after), canonical(restarted)); XCTAssertEqual(app.windows.count, 1)
        try attach(after, "Mac recovery after acceptance " + (single ? "single " : "group ") + mode)
        try attach(restarted, "Mac recovery after relaunch " + (single ? "single " : "group ") + mode)
    }
    @MainActor func testRecordedSingleViewerColdRecovery() throws { try cold("viewer", single: true) }
    @MainActor func testRecordedSingleArchiveColdRecovery() throws { try cold("archived", single: true) }
    @MainActor func testRecordedSinglePauseColdRecovery() throws { try cold("paused", single: true) }
    @MainActor func testRecordedGroupViewerColdRecovery() throws { try cold("viewer", single: false) }
    @MainActor func testRecordedGroupArchiveColdRecovery() throws { try cold("archived", single: false) }
    @MainActor func testRecordedGroupPauseColdRecovery() throws { try cold("paused", single: false) }
    @MainActor func testRecordedSingleRefreshShowsCurrentObservation() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app, mode: "viewer", single: true, refresh: true)
        app.buttons["openMacCompletionRecovery"].click()
        let initial = app.textNamed("Initial synced instructions"); XCTAssertTrue(initial.waitForExistence(timeout: 12), app.debugDescription)
        let before = try saved(); app.buttons["refreshTeamCompletionReview"].click()
        XCTAssertTrue(app.textNamed("Updated synced instructions").waitForExistence(timeout: 10)); XCTAssertFalse(initial.exists)
        XCTAssertEqual(canonical(try saved()), canonical(before))
        shot(app, "Mac completion refresh current observation")
        let confirm = app.buttons["continueTeamCompletionReview"]; XCTAssertTrue(confirm.isEnabled); confirm.click()
        XCTAssertTrue(app.buttons["openMacCompletionRecovery"].waitForExistence(timeout: 10))
        let after = try saved(); XCTAssertTrue(pending(after).isEmpty)
        XCTAssertTrue(((after["tables"] as? [String: Any])?["tasks"] as? [[String: Any]])?.contains { $0["description"] as? String == "Updated synced instructions" } == true)
        try attach(after, "Mac refreshed recovery saved state"); XCTAssertEqual(app.windows.count, 1)
    }
}


extension TeamCompletionRecoveryMacUITests {
    @MainActor private func storageRecovery(_ fault: String) throws {
        let app = XCUIApplication(); defer { app.terminate() }
        try launch(app, mode: "viewer", single: false, recorded: fault == "cache", storage: fault)
        app.buttons["openMacCompletionRecovery"].click()
        XCTAssertTrue(app.buttons[fault == "cache" ? "continueTeamBatchRecovery" : "cancelTeamBatchRecovery"].waitForExistence(timeout: 12))
        let fm = FileManager.default, support = try support()
        let cacheFile = support.appendingPathComponent("Taskfold/ec240000-0000-4000-8000-000000000001.json")
        // These deterministic paths belong only to the reserved synthetic account/origin.
        let vault = cacheFile.deletingLastPathComponent().appendingPathComponent("Backups/d2be2d54-84e6-8f3d-8850-546d0835535a")
        let selections = vault.appendingPathComponent("Team drafts/1d019528-c5bc-8e72-8e2a-1305600e9a82/Selections")
        defer {
            app.terminate()
            app.launchArguments = ["--team-editor-testing", "--team-recovery-storage-cleanup"]
            do { try open(app); XCTAssertFalse(fm.fileExists(atPath: support.appendingPathComponent("taskfold-storage-proof-journal.json").path)) }
            catch { XCTFail("Could not restore reserved storage fixture: \(error)") }
            app.terminate()
        }
        let before = try saved(), expected = pending(before), nonce = try XCTUnwrap(expected.first?["id"] as? String).lowercased()
        let ledger = support.appendingPathComponent("taskfold-group-review-peer.json")
        func cancellationLedger() throws -> [String: Any] {
            guard fm.fileExists(atPath: ledger.path) else { return [:] }
            return try JSONSerialization.jsonObject(with: Data(contentsOf: ledger)) as! [String: Any]
        }
        XCTAssertNil(try cancellationLedger()[nonce])
        app.buttons["blockNativeRecoveryStorage"].click()
        XCTAssertTrue(app.textNamed("Storage blocked").waitForExistence(timeout: 8), app.debugDescription)
        let button = app.buttons[fault == "cache" ? "continueTeamBatchRecovery" : "cancelTeamBatchRecovery"]
        button.click()
        let error = app.descendants(matching: .any)["teamBatchRecoveryError"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.textNamed("Taskfold couldn’t finish saving this review. Your queued work is unchanged. Check storage access and try again.").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(button.isEnabled, "The exact review remains retryable after storage failure")
        XCTAssertNil(try cancellationLedger()[nonce], "No cancellation can precede the required durable safety copies")
        let durableURL = fault == "cache" ? cacheFile.appendingPathExtension("storage-proof-held") : cacheFile
        let durable = try JSONSerialization.jsonObject(with: Data(contentsOf: durableURL)) as! NSDictionary
        XCTAssertEqual(durable, before as NSDictionary)
        if fault == "backup" {
            let files = try fm.contentsOfDirectory(at: selections, includingPropertiesForKeys: nil).filter { $0.pathExtension == "taskfoldselection" }
            XCTAssertEqual(files.count, 1, "Draft persists even if the following workspace backup fails")
        }
        shot(app, "Storage failure keeps reviewed work " + fault)
        app.buttons["repairNativeRecoveryStorage"].click()
        XCTAssertTrue(app.textNamed("Storage available").waitForExistence(timeout: 8))
        button.click()
        XCTAssertTrue(app.buttons["openMacCompletionRecovery"].waitForExistence(timeout: 20), app.debugDescription)
        let after = try saved()
        if fault == "cache" {
            XCTAssertEqual(pending(after) as NSArray, Array(expected.dropFirst()) as NSArray)
            XCTAssertEqual(after["tables"] as? NSDictionary, before["tables"] as? NSDictionary)
        } else {
            XCTAssertTrue(pending(after).isEmpty); XCTAssertNotNil(try cancellationLedger()[nonce])
            let files = try fm.contentsOfDirectory(at: selections, includingPropertiesForKeys: nil).filter { $0.pathExtension == "taskfoldselection" }
            XCTAssertEqual(files.count, 1, "Retry reuses the verified permanent draft")
            XCTAssertFalse(String(decoding: try Data(contentsOf: XCTUnwrap(files.first)), as: UTF8.self).contains("Keep these later workshop instructions"))
        }
        app.terminate(); app.launchArguments.removeAll { $0 == "--team-editor-reset" }; try open(app)
        XCTAssertTrue(app.buttons["openMacCompletionRecovery"].waitForExistence(timeout: 15))
        func canonical(_ value: [String: Any]) -> NSDictionary {
            var result = value
            if var access = result["teamWorkspace"] as? [String: Any] {
                for key in ["knownTasks", "quarantined"] { if let ids = access[key] as? [String] { access[key] = ids.sorted() } }; result["teamWorkspace"] = access
            }
            return result as NSDictionary
        }
        let restarted = try saved(); XCTAssertEqual(canonical(after), canonical(restarted))
        for (phase, value) in [("before", before), ("failed durable", durable as! [String: Any]), ("after retry", after), ("after relaunch", restarted)] {
            let proof = XCTAttachment(data: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), uniformTypeIdentifier: "public.json"); proof.name = "Storage " + fault + " " + phase; proof.lifetime = .keepAlways; add(proof)
        }
        if fault != "cache" {
            app.buttons["openMacSavedDrafts"].click()
            let draft = app.buttons["savedTeamSelectionDraft"].firstMatch; XCTAssertTrue(draft.waitForExistence(timeout: 12)); draft.click()
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Keep these later workshop instructions", "Keep these later workshop instructions")).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            shot(app, "Storage repaired permanent draft " + fault)
        }
    }
    @MainActor func testRecordedRecoveryWorkspaceWriteFailureRetainsExactQueueAndRetry() throws { try storageRecovery("cache") }
    @MainActor func testCancelledRecoveryDraftWriteFailureKeepsActionBeforeSafeRetry() throws { try storageRecovery("draft") }
    @MainActor func testCancelledRecoveryBackupIndexFailureKeepsSavedDraftBeforeSafeRetry() throws { try storageRecovery("backup") }
}


extension TeamCompletionRecoveryMacUITests {
    @MainActor private func delayedRecovery(_ mode: String) throws {
        let app = XCUIApplication(); defer { app.terminate() }
        try launch(app, mode: "editor", single: mode.hasPrefix("single"), recorded: !mode.contains("cancel"), race: mode)
        if mode.hasPrefix("single-cancel") {
            app.terminate(); app.launchArguments.removeAll { $0 == "--team-batch-recovery-dependent" }; try open(app)
        }
        app.buttons["openMacCompletionRecovery"].click()
        let later = app.buttons[mode.hasPrefix("single") ? "Later" : "laterTeamBatchRecovery"]
        XCTAssertTrue(later.waitForExistence(timeout: 12)); later.click()
        app.buttons["runTeamRecoveryRace"].click()

        let finished = app.staticTexts["Passed " + mode]
        let didFinish = finished.waitForExistence(timeout: 30)
        if !didFinish, let data = try? Data(contentsOf: support().appendingPathComponent("taskfold-completion-race-proof.json")) {
            let failure = XCTAttachment(data: data, uniformTypeIdentifier: "public.json"); failure.name = "Delayed recovery failure " + mode; failure.lifetime = .keepAlways; add(failure)
        }
        XCTAssertTrue(didFinish, app.debugDescription)
        let file = try support().appendingPathComponent("taskfold-completion-race-proof.json")
        let data = try Data(contentsOf: file), proof = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(proof["status"] as? String, "passed"); XCTAssertEqual(proof["mode"] as? String, mode)
        let checks = try XCTUnwrap(proof["checks"] as? [String: Bool]); XCTAssertGreaterThanOrEqual(checks.count, 6); XCTAssertTrue(checks.values.allSatisfy { $0 })
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json"); attachment.name = "Delayed recovery proof " + mode; attachment.lifetime = .keepAlways; add(attachment)
        shot(app, "Delayed recovery checked context " + mode)
        app.terminate(); app.launchArguments.removeAll { $0 == "--team-editor-reset" }; try open(app)
        XCTAssertTrue(app.buttons["openMacCompletionRecovery"].waitForExistence(timeout: 15))
        func canonical(_ value: [String: Any]) -> NSDictionary {
            var value = value
            if var cache = value["teamWorkspace"] as? [String: Any] {
                for key in ["knownTasks", "quarantined"] { if let ids = cache[key] as? [String] { cache[key] = ids.sorted() } }; value["teamWorkspace"] = cache
            }
            return value as NSDictionary
        }
        let current = try saved()
        XCTAssertEqual(canonical(current), canonical(try XCTUnwrap(proof["restored"] as? [String: Any])))
        let restarted = XCTAttachment(data: try JSONSerialization.data(withJSONObject: current, options: [.sortedKeys]), uniformTypeIdentifier: "public.json"); restarted.name = "Delayed recovery after relaunch " + mode; restarted.lifetime = .keepAlways; add(restarted)
    }
    @MainActor func testGroupRefreshRefusesResponseAfterAccessDowngrade() throws { try delayedRecovery("refresh-access") }
    @MainActor func testGroupRefreshKeepsCurrentMessageAfterDelayedErrorAndAccessChange() throws { try delayedRecovery("refresh-access-error") }
    @MainActor func testSingleRefreshKeepsCurrentMessageAfterDelayedErrorAndAccessChange() throws { try delayedRecovery("single-refresh-access-error") }
    @MainActor func testGroupCancellationReplyCannotAffectSwitchedAccount() throws { try delayedRecovery("cancel-account") }
    @MainActor func testSingleCancellationReplyCannotAffectSwitchedAccount() throws { try delayedRecovery("single-cancel-account") }
    @MainActor func testGroupRefreshRefusesOldSessionAfterAccountSwitchAndReturn() throws { try delayedRecovery("refresh-account-return") }
    @MainActor func testGroupRefreshKeepsEditsMadeWhileResponseIsHeld() throws { try delayedRecovery("refresh-edit") }
}


extension TeamCompletionRecoveryMacUITests {
    @MainActor func testGroupRefreshKeepsCurrentMessageAfterDelayedErrorAndNewEdit() throws { try delayedRecovery("refresh-edit-error") }
    @MainActor func testSingleRefreshKeepsCurrentMessageAfterDelayedErrorAndNewEdit() throws { try delayedRecovery("single-refresh-edit-error") }
}


extension TeamCompletionRecoveryMacUITests {
    @MainActor func testGroupRefreshAcceptsDelayedResponseWhenContextIsUnchanged() throws { try delayedRecovery("refresh-current") }
}


extension TeamCompletionRecoveryMacUITests {
    @MainActor func testCurrentRefreshFailureStillReachesItsOwnPresentation() throws { try delayedRecovery("refresh-current-error") }
    @MainActor func testRefreshRefusesCredentialRenewalBeforeWorkspaceReload() throws { try delayedRecovery("refresh-session") }
}


extension TeamCompletionRecoveryMacUITests {
    @MainActor func testGroupCancellationErrorCannotReplaceMessageAfterAccessChange() throws { try delayedRecovery("cancel-access-error") }
    @MainActor func testSingleCancellationErrorKeepsNewEditsAndTheirCurrentMessage() throws { try delayedRecovery("single-cancel-edit-error") }
}


extension TeamCompletionRecoveryMacUITests {
    /// Exercise real filesystem failures through the individual review's alert,
    /// including a remote cancellation that outlives a failed local save.
    @MainActor private func singleStorageRecovery(_ scenario: String) throws {
        let app = XCUIApplication(); defer { app.terminate() }
        let recorded = scenario == "recorded-cache", fault = scenario == "cancel-backup" ? "backup" : "cache"
        try launch(app, mode: "viewer", single: true, recorded: recorded, storage: fault, dependent: recorded)
        app.buttons["openMacCompletionRecovery"].click()
        XCTAssertTrue(app.buttons[recorded ? "continueTeamCompletionReview" : "cancelSavedTeamCompletion"].waitForExistence(timeout: 12))
        let fm = FileManager.default, support = try support()
        let cacheFile = support.appendingPathComponent("Taskfold/ec240000-0000-4000-8000-000000000001.json")
        let vault = cacheFile.deletingLastPathComponent().appendingPathComponent("Backups/d2be2d54-84e6-8f3d-8850-546d0835535a")
        defer {
            app.terminate(); app.launchArguments = ["--team-editor-testing", "--team-recovery-storage-cleanup"]
            do { try open(app); XCTAssertFalse(fm.fileExists(atPath: support.appendingPathComponent("taskfold-storage-proof-journal.json").path)) }
            catch { XCTFail("Could not restore reserved individual storage fixture: \(error)") }
            app.terminate()
        }
        let before = try saved(), bytes = try Data(contentsOf: cacheFile), expected = pending(before)
        let head = try XCTUnwrap(expected.first), nonce = try XCTUnwrap(head["id"] as? String).lowercased()
        let command = try XCTUnwrap(head["teamCompletion"] as? [String: Any]), source = try XCTUnwrap(command["source"] as? [String: Any])
        XCTAssertEqual(expected.count, recorded ? 2 : 1); XCTAssertNil(head["teamTaskBatch"])
        let ledgerURL = support.appendingPathComponent("taskfold-group-review-peer.json")
        func ledger() throws -> [String: Any] {
            guard fm.fileExists(atPath: ledgerURL.path) else { return [:] }
            return try JSONSerialization.jsonObject(with: Data(contentsOf: ledgerURL)) as! [String: Any]
        }
        XCTAssertNil(try ledger()[nonce])
        app.buttons["blockNativeRecoveryStorage"].click()
        XCTAssertTrue(app.textNamed("Storage blocked").waitForExistence(timeout: 8), app.debugDescription)
        let button = app.buttons[recorded ? "continueTeamCompletionReview" : "cancelSavedTeamCompletion"]
        XCTAssertTrue(button.isEnabled); button.click()
        let message = "Taskfold couldn’t finish saving this review. Your queued work is unchanged. Check storage access and try again."
        let warning = app.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", message, message)).firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 15), app.debugDescription)
        shot(app, "Individual storage alert " + scenario)
        let failedLedger = try ledger()
        if scenario == "cancel-cache" { XCTAssertNotNil(failedLedger[nonce], "Remote cancellation is durable even though local cache write failed") }
        else { XCTAssertNil(failedLedger[nonce], "Required safety copy must precede cancellation") }
        let durableURL = fault == "cache" ? cacheFile.appendingPathExtension("storage-proof-held") : cacheFile
        let failedBytes = try Data(contentsOf: durableURL)
        XCTAssertEqual(failedBytes, bytes, "Failure cannot rewrite even the durable workspace bytes")
        let failed = try JSONSerialization.jsonObject(with: failedBytes) as! [String: Any]
        XCTAssertEqual(canonicalSingleStorage(failed), canonicalSingleStorage(before))
        let ok = app.windows.buttons["OK"].firstMatch; XCTAssertTrue(ok.waitForExistence(timeout: 5)); ok.click()
        app.buttons["repairNativeRecoveryStorage"].click()
        XCTAssertTrue(app.textNamed("Storage available").waitForExistence(timeout: 8))
        var reopened: [String: Any]?
        if scenario == "cancel-cache" {
            app.terminate(); app.launchArguments.removeAll { $0 == "--team-editor-reset" }; try open(app)
            let review = app.buttons["openMacCompletionRecovery"]; XCTAssertTrue(review.waitForExistence(timeout: 15)); review.click()
            XCTAssertTrue(button.waitForExistence(timeout: 12)); reopened = try saved()
            XCTAssertEqual(canonicalSingleStorage(try XCTUnwrap(reopened)), canonicalSingleStorage(before))
            XCTAssertEqual(try ledger() as NSDictionary, failedLedger as NSDictionary, "Reading cancelled status cannot replace the frozen cancellation")
        }
        XCTAssertTrue(button.isEnabled, "The same individual review remains retryable"); button.click()
        XCTAssertTrue(app.buttons["openMacCompletionRecovery"].waitForExistence(timeout: 20), app.debugDescription)
        let after = try saved()
        if recorded {
            XCTAssertEqual(pending(after) as NSArray, Array(expected.dropFirst()) as NSArray)
            XCTAssertEqual(after["tables"] as? NSDictionary, before["tables"] as? NSDictionary)
            XCTAssertNil(try ledger()[nonce])
        } else {
            XCTAssertTrue(pending(after).isEmpty); XCTAssertNotNil(try ledger()[nonce])
            let afterRows = try XCTUnwrap((after["tables"] as? [String: Any])?["tasks"] as? [[String: Any]])
            XCTAssertEqual(try XCTUnwrap(afterRows.first { $0["id"] as? String == source["id"] as? String }) as NSDictionary, source as NSDictionary)
            let oldRows = try XCTUnwrap((before["tables"] as? [String: Any])?["tasks"] as? [[String: Any]])
            XCTAssertEqual(afterRows.filter { $0["id"] as? String != source["id"] as? String } as NSArray, oldRows.filter { $0["id"] as? String != source["id"] as? String } as NSArray)
            if scenario == "cancel-cache" { XCTAssertEqual(try ledger() as NSDictionary, failedLedger as NSDictionary) }
        }
        let metadata = try XCTUnwrap(after["teamWorkspace"] as? [String: Any]), boundary = try XCTUnwrap(metadata["boundary"] as? [String: Any]), raw = try XCTUnwrap(boundary["raw"] as? [String: Any])
        XCTAssertEqual((raw["projects"] as? [[String: Any]])?.first?["can_send_tasks"] as? Bool, false)
        app.terminate(); app.launchArguments.removeAll { $0 == "--team-editor-reset" }; try open(app)
        XCTAssertTrue(app.buttons["openMacCompletionRecovery"].waitForExistence(timeout: 15))
        let restarted = try saved(); XCTAssertEqual(canonicalSingleStorage(after), canonicalSingleStorage(restarted))
        var phases: [(String, [String: Any])] = [("before", before), ("failed durable", failed), ("after retry", after), ("after relaunch", restarted), ("cancellation ledger after failure", failedLedger), ("cancellation ledger after retry", try ledger())]
        if let reopened { phases.append(("reopened after failure", reopened)) }
        for (phase, value) in phases {
            let proof = XCTAttachment(data: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), uniformTypeIdentifier: "public.json")
            proof.name = "Individual storage " + scenario + " " + phase; proof.lifetime = .keepAlways; add(proof)
        }
        shot(app, "Individual storage repaired " + scenario)
    }
    private func canonicalSingleStorage(_ value: [String: Any]) -> NSDictionary {
        var value = value
        if var access = value["teamWorkspace"] as? [String: Any] {
            for key in ["knownTasks", "quarantined"] { if let ids = access[key] as? [String] { access[key] = ids.sorted() } }; value["teamWorkspace"] = access
        }
        return value as NSDictionary
    }
    @MainActor func testIndividualRecordedCacheFailureKeepsAuthoredTailAndRetry() throws { try singleStorageRecovery("recorded-cache") }
    @MainActor func testIndividualCancellationBackupFailureCannotSendBeforeRetry() throws { try singleStorageRecovery("cancel-backup") }
    @MainActor func testIndividualCancellationCacheFailureRecoversReceiptAfterRelaunch() throws { try singleStorageRecovery("cancel-cache") }
}


extension TeamCompletionRecoveryMacUITests {
    @MainActor private func recordedDraftRecovery(_ scenario: String, mentions: Bool = false, preferences: Bool = false, capturedMentions: Bool = false) throws {
        let app = XCUIApplication(); defer { app.terminate() }
        let single = scenario == "single", fault = scenario == "vault" ? "draft" : "cache"
        try launch(app, mode: "viewer", single: single, recorded: true, storage: fault, recordedDraft: true, mentions: mentions, preferences: preferences, capturedMentions: capturedMentions)
        app.buttons["openMacCompletionRecovery"].click()
        let fm = FileManager.default, support = try support()
        let cacheFile = support.appendingPathComponent("Taskfold/ec240000-0000-4000-8000-000000000001.json")
        let vault = cacheFile.deletingLastPathComponent().appendingPathComponent("Backups/d2be2d54-84e6-8f3d-8850-546d0835535a")
        let archive = vault.appendingPathComponent("Team drafts/1d019528-c5bc-8e72-8e2a-1305600e9a82/Recorded recovery")
        addTeardownBlock {
            await MainActor.run {
                let fm = FileManager.default
                app.terminate(); app.launchArguments = ["--team-editor-testing", "--team-recovery-storage-cleanup"]
                do { try self.open(app); XCTAssertFalse(fm.fileExists(atPath: support.appendingPathComponent("taskfold-storage-proof-journal.json").path)) }
                catch { XCTFail("Could not restore recorded draft fixture: \(error)") }
                app.terminate()
            }
        }
        let later = app.buttons[single ? "Later" : "laterTeamBatchRecovery"]
        XCTAssertTrue(later.waitForExistence(timeout: 10)); later.click()
        let admission = app.buttons["checkRecordedDraftAdmission"]; XCTAssertTrue(admission.waitForExistence(timeout: 10)); admission.click()
        XCTAssertTrue(app.textNamed("Saved draft context protected").waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["openMacCompletionRecovery"].click()
        let before = try saved(), bytes = try Data(contentsOf: cacheFile), queue = pending(before)
        XCTAssertEqual(queue.count, preferences ? 6 : 2); XCTAssertEqual(queue[0]["teamCompletion"] != nil, single)
        let keep = app.buttons["preserveRecordedCompletionDraft"]
        XCTAssertTrue(keep.waitForExistence(timeout: 15), app.debugDescription)

        XCTAssertTrue(keep.isEnabled); shot(app, "Recorded draft review " + scenario)
        app.buttons["blockNativeRecoveryStorage"].click(); XCTAssertTrue(app.textNamed("Storage blocked").waitForExistence(timeout: 8))
        if scenario == "single" || scenario == "group" {
            app.buttons["repairNativeRecoveryStorage"].click(); XCTAssertTrue(app.textNamed("Storage available").waitForExistence(timeout: 8))
        }

        keep.click()
        if scenario == "cache" || scenario == "vault" {
            let warning = app.descendants(matching: .any)["teamBatchRecoveryError"].firstMatch
            XCTAssertTrue(warning.waitForExistence(timeout: 15), app.debugDescription)
            let durable = try Data(contentsOf: scenario == "cache" ? cacheFile.appendingPathExtension("storage-proof-held") : cacheFile)
            XCTAssertEqual(durable, bytes)
            if scenario == "cache" {
                let files = try fm.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil).filter { $0.pathExtension == "taskfoldrecovery" }
                XCTAssertEqual(files.count, 1, "Verified encrypted draft precedes retiring local work")
                let cipher = try Data(contentsOf: XCTUnwrap(files.first)); XCTAssertFalse(String(decoding: cipher, as: UTF8.self).contains("Keep these later workshop instructions"))
            } else { XCTAssertFalse(fm.fileExists(atPath: archive.appendingPathComponent("unexpected.taskfoldrecovery").path)) }
            shot(app, "Recorded draft storage failure " + scenario)
            app.buttons["repairNativeRecoveryStorage"].click(); XCTAssertTrue(app.textNamed("Storage available").waitForExistence(timeout: 8))
            XCTAssertTrue(keep.waitForExistence(timeout: 15));
            XCTAssertTrue(keep.isEnabled); keep.click()
        }
        XCTAssertTrue(app.buttons["openMacCompletionRecovery"].waitForExistence(timeout: 25), app.debugDescription)
        let after = try saved(); XCTAssertTrue(pending(after).isEmpty)
        let files = try fm.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil).filter { $0.pathExtension == "taskfoldrecovery" }
        XCTAssertEqual(files.count, 1, "Retry must reuse the same complete encrypted draft")
        let encrypted = try Data(contentsOf: XCTUnwrap(files.first)); XCTAssertFalse(String(decoding: encrypted, as: UTF8.self).contains("Keep these later workshop instructions"))
        let oldRows = try XCTUnwrap((before["tables"] as? [String: Any])?["tasks"] as? [[String: Any]])
        let newRows = try XCTUnwrap((after["tables"] as? [String: Any])?["tasks"] as? [[String: Any]])
        let target = try XCTUnwrap(queue[1]["recordID"] as? String)
        XCTAssertFalse(newRows.contains { $0["id"] as? String == target })
        XCTAssertEqual(newRows.filter { $0["id"] as? String != target } as NSArray, oldRows.filter { $0["id"] as? String != target } as NSArray)
        let metadata = try XCTUnwrap(after["teamWorkspace"] as? [String: Any]), boundary = try XCTUnwrap(metadata["boundary"] as? [String: Any]), raw = try XCTUnwrap(boundary["raw"] as? [String: Any])
        XCTAssertEqual((raw["projects"] as? [[String: Any]])?.first?["can_send_tasks"] as? Bool, false)
        app.terminate(); app.launchArguments.removeAll { $0 == "--team-editor-reset" }; try open(app)
        let drafts = app.buttons["openMacSavedDrafts"]; XCTAssertTrue(drafts.waitForExistence(timeout: 15)); drafts.click()
        let item = app.buttons["savedRecordedCompletionDraft"].firstMatch; XCTAssertTrue(item.waitForExistence(timeout: 12), app.debugDescription); item.click()
        let preview = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Keep these later workshop instructions", "Keep these later workshop instructions")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 12), app.debugDescription)
        let detail = try Data(contentsOf: support.appendingPathComponent("taskfold-recorded-draft-proof.json"))
        let exported = try Data(contentsOf: support.appendingPathComponent("taskfold-recorded-export-proof.json"))
        let draft = try JSONSerialization.jsonObject(with: detail) as! [String: Any]
        XCTAssertEqual(draft["original"] as? NSDictionary, queue[0] as NSDictionary)
        XCTAssertEqual(canonicalRecordedDraft(try XCTUnwrap(draft["snapshot"] as? [String: Any])), canonicalRecordedDraft(before))
        XCTAssertEqual((draft["id"] as? String)?.lowercased(), files.first!.deletingPathExtension().lastPathComponent)
        let json = try JSONSerialization.jsonObject(with: exported) as! [String: Any]
        if preferences {
            let oldTables = before["tables"] as! [String: Any], newTables = after["tables"] as! [String: Any]
            let oldRows = try XCTUnwrap(oldTables["view_orders"] as? [[String: Any]]), newRows = try XCTUnwrap(newTables["view_orders"] as? [[String: Any]])
            XCTAssertEqual(newRows.count, 2)
            let oldIndependent = try XCTUnwrap(oldRows.first { $0["id"] as? String == "scope:inbox" }), newIndependent = try XCTUnwrap(newRows.first { $0["id"] as? String == "scope:inbox" })
            XCTAssertEqual(oldIndependent as NSDictionary, newIndependent as NSDictionary)
            let orders = queue.filter { $0["table"] as? String == "view_orders" }; XCTAssertEqual(orders.count, 4)
            let savedBefore = try XCTUnwrap((orders[0]["orderRecovery"] as? [String: Any])?["before"] as? [String: Any])
            XCTAssertEqual(newRows.first { $0["id"] as? String == "scope:today" } as NSDictionary?, savedBefore as NSDictionary)
            XCTAssertTrue(orders.allSatisfy { $0["orderRecovery"] != nil })
            let bindings = try XCTUnwrap((orders[0]["orderRecovery"] as? [String: Any])?["tasks"] as? [[String: Any]])
            let opaque = try XCTUnwrap(bindings.first { $0["id"] as? String == "ec240000-0000-4000-8000-000000000099" })
            XCTAssertNil(opaque["generation"]); XCTAssertNil(opaque["project"])
            XCTAssertFalse((newTables["tasks"] as! [[String: Any]]).contains { $0["id"] as? String == opaque["id"] as? String })

            XCTAssertEqual(Set(orders.compactMap { $0["id"] as? String }).count, 4)
            XCTAssertFalse(newRows.contains { ($0["id"] as? String)?.hasPrefix("widget-note:") == true })
            XCTAssertEqual((json["changes"] as? [[String: Any]])?.filter { $0["table"] as? String == "view_orders" } as NSArray?, orders as NSArray)
            let choices = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Pinned note choice:", "Pinned note choice:")).firstMatch
            XCTAssertTrue(choices.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(String(decoding: exported, as: UTF8.self).contains("orderRecovery"))
        }

        if mentions {
            let beforeRows = before["tables"] as! [String: Any], afterRows = after["tables"] as! [String: Any]
            let originalMarkers = try XCTUnwrap(beforeRows["_conversation_outbox"] as? [[String: Any]])
            XCTAssertEqual(originalMarkers.count, 1)
            if capturedMentions {
                XCTAssertNotNil(originalMarkers[0]["mention_recovery"])
                XCTAssertTrue((beforeRows["task_comments"] as? [[String: Any]])?.isEmpty == true)
                XCTAssertTrue((beforeRows["task_mentions"] as? [[String: Any]])?.isEmpty == true)
                XCTAssertTrue((afterRows["task_comments"] as? [[String: Any]])?.isEmpty == true)
                XCTAssertTrue((afterRows["task_mentions"] as? [[String: Any]])?.isEmpty == true)
                XCTAssertTrue(((json["conversation_context"] as? [[String: Any]]) ?? []).allSatisfy { $0["source"] as? String == "captured" })
            }
            XCTAssertEqual((originalMarkers[0]["intent"] as? [String: Any])?["kind"] as? String, "mention-read")
            XCTAssertEqual((afterRows["_conversation_outbox"] as? [[String: Any]])?.count, 0)
            XCTAssertEqual(json["conversations"] as? NSArray, originalMarkers as NSArray)
            XCTAssertEqual((json["conversation_context"] as? [[String: Any]])?.count, 2)
            XCTAssertTrue(String(decoding: exported, as: UTF8.self).contains("Native connected mention recovery proof"))
            let markerText = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Mention marked read:", "Mention marked read:")).firstMatch
            XCTAssertTrue(markerText.waitForExistence(timeout: 10), app.debugDescription)
        }

        XCTAssertEqual(json["format"] as? String, "com.taskfold.saved-edits")
        XCTAssertEqual(json["changes"] as? NSArray, queue as NSArray)
        XCTAssertNil(json["snapshot"]); XCTAssertNil(json["review"]); XCTAssertNil(json["teamWorkspace"])
        XCTAssertTrue(String(decoding: exported, as: UTF8.self).contains("Keep these later workshop instructions"))
        shot(app, "Recorded draft retained preview " + scenario)
        let export = app.buttons["exportRecordedEdits"]
        for _ in 0..<8 where !export.isHittable { app.descendants(matching: .any)["savedRecordedEditsForm"].firstMatch.swipeUp() }
        XCTAssertTrue(export.isEnabled)
        if scenario == "group" {
            export.click()
            let cancel = app.sheets.buttons["Cancel"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 12), app.debugDescription)
            let name = app.sheets.textFields.matching(NSPredicate(format: "value CONTAINS %@", "Taskfold-saved-edits")).firstMatch
            XCTAssertTrue(name.waitForExistence(timeout: 8), app.debugDescription)
            let filename = "Taskfold-recovery-" + UUID().uuidString.lowercased() + ".json"
            let destination = fm.temporaryDirectory.appendingPathComponent("taskfold-recorded-recovery-native-exports", isDirectory: true).appendingPathComponent(filename)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: destination) }
            name.click(); app.typeKey("a", modifierFlags: .command); name.typeText(filename)
            app.typeKey("g", modifierFlags: [.command, .shift])
            let path = app.sheets.textFields["PathTextField"].firstMatch
            XCTAssertTrue(path.waitForExistence(timeout: 8), app.debugDescription)
            path.click(); app.typeKey("a", modifierFlags: .command); path.typeText(destination.deletingLastPathComponent().path); app.typeKey(.return, modifierFlags: [])
            let selectedName = app.sheets.textFields.matching(NSPredicate(format: "value == %@", filename)).firstMatch
            XCTAssertTrue(selectedName.waitForExistence(timeout: 8), app.debugDescription)
            let selectedFolder = app.sheets.popUpButtons["where popup"].firstMatch
            XCTAssertTrue(selectedFolder.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(selectedFolder.value as? String, "taskfold-recorded-recovery-native-exports")
            let save = app.sheets.buttons["Save"].firstMatch.exists ? app.sheets.buttons["Save"].firstMatch : app.sheets.buttons["Export"].firstMatch
            XCTAssertTrue(save.waitForExistence(timeout: 8), app.debugDescription); XCTAssertTrue(save.isEnabled)
            shot(app, "Recorded draft native save picker"); save.click()
            XCTAssertTrue(app.textNamed("Details saved.").waitForExistence(timeout: 12), app.debugDescription)
            let delivery = try Data(contentsOf: destination); XCTAssertEqual(delivery, exported)
            let delivered = XCTAttachment(data: delivery, uniformTypeIdentifier: "public.json"); delivered.name = "Recorded draft local delivery"; delivered.lifetime = .keepAlways; add(delivered)
            export.click(); XCTAssertTrue(cancel.waitForExistence(timeout: 12), app.debugDescription)
            shot(app, "Recorded draft native export picker"); cancel.click()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(export.waitForExistence(timeout: 10)); XCTAssertTrue(export.isEnabled)
            XCTAssertEqual(try Data(contentsOf: destination), delivery)
            shot(app, "Recorded draft export cancelled safely")
            XCTAssertEqual(canonicalRecordedDraft(try saved()), canonicalRecordedDraft(after), "Opening and cancelling export cannot replay saved edits")
        }
        let restarted = try saved(); XCTAssertEqual(canonicalRecordedDraft(after), canonicalRecordedDraft(restarted))
        for (phase, value) in [("before", before), ("after", after), ("relaunch", restarted), ("draft", draft), ("export", json)] {
            let proof = XCTAttachment(data: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), uniformTypeIdentifier: "public.json")
            proof.name = "Recorded draft " + scenario + " " + phase; proof.lifetime = .keepAlways; add(proof)
        }
    }
    private func canonicalRecordedDraft(_ value: [String: Any]) -> NSDictionary {
        var value = value
        if var access = value["teamWorkspace"] as? [String: Any] {
            for key in ["knownTasks", "quarantined"] { if let ids = access[key] as? [String] { access[key] = ids.sorted() } }; value["teamWorkspace"] = access
        }
        return value as NSDictionary
    }
    @MainActor func testRecordedMissingSingleKeepsAuthoredEditsAndExportAfterRelaunch() throws { try recordedDraftRecovery("single") }
    @MainActor func testRecordedMissingSelectionKeepsAuthoredEditsAndExportAfterRelaunch() throws { try recordedDraftRecovery("group") }
    @MainActor func testRecordedDraftCacheFailurePreservesQueueAndReusesArchiveOnRetry() throws { try recordedDraftRecovery("cache") }
    @MainActor func testRecordedDraftVaultFailurePreservesQueueBeforeRetry() throws { try recordedDraftRecovery("vault") }
}

extension TeamCompletionRecoveryMacUITests {
    @MainActor func testRecordedMissingTaskKeepsConnectedMentionMarkerAfterRelaunch() throws { try recordedDraftRecovery("group", mentions: true) }
}

extension TeamCompletionRecoveryMacUITests {
    @MainActor func testRecordedMissingTaskKeepsOrderAndPinHistoryAfterRelaunch() throws { try recordedDraftRecovery("group", mentions: true, preferences: true) }
}

extension TeamCompletionRecoveryMacUITests {
    @MainActor private func cancelledDraftRecovery(_ scenario: String) throws {
        let app = XCUIApplication(); defer { app.terminate() }
        let single = true, mentions = true, preferences = true, fault = scenario == "vault" ? "draft" : "cache"
        try launch(app, mode: "viewer", single: single, recorded: false, storage: fault, recordedDraft: true, mentions: mentions, preferences: preferences, cancelling: true, cancellationRace: scenario == "race")
        app.buttons["openMacCompletionRecovery"].click()
        let fm = FileManager.default, support = try support()
        let cacheFile = support.appendingPathComponent("Taskfold/ec240000-0000-4000-8000-000000000001.json")
        let vault = cacheFile.deletingLastPathComponent().appendingPathComponent("Backups/d2be2d54-84e6-8f3d-8850-546d0835535a")
        let archive = vault.appendingPathComponent("Team drafts/1d019528-c5bc-8e72-8e2a-1305600e9a82/Cancelled recovery")
        addTeardownBlock {
            await MainActor.run {
                let fm = FileManager.default
                app.terminate(); app.launchArguments = ["--team-editor-testing", "--team-recovery-storage-cleanup"]
                do { try self.open(app); XCTAssertFalse(fm.fileExists(atPath: support.appendingPathComponent("taskfold-storage-proof-journal.json").path)) }
                catch { XCTFail("Could not restore recorded draft fixture: \(error)") }
                app.terminate()
            }
        }
        let later = app.buttons[single ? "Later" : "laterTeamBatchRecovery"]
        XCTAssertTrue(later.waitForExistence(timeout: 10)); later.click()
        let admission = app.buttons["checkRecordedDraftAdmission"]; XCTAssertTrue(admission.waitForExistence(timeout: 10)); admission.click()
        XCTAssertTrue(app.textNamed("Saved draft context protected").waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["openMacCompletionRecovery"].click()
        let before = try saved(), bytes = try Data(contentsOf: cacheFile), queue = pending(before)
        XCTAssertEqual(queue.count, preferences ? 6 : 2); XCTAssertEqual(queue[0]["teamCompletion"] != nil, single)
        let keep = app.buttons["preserveCancelledCompletionDraft"]
        XCTAssertTrue(keep.waitForExistence(timeout: 15), app.debugDescription)

        XCTAssertTrue(keep.isEnabled); shot(app, "Cancelled draft review " + scenario)
        app.buttons["blockNativeRecoveryStorage"].click(); XCTAssertTrue(app.textNamed("Storage blocked").waitForExistence(timeout: 8))
        if scenario == "success" || scenario == "race" {
            app.buttons["repairNativeRecoveryStorage"].click(); XCTAssertTrue(app.textNamed("Storage available").waitForExistence(timeout: 8))
        }

        keep.click()
        if scenario == "cache" || scenario == "vault" {
            let ok = app.windows.buttons["OK"].firstMatch
            XCTAssertTrue(ok.waitForExistence(timeout: 15), app.debugDescription)
            let durable = try Data(contentsOf: scenario == "cache" ? cacheFile.appendingPathExtension("storage-proof-held") : cacheFile)
            XCTAssertEqual(durable, bytes)
            if scenario == "cache" {
                let files = try fm.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil).filter { $0.pathExtension == "taskfoldrecovery" }
                XCTAssertEqual(files.count, 1, "Verified encrypted draft precedes retiring local work")
                let cipher = try Data(contentsOf: XCTUnwrap(files.first)); XCTAssertFalse(String(decoding: cipher, as: UTF8.self).contains("Keep these later workshop instructions"))
            } else { XCTAssertFalse(fm.fileExists(atPath: archive.appendingPathComponent("unexpected.taskfoldrecovery").path)) }
            let attemptsFile = support.appendingPathComponent("taskfold-single-cancel-attempts.json")
            let attemptsBeforeRepair = fm.fileExists(atPath: attemptsFile.path) ? try JSONSerialization.jsonObject(with: Data(contentsOf: attemptsFile)) as! [[String: Any]] : []
            XCTAssertEqual(attemptsBeforeRepair.filter { $0["request_id"] as? String == (queue[0]["id"] as! String).lowercased() }.count, scenario == "vault" ? 0 : 1, "Vault admission fails before cancellation; cache failure follows exactly one terminal response")
            shot(app, "Cancelled draft storage failure " + scenario)
            ok.click()
            app.buttons["repairNativeRecoveryStorage"].click(); XCTAssertTrue(app.textNamed("Storage available").waitForExistence(timeout: 8))
            XCTAssertTrue(keep.waitForExistence(timeout: 15));
            if scenario == "cache" {
                app.terminate(); app.launchArguments.removeAll { $0 == "--team-editor-reset" }
                try open(app); app.buttons["openMacCompletionRecovery"].click()
                XCTAssertEqual(canonicalRecordedDraft(try saved()), canonicalRecordedDraft(before))
                XCTAssertTrue(keep.waitForExistence(timeout: 15))
            }
            XCTAssertTrue(keep.isEnabled); keep.click()
        }
        if scenario == "race" {
            let ok = app.windows.buttons["OK"].firstMatch; XCTAssertTrue(ok.waitForExistence(timeout: 15), app.debugDescription); ok.click()
            XCTAssertEqual(try Data(contentsOf: cacheFile), bytes)
            let later = app.buttons["Later"]; XCTAssertTrue(later.waitForExistence(timeout: 10)); later.click()
        }
        XCTAssertTrue(app.buttons["openMacCompletionRecovery"].waitForExistence(timeout: 25), app.debugDescription)
        let after = try saved(); XCTAssertEqual(pending(after) as NSArray, (scenario == "race" ? queue : []) as NSArray)
        let files = try fm.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil).filter { $0.pathExtension == "taskfoldrecovery" }
        XCTAssertEqual(files.count, 1, "Retry must reuse the same complete encrypted draft")
        let encrypted = try Data(contentsOf: XCTUnwrap(files.first)); XCTAssertFalse(String(decoding: encrypted, as: UTF8.self).contains("Keep these later workshop instructions"))
        let oldRows = try XCTUnwrap((before["tables"] as? [String: Any])?["tasks"] as? [[String: Any]])
        let newRows = try XCTUnwrap((after["tables"] as? [String: Any])?["tasks"] as? [[String: Any]])
        let target = try XCTUnwrap(queue[1]["recordID"] as? String)
        if scenario == "race" { XCTAssertEqual(newRows as NSArray, oldRows as NSArray) }
        else {
            let source = try XCTUnwrap((queue[0]["teamCompletion"] as? [String: Any])?["source"] as? [String: Any])
            XCTAssertEqual(newRows.first { $0["id"] as? String == target } as NSDictionary?, source as NSDictionary)
        }
        XCTAssertEqual(newRows.filter { $0["id"] as? String != target } as NSArray, oldRows.filter { $0["id"] as? String != target } as NSArray)
        let metadata = try XCTUnwrap(after["teamWorkspace"] as? [String: Any]), boundary = try XCTUnwrap(metadata["boundary"] as? [String: Any]), raw = try XCTUnwrap(boundary["raw"] as? [String: Any])
        if scenario == "race" { XCTAssertEqual(canonicalRecordedDraft(after), canonicalRecordedDraft(before)) }
        else { XCTAssertEqual((raw["projects"] as? [[String: Any]])?.first?["can_send_tasks"] as? Bool, false) }
        app.terminate(); app.launchArguments.removeAll { $0 == "--team-editor-reset" }; try open(app)
        let drafts = app.buttons["openMacSavedDrafts"]; XCTAssertTrue(drafts.waitForExistence(timeout: 15)); drafts.click()
        let item = app.buttons["savedRecordedCompletionDraft"].firstMatch; XCTAssertTrue(item.waitForExistence(timeout: 12), app.debugDescription); item.click()
        let preview = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Keep these later workshop instructions", "Keep these later workshop instructions")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 12), app.debugDescription)
        let detail = try Data(contentsOf: support.appendingPathComponent("taskfold-recorded-draft-proof.json"))
        let exported = try Data(contentsOf: support.appendingPathComponent("taskfold-recorded-export-proof.json"))
        let draft = try JSONSerialization.jsonObject(with: detail) as! [String: Any]
        XCTAssertEqual(draft["original"] as? NSDictionary, queue[0] as NSDictionary)
        XCTAssertEqual(canonicalRecordedDraft(try XCTUnwrap(draft["snapshot"] as? [String: Any])), canonicalRecordedDraft(before))
        XCTAssertEqual((draft["id"] as? String)?.lowercased(), files.first!.deletingPathExtension().lastPathComponent)
        let json = try JSONSerialization.jsonObject(with: exported) as! [String: Any]
        if preferences && scenario != "race" {
            let oldTables = before["tables"] as! [String: Any], newTables = after["tables"] as! [String: Any]
            let oldRows = try XCTUnwrap(oldTables["view_orders"] as? [[String: Any]]), newRows = try XCTUnwrap(newTables["view_orders"] as? [[String: Any]])
            XCTAssertEqual(newRows.count, 2)
            let oldIndependent = try XCTUnwrap(oldRows.first { $0["id"] as? String == "scope:inbox" }), newIndependent = try XCTUnwrap(newRows.first { $0["id"] as? String == "scope:inbox" })
            XCTAssertEqual(oldIndependent as NSDictionary, newIndependent as NSDictionary)
            let orders = queue.filter { $0["table"] as? String == "view_orders" }; XCTAssertEqual(orders.count, 4)
            let savedBefore = try XCTUnwrap((orders[0]["orderRecovery"] as? [String: Any])?["before"] as? [String: Any])
            XCTAssertEqual(newRows.first { $0["id"] as? String == "scope:today" } as NSDictionary?, savedBefore as NSDictionary)
            XCTAssertTrue(orders.allSatisfy { $0["orderRecovery"] != nil })
            let bindings = try XCTUnwrap((orders[0]["orderRecovery"] as? [String: Any])?["tasks"] as? [[String: Any]])
            let opaque = try XCTUnwrap(bindings.first { $0["id"] as? String == "ec240000-0000-4000-8000-000000000099" })
            XCTAssertNil(opaque["generation"]); XCTAssertNil(opaque["project"])
            XCTAssertFalse((newTables["tasks"] as! [[String: Any]]).contains { $0["id"] as? String == opaque["id"] as? String })

            XCTAssertEqual(Set(orders.compactMap { $0["id"] as? String }).count, 4)
            XCTAssertFalse(newRows.contains { ($0["id"] as? String)?.hasPrefix("widget-note:") == true })
            XCTAssertEqual((json["changes"] as? [[String: Any]])?.filter { $0["table"] as? String == "view_orders" } as NSArray?, orders as NSArray)
            let choices = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Pinned note choice:", "Pinned note choice:")).firstMatch
            XCTAssertTrue(choices.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(String(decoding: exported, as: UTF8.self).contains("orderRecovery"))
        }

        if mentions {
            let beforeRows = before["tables"] as! [String: Any], afterRows = after["tables"] as! [String: Any]
            let originalMarkers = try XCTUnwrap(beforeRows["_conversation_outbox"] as? [[String: Any]])
            XCTAssertEqual(originalMarkers.count, 1)
            XCTAssertEqual((originalMarkers[0]["intent"] as? [String: Any])?["kind"] as? String, "mention-read")
            XCTAssertEqual((afterRows["_conversation_outbox"] as? [[String: Any]])?.count, scenario == "race" ? originalMarkers.count : 0)
            XCTAssertEqual(json["conversations"] as? NSArray, originalMarkers as NSArray)
            XCTAssertEqual((json["conversation_context"] as? [[String: Any]])?.count, 2)
            XCTAssertTrue(String(decoding: exported, as: UTF8.self).contains("Native connected mention recovery proof"))
            let markerText = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Mention marked read:", "Mention marked read:")).firstMatch
            XCTAssertTrue(markerText.waitForExistence(timeout: 10), app.debugDescription)
        }

        XCTAssertEqual(json["format"] as? String, "com.taskfold.saved-edits")
        XCTAssertEqual(draft["version"] as? Int, 2); XCTAssertEqual((draft["review"] as? [String: Any])?["state"] as? String, "unrecorded")
        XCTAssertEqual(json["version"] as? Int, 2); XCTAssertEqual(json["state"] as? String, scenario == "race" ? "unconfirmed" : "cancelled")
        let proofs = draft["cancellations"] as? [[String: Any]]
        if scenario == "race" { XCTAssertNil(proofs) } else { XCTAssertEqual(proofs?.count, 1); XCTAssertEqual(proofs?[0]["state"] as? String, "cancelled") }
        let trace = try JSONSerialization.jsonObject(with: Data(contentsOf: support.appendingPathComponent("taskfold-single-cancel-attempts.json"))) as! [[String: Any]]
        let nonce = (queue[0]["id"] as! String).lowercased(), attempts = trace.filter { $0["request_id"] as? String == nonce }
        XCTAssertEqual(attempts.count, 1, "A verified cancelled retry must not send another cancellation")
        XCTAssertEqual(attempts[0]["path"] as? String, "/rest/v1/rpc/taskfold_cancel_team_completion")
        let body = try XCTUnwrap(attempts[0]["body"] as? [String: Any]); XCTAssertEqual(body["task_id"] as? String, queue[0]["recordID"] as? String); XCTAssertNil(body["items"])
        let calls = XCTAttachment(data: try JSONSerialization.data(withJSONObject: attempts, options: [.sortedKeys]), uniformTypeIdentifier: "public.json"); calls.name = "Cancelled draft " + scenario + " actual cancellation attempts"; calls.lifetime = .keepAlways; add(calls)

        XCTAssertEqual(json["changes"] as? NSArray, queue as NSArray)
        XCTAssertNil(json["snapshot"]); XCTAssertNil(json["review"]); XCTAssertNil(json["teamWorkspace"])
        XCTAssertTrue(String(decoding: exported, as: UTF8.self).contains("Keep these later workshop instructions"))
        shot(app, "Cancelled draft retained preview " + scenario)
        let export = app.buttons["exportRecordedEdits"]
        for _ in 0..<8 where !export.isHittable { app.descendants(matching: .any)["savedRecordedEditsForm"].firstMatch.swipeUp() }
        XCTAssertTrue(export.isEnabled)
        if scenario == "success" {
            export.click()
            let cancel = app.sheets.buttons["Cancel"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 12), app.debugDescription)
            let name = app.sheets.textFields.matching(NSPredicate(format: "value CONTAINS %@", "Taskfold-saved-edits")).firstMatch
            XCTAssertTrue(name.waitForExistence(timeout: 8), app.debugDescription)
            let filename = "Taskfold-recovery-" + UUID().uuidString.lowercased() + ".json"
            let destination = fm.temporaryDirectory.appendingPathComponent("taskfold-recorded-recovery-native-exports", isDirectory: true).appendingPathComponent(filename)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: destination) }
            name.click(); app.typeKey("a", modifierFlags: .command); name.typeText(filename)
            app.typeKey("g", modifierFlags: [.command, .shift])
            let path = app.sheets.textFields["PathTextField"].firstMatch
            XCTAssertTrue(path.waitForExistence(timeout: 8), app.debugDescription)
            path.click(); app.typeKey("a", modifierFlags: .command); path.typeText(destination.deletingLastPathComponent().path); app.typeKey(.return, modifierFlags: [])
            let selectedName = app.sheets.textFields.matching(NSPredicate(format: "value == %@", filename)).firstMatch
            XCTAssertTrue(selectedName.waitForExistence(timeout: 8), app.debugDescription)
            let selectedFolder = app.sheets.popUpButtons["where popup"].firstMatch
            XCTAssertTrue(selectedFolder.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(selectedFolder.value as? String, "taskfold-recorded-recovery-native-exports")
            let save = app.sheets.buttons["Save"].firstMatch.exists ? app.sheets.buttons["Save"].firstMatch : app.sheets.buttons["Export"].firstMatch
            XCTAssertTrue(save.waitForExistence(timeout: 8), app.debugDescription); XCTAssertTrue(save.isEnabled)
            shot(app, "Cancelled draft native save picker"); save.click()
            XCTAssertTrue(app.textNamed("Details saved.").waitForExistence(timeout: 12), app.debugDescription)
            let delivery = try Data(contentsOf: destination); XCTAssertEqual(delivery, exported)
            let delivered = XCTAttachment(data: delivery, uniformTypeIdentifier: "public.json"); delivered.name = "Cancelled draft local delivery"; delivered.lifetime = .keepAlways; add(delivered)
            export.click(); XCTAssertTrue(cancel.waitForExistence(timeout: 12), app.debugDescription)
            shot(app, "Cancelled draft native export picker"); cancel.click()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(export.waitForExistence(timeout: 10)); XCTAssertTrue(export.isEnabled)
            XCTAssertEqual(try Data(contentsOf: destination), delivery)
            shot(app, "Cancelled draft export cancelled safely")
            XCTAssertEqual(canonicalRecordedDraft(try saved()), canonicalRecordedDraft(after), "Opening and cancelling export cannot replay saved edits")
        }
        let restarted = try saved(); XCTAssertEqual(canonicalRecordedDraft(after), canonicalRecordedDraft(restarted))
        for (phase, value) in [("before", before), ("after", after), ("relaunch", restarted), ("draft", draft), ("export", json)] {
            let proof = XCTAttachment(data: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), uniformTypeIdentifier: "public.json")
            proof.name = "Cancelled draft " + scenario + " " + phase; proof.lifetime = .keepAlways; add(proof)
        }
    }
}

extension TeamCompletionRecoveryMacUITests {
    @MainActor func testSingleCancellationKeepsConnectedDraftAndExportAfterRelaunch() throws { try cancelledDraftRecovery("success") }
}

extension TeamCompletionRecoveryMacUITests {
    @MainActor func testSingleCancellationDraftCacheFailureReopensAndReusesTerminalProof() throws { try cancelledDraftRecovery("cache") }
}

extension TeamCompletionRecoveryMacUITests {
    @MainActor func testSingleCancellationDraftVaultFailureCannotRequestCancellation() throws { try cancelledDraftRecovery("vault") }
}

extension TeamCompletionRecoveryMacUITests {
    @MainActor func testSingleCancellationAlreadyRecordedRaceKeepsPreflightDraftAndQueue() throws { try cancelledDraftRecovery("race") }
}

extension TeamCompletionRecoveryMacUITests {
    @MainActor func testRecordedDraftRecoversCapturedDiscussionAfterCacheDisappears() throws { try recordedDraftRecovery("group", mentions: true, preferences: true, capturedMentions: true) }
}

extension TeamCompletionRecoveryMacUITests {
    @MainActor private func connectedProvisionalRecovery(_ scenario: String) throws {
        let app = XCUIApplication(); defer { app.terminate() }
        try launch(app, mode: "viewer", single: true, recorded: true, storage: scenario == "vault" ? "connected-copy" : "cache", recordedDraft: true, mentions: true, preferences: true, capturedMentions: true, connectedProvisional: true)
        app.buttons["openMacCompletionRecovery"].click()
        let fm = FileManager.default, support = try support()
        let cacheFile = support.appendingPathComponent("Taskfold/ec240000-0000-4000-8000-000000000001.json")
        let vault = cacheFile.deletingLastPathComponent().appendingPathComponent("Backups/d2be2d54-84e6-8f3d-8850-546d0835535a")
        let copies = vault.appendingPathComponent("Team drafts/1d019528-c5bc-8e72-8e2a-1305600e9a82")
        let archives = copies.appendingPathComponent("Recorded recovery")
        let callFile = support.appendingPathComponent("taskfold-connected-provisional-rpc-proof.json")
        if fm.fileExists(atPath: callFile.path) { try fm.removeItem(at: callFile) }
        addTeardownBlock {
            await MainActor.run {
                app.terminate(); app.launchArguments.removeAll { $0 == "--team-editor-reset" }; app.launchArguments.append("--team-recovery-storage-cleanup")
                app.launch(); app.terminate()
            }
        }
        func saved() throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(contentsOf: cacheFile)) as! [String: Any] }
        func calls() throws -> [[String: Any]] { fm.fileExists(atPath: callFile.path) ? try JSONSerialization.jsonObject(with: Data(contentsOf: callFile)) as! [[String: Any]] : [] }
        let before = try saved(), bytes = try Data(contentsOf: cacheFile), queue = before["pending"] as! [[String: Any]]
        XCTAssertEqual(queue.count, 6)
        let command = try XCTUnwrap(queue[0]["teamCompletion"] as? [String: Any]), proposed = try XCTUnwrap(command["proposed"] as? [String: Any])
        let target = proposed["id"] as! String, generation = proposed["task_generation"] as! String
        let keep = app.buttons["parkConnectedTeamCompletionDraft"]
        XCTAssertTrue(keep.waitForExistence(timeout: 25), app.debugDescription); XCTAssertTrue(keep.isEnabled)
        app.buttons["blockNativeRecoveryStorage"].click(); XCTAssertTrue(app.textNamed("Storage blocked").waitForExistence(timeout: 8))
        if scenario == "success" { app.buttons["repairNativeRecoveryStorage"].click(); XCTAssertTrue(app.textNamed("Storage available").waitForExistence(timeout: 8)) }
        keep.click()
        if scenario != "success" {
            let ok = app.windows.buttons["OK"].firstMatch
            XCTAssertTrue(ok.waitForExistence(timeout: 25), app.debugDescription)
            let old = try Data(contentsOf: scenario == "cache" ? cacheFile.appendingPathExtension("storage-proof-held") : cacheFile)
            XCTAssertEqual(old, bytes)
            XCTAssertEqual(try calls().count, scenario == "cache" ? 1 : 0)
            let files = try fm.contentsOfDirectory(at: archives, includingPropertiesForKeys: nil).filter { $0.pathExtension == "taskfoldrecovery" }
            XCTAssertEqual(files.count, 1, "The complete connected archive precedes the copy-vault write and retirement request")
            shot(app, "Connected provisional failure " + scenario)
            ok.click()
            app.buttons["repairNativeRecoveryStorage"].click(); XCTAssertTrue(app.textNamed("Storage available").waitForExistence(timeout: 8))
            if scenario == "cache" {
                app.terminate(); app.launchArguments.removeAll { $0 == "--team-editor-reset" }
                try open(app); app.buttons["openMacCompletionRecovery"].click()
                XCTAssertEqual(canonicalRecordedDraft(try saved()), canonicalRecordedDraft(before))
            }
            XCTAssertTrue(keep.waitForExistence(timeout: 25), app.debugDescription); XCTAssertTrue(keep.isEnabled); keep.click()
        }
        XCTAssertTrue(app.buttons["openMacCompletionRecovery"].waitForExistence(timeout: 30), app.debugDescription)
        let after = try saved(); XCTAssertTrue((after["pending"] as! [Any]).isEmpty)
        let observed = try calls(); XCTAssertEqual(observed.count, scenario == "cache" ? 2 : 1)
        for call in observed {
            XCTAssertEqual(call["path"] as? String, "/rest/v1/rpc/taskfold_retire_team_provisional")
            let request = try XCTUnwrap(call["body"] as? [String: Any]); XCTAssertEqual(Set(request.keys), ["_body"])
            let body = try XCTUnwrap(request["_body"] as? [String: Any]); XCTAssertEqual(body["request_id"] as? String, (queue[0]["id"] as! String).lowercased())
            XCTAssertEqual(body["planned_next_id"] as? String, target); XCTAssertEqual(body["next_generation"] as? String, generation)
        }
        let response = try XCTUnwrap(observed.last?["response"] as? [String: Any]), replacement = try XCTUnwrap(response["current_proposed"] as? [String: Any])
        let oldTables = before["tables"] as! [String: Any], newTables = after["tables"] as! [String: Any]
        let oldTasks = oldTables["tasks"] as! [[String: Any]], newTasks = newTables["tasks"] as! [[String: Any]]
        XCTAssertEqual(newTasks.first { $0["id"] as? String == target } as NSDictionary?, replacement as NSDictionary)
        XCTAssertNotEqual(replacement["task_generation"] as? String, generation)
        XCTAssertEqual(newTasks.filter { $0["id"] as? String != target } as NSArray, oldTasks.filter { $0["id"] as? String != target } as NSArray)
        XCTAssertTrue((newTables["_conversation_outbox"] as! [Any]).isEmpty)
        XCTAssertTrue((newTables["task_comments"] as? [Any])?.isEmpty == true); XCTAssertTrue((newTables["task_mentions"] as? [Any])?.isEmpty == true)
        let preferenceCommands = queue.filter { $0["table"] as? String == "view_orders" }; XCTAssertEqual(preferenceCommands.count, 4)
        let beforeOrder = (preferenceCommands[0]["orderRecovery"] as! [String: Any])["before"] as! [String: Any]
        let orders = newTables["view_orders"] as! [[String: Any]]
        XCTAssertEqual(orders.first { $0["id"] as? String == "scope:today" } as NSDictionary?, beforeOrder as NSDictionary)
        XCTAssertFalse(orders.contains { ($0["id"] as? String)?.hasPrefix("widget-note:") == true })
        let oldIndependent = (oldTables["view_orders"] as! [[String: Any]]).first { $0["id"] as? String == "scope:inbox" }
        XCTAssertEqual(orders.first { $0["id"] as? String == "scope:inbox" } as NSDictionary?, oldIndependent as NSDictionary?)
        let copyFiles = try fm.contentsOfDirectory(at: copies, includingPropertiesForKeys: nil).filter { $0.pathExtension == "taskfolddraft" }
        let archiveFiles = try fm.contentsOfDirectory(at: archives, includingPropertiesForKeys: nil).filter { $0.pathExtension == "taskfoldrecovery" }
        XCTAssertEqual(copyFiles.count, 1); XCTAssertEqual(archiveFiles.count, 1)
        XCTAssertFalse(String(decoding: try Data(contentsOf: copyFiles[0]), as: UTF8.self).contains("Connected recurring draft"))
        XCTAssertFalse(String(decoding: try Data(contentsOf: archiveFiles[0]), as: UTF8.self).contains("Native connected mention recovery proof"))
        app.terminate(); app.launchArguments.removeAll { $0 == "--team-editor-reset" }; try open(app)
        let drafts = app.buttons["openMacSavedDrafts"]
        XCTAssertTrue(drafts.waitForExistence(timeout: 15)); drafts.click()
        let item = app.buttons["savedProvisionalTaskDraft"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 15), app.debugDescription); item.click()
        let copy = try JSONSerialization.jsonObject(with: Data(contentsOf: support.appendingPathComponent("taskfold-connected-provisional-copy-proof.json"))) as! [String: Any]
        XCTAssertEqual((copy["id"] as! String).lowercased(), copyFiles[0].deletingPathExtension().lastPathComponent)
        XCTAssertEqual((copy["connectedRecoveryIDs"] as? [String])?.map { $0.lowercased() }, [archiveFiles[0].deletingPathExtension().lastPathComponent])
        XCTAssertEqual(copy["original"] as? NSDictionary, queue[0] as NSDictionary); XCTAssertNil(copy["copyAttempt"])
        let record = try XCTUnwrap(copy["record"] as? [String: Any]); XCTAssertEqual(record["id"] as? String, target); XCTAssertEqual(record["task_generation"] as? String, generation)
        XCTAssertEqual(record["title"] as? String, "Connected recurring draft"); XCTAssertEqual(record["description"] as? String, "Keep the connected recurring instructions")
        XCTAssertTrue(app.buttons["reviewSavedTeamDraftCopy"].exists, "The explicit task-copy workflow stays available")
        let related = app.buttons["reviewConnectedProvisionalEdits"]

        XCTAssertTrue(related.waitForExistence(timeout: 15), app.debugDescription); related.click()
        let preview = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Provisional task retired", "Provisional task retired")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 15), app.debugDescription)
        let archive = try JSONSerialization.jsonObject(with: Data(contentsOf: support.appendingPathComponent("taskfold-recorded-draft-proof.json"))) as! [String: Any]
        let data = try Data(contentsOf: support.appendingPathComponent("taskfold-recorded-export-proof.json")), exported = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(canonicalRecordedDraft(archive["snapshot"] as! [String: Any]), canonicalRecordedDraft(before))
        XCTAssertEqual((archive["id"] as! String).lowercased(), archiveFiles[0].deletingPathExtension().lastPathComponent)
        let proofs = archive["provisionalRetirements"] as! [[String: Any]]; XCTAssertEqual(proofs.count, 1); XCTAssertEqual(proofs[0] as NSDictionary, response as NSDictionary)
        XCTAssertEqual(exported["changes"] as? NSArray, queue as NSArray)
        XCTAssertEqual(exported["conversations"] as? NSArray, oldTables["_conversation_outbox"] as? NSArray)
        XCTAssertEqual((exported["conversation_context"] as? [Any])?.count, 2)
        XCTAssertNil(exported["provisionalRetirements"]); XCTAssertNil(exported["snapshot"]); XCTAssertNil(exported["review"])
        shot(app, "Connected provisional saved edits " + scenario)
        let export = app.buttons["exportRecordedEdits"]
        for _ in 0..<8 where !export.isHittable { app.descendants(matching: .any)["savedRecordedEditsForm"].firstMatch.swipeUp() }
        XCTAssertTrue(export.isEnabled)

        XCTAssertEqual(canonicalRecordedDraft(try saved()), canonicalRecordedDraft(after))
        let values: [String: Any] = ["before": before, "after": after, "relaunch": try saved(), "copy": copy, "archive": archive, "export": exported, "actualRetirementRequests": observed]
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]), uniformTypeIdentifier: "public.json")
        attachment.name = "Connected provisional " + scenario + " complete proof"; attachment.lifetime = .keepAlways; add(attachment)
    }
    @MainActor func testConnectedProvisionalDraftKeepsCopyAndLinkedEditsAfterRelaunch() throws { try connectedProvisionalRecovery("success") }
    @MainActor func testConnectedProvisionalCopyVaultFailureKeepsQueueBeforeRetirement() throws { try connectedProvisionalRecovery("vault") }
    @MainActor func testConnectedProvisionalCacheFailureReopensSameLinkedDrafts() throws { try connectedProvisionalRecovery("cache") }
}


extension TaskfoldMacUITests {
    @MainActor func testTodoistHeadingReviewAvailabilityAndTypedRetry() throws {
        guard ["com.dbakp.taskfold.mac.workflowteststeameditbridge.runner.xctrunner", "com.dbakp.taskfold.mac.workflowteststeameditbridge.runner"].contains(Bundle.main.bundleIdentifier ?? "") else { throw XCTSkip("Reserved isolated Mac heading host required") }
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--workflow-fixture", "--todoist-import-testing", "-localMode", "YES"]; app.launch(); defer { app.terminate() }
        app.menuBars.menuBarItems["Account"].click(); app.menuBars.menuBarItems["Account"].menus.menuItems["Import…"].click(); app.buttons["importSource-todoist"].firstMatch.click()
        let field = app.secureTextFields["todoistToken"]; XCTAssertTrue(field.waitForExistence(timeout: 8))
        let window = app.windows.containing(.secureTextField, identifier: "todoistToken").firstMatch
        func reveal(_ control: XCUIElement, top: Bool = false) {
            for _ in 0..<12 where !control.isHittable { window.sheets.firstMatch.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: top ? 400 : -400) }
            XCTAssertTrue(control.exists && control.isHittable, app.debugDescription)
        }
        field.click(); field.typeText("fixture-heading-blocked-token"); app.buttons["todoistPreview"].click()
        let count = app.descendants(matching: .any)["todoistHeadingCount"].firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 6)); XCTAssertEqual(count.value as? String, "2")
        let save = app.buttons["todoistImport"]; reveal(save); XCTAssertFalse(save.isEnabled)
        let blocked = XCTAttachment(screenshot: window.screenshot()); blocked.name = "Mac Todoist headings unavailable with source retained"; blocked.lifetime = .keepAlways; add(blocked)
        let clear = app.buttons["todoistClearToken"]; reveal(clear, top: true); clear.click(); reveal(field, top: true); field.click(); field.typeText("fixture-heading-ready-token"); app.buttons["todoistPreview"].click()
        XCTAssertTrue(count.waitForExistence(timeout: 6)); reveal(save); XCTAssertTrue(save.isEnabled); save.click()
        let failure = app.staticTexts["todoistImportError"]; XCTAssertTrue(failure.waitForExistence(timeout: 6)); reveal(save); XCTAssertTrue(save.isEnabled); save.click()
        let receipt = app.descendants(matching: .any)["todoistReceipt-tasksSkipped"].firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 6)); XCTAssertFalse(save.exists)
        let confirmed = XCTAttachment(screenshot: window.screenshot()); confirmed.name = "Mac typed Todoist receipt after safe retry"; confirmed.lifetime = .keepAlways; add(confirmed)
    }
}

extension TaskfoldMacUITests {
    @MainActor func testWorkflowCSVClipboardReviewCancelSaveAndColdReturn() throws {
        guard ["com.dbakp.taskfold.mac.workflowteststeameditbridge.runner.xctrunner", "com.dbakp.taskfold.mac.workflowteststeameditbridge.runner"].contains(Bundle.main.bundleIdentifier ?? "") else { throw XCTSkip("Reserved isolated host required") }
        continueAfterFailure = false
        let board = NSPasteboard.general
        let previous = board.pasteboardItems?.map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } } ?? []
        var copiedChange: Int?
        defer { if let copiedChange, board.changeCount == copiedChange { board.clearContents(); let items = previous.map { values in let item = NSPasteboardItem(); for (type, data) in values { item.setData(data, forType: type) }; return item }; if !items.isEmpty { board.writeObjects(items) } } }
        let app = XCUIApplication(); defer { app.terminate() }
        app.launchArguments = ["--uitesting", "--workflow-fixture", "--task-heading-fixture", "--subtask-organizer-fixture", "--heading-portability-template-fixture", "-localMode", "YES"]
        try launchHeadingWorkspace(app)
        let cacheURL = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.workflowteststeameditbridge/Data/Library/Application Support/Taskfold/ui-testing.json")
        func tables() throws -> [String: Any] { try XCTUnwrap((JSONSerialization.jsonObject(with: Data(contentsOf: cacheURL)) as? [String: Any])?["tables"] as? [String: Any]) }
        XCTAssertTrue(app.menuBars.menuBarItems["Window"].waitForExistence(timeout: 15), app.debugDescription)
        let before = try tables()
        app.menuCommand("Window", "Templates")

        func reveal(_ control: XCUIElement) {
            for _ in 0..<15 where !control.isHittable {
                let sheets = app.sheets
                let surface = sheets.count > 0 ? sheets.element(boundBy: sheets.count - 1) : app.windows.firstMatch
                surface.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -350)
            }
            XCTAssertTrue(control.exists && control.isHittable, app.debugDescription)
        }
        let template = app.buttons["workflowTemplate-f2810000-0000-4000-8000-000000000003"]
        XCTAssertTrue(template.waitForExistence(timeout: 8), app.debugDescription)

        template.rightClick(); app.menuItems["Export template…"].click()
        let toggle = app.switches["templateCSVFormat"]
        reveal(toggle); toggle.click()
        reveal(app.buttons["copyTemplateText"]); app.buttons["copyTemplateText"].click(); copiedChange = board.changeCount
        XCTAssertTrue(board.string(forType: .string)?.hasPrefix("\"format\"") == true)
        reveal(app.buttons["Cancel"].firstMatch); app.buttons["Cancel"].firstMatch.click()
        app.buttons["importWorkflowText"].click()
        let text = app.textViews["templateImportText"]
        XCTAssertTrue(text.waitForExistence(timeout: 5)); text.click(); text.typeKey("v", modifierFlags: .command)
        reveal(app.buttons["reviewTemplateText"]); app.buttons["reviewTemplateText"].click()
        let save = app.buttons["confirmImportTemplate"]
        reveal(save)
        reveal(app.buttons["editTemplateText"]); app.buttons["editTemplateText"].click()
        XCTAssertTrue(text.waitForExistence(timeout: 5)); XCTAssertTrue((text.value as? String)?.contains("task_headings") == true)
        reveal(app.buttons["reviewTemplateText"]); app.buttons["reviewTemplateText"].click(); reveal(save)
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); shot.name = "Mac CSV pasted workflow review before Save"; shot.lifetime = .keepAlways; add(shot)
        reveal(app.buttons["Cancel"].firstMatch); app.buttons["Cancel"].firstMatch.click()
        XCTAssertEqual(try tables()["project_templates"] as? NSArray, before["project_templates"] as? NSArray)
        app.buttons["importWorkflowText"].click(); XCTAssertTrue(text.waitForExistence(timeout: 5)); text.click(); text.typeKey("v", modifierFlags: .command)
        reveal(app.buttons["reviewTemplateText"]); app.buttons["reviewTemplateText"].click(); reveal(save); save.click()
        XCTAssertTrue(app.buttons["importWorkflowText"].waitForExistence(timeout: 8))
        let after = try tables(), definitions = try XCTUnwrap(after["project_templates"] as? [[String: Any]])
        XCTAssertEqual(definitions.count, 2); XCTAssertEqual(after["tasks"] as? NSArray, before["tasks"] as? NSArray)
        let source = try XCTUnwrap((before["project_templates"] as? [[String: Any]])?.first)
        let imported = try XCTUnwrap(definitions.first { $0["id"] as? String != source["id"] as? String })
        XCTAssertEqual((imported["document"] as? [String: Any])?["version"] as? Int, 2)
        app.terminate(); app.launchArguments = ["--uitesting", "-localMode", "YES"]; try launchHeadingWorkspace(app); XCTAssertTrue(app.menuBars.menuBarItems["Window"].waitForExistence(timeout: 15), app.debugDescription); app.menuCommand("Window", "Templates")
        XCTAssertTrue(app.buttons["workflowTemplate-" + (imported["id"] as! String)].waitForExistence(timeout: 8))
        XCTAssertEqual(try tables()["tasks"] as? NSArray, before["tasks"] as? NSArray)
    }
}


extension TaskfoldMacUITests {
}


extension TaskfoldMacUITests {
    /// Match Finder/Dock opening the already-started isolated process. XCTest
    /// launch alone may restore no visible workspace window after a force quit.
    @MainActor private func launchHeadingWorkspace(_ app: XCUIApplication) throws {
        app.launch()
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: "com.dbakp.taskfold.mac.workflowteststeameditbridge")
        XCTAssertEqual(instances.count, 1)
        let url = try XCTUnwrap(instances.first?.bundleURL)
        let opened = expectation(description: "Open isolated heading workspace")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true; configuration.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            XCTAssertNil(error); opened.fulfill()
        }
        wait(for: [opened], timeout: 10)
        app.activate()
    }
}

extension TaskfoldMacUITests {
    @MainActor func testWorkflowCSVNativeFileSaveImportReviewAndCancel() throws {
        guard ["com.dbakp.taskfold.mac.workflowteststeameditbridge.runner.xctrunner", "com.dbakp.taskfold.mac.workflowteststeameditbridge.runner"].contains(Bundle.main.bundleIdentifier ?? "") else { throw XCTSkip("Reserved isolated host required") }
        continueAfterFailure = false
        let app = XCUIApplication(); defer { app.terminate() }
        app.launchArguments = ["--uitesting", "--workflow-fixture", "--task-heading-fixture", "--subtask-organizer-fixture", "--heading-portability-template-fixture", "-localMode", "YES"]
        try launchHeadingWorkspace(app)
        let cache = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.workflowteststeameditbridge/Data/Library/Application Support/Taskfold/ui-testing.json")
        func tables() throws -> NSDictionary { try XCTUnwrap((JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as? NSDictionary)?["tables"] as? NSDictionary) }
        func front() -> XCUIElement { let sheets = app.sheets; return sheets.count > 0 ? sheets.element(boundBy: sheets.count - 1) : app.windows.firstMatch }
        func reveal(_ control: XCUIElement) {
            for _ in 0..<15 where !control.isHittable { front().scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -350) }
            XCTAssertTrue(control.exists && control.isHittable, app.debugDescription)
        }
        XCTAssertTrue(app.menuBars.menuBarItems["Window"].waitForExistence(timeout: 15)); let before = try tables()
        app.menuCommand("Window", "Templates")
        let template = app.buttons["workflowTemplate-f2810000-0000-4000-8000-000000000003"]
        XCTAssertTrue(template.waitForExistence(timeout: 8)); template.rightClick(); app.menuItems["Export template…"].click()
        let format = app.switches["templateCSVFormat"]; reveal(format); format.click()
        let saveFile = app.buttons["saveTemplateFile"]; reveal(saveFile); saveFile.click()
        let filename = "taskfold-mac-native-csv-" + UUID().uuidString.lowercased() + ".csv"
        let file = URL(fileURLWithPath: "/tmp").appendingPathComponent(filename)
        let save = app.sheets["save-panel"].buttons["OKButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), app.debugDescription)
        let name = app.sheets["save-panel"].textFields["saveAsNameTextField"]; XCTAssertTrue(name.exists, app.debugDescription)
        name.click(); name.typeKey("a", modifierFlags: .command); name.typeText(filename)
        func goTo(_ path: String) {
            app.typeKey("g", modifierFlags: [.command, .shift])
            let field = front().textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
            field.click(); field.typeKey("a", modifierFlags: .command); field.typeText(path); field.typeKey(.return, modifierFlags: [])
        }
        goTo("/tmp"); save.click()
        let written = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: file.path) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [written], timeout: 10), .completed)
        let bytes = try Data(contentsOf: file), csv = String(decoding: bytes, as: UTF8.self)
        XCTAssertTrue(csv.hasPrefix("\"format\",\"document_version\"")); XCTAssertTrue(csv.contains("task_headings")); XCTAssertFalse(csv.contains("f1810000-0000-4000-8000-000000000001"))
        let proof = XCTAttachment(data: bytes, uniformTypeIdentifier: "public.comma-separated-values-text"); proof.name = "Actual native CSV export"; proof.lifetime = .keepAlways; add(proof)
        let importFile = app.buttons["importWorkflowTemplate"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == YES"), object: importFile)], timeout: 10), .completed)
        importFile.click(); goTo(file.path)
        let open = app.sheets["open-panel"].buttons["OKButton"]
        if open.waitForExistence(timeout: 3) { open.click() }
        let confirm = app.buttons["confirmImportTemplate"]; reveal(confirm)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", "2 headings", "2 headings")).firstMatch.exists)
        let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); image.name = "Mac actual CSV file import review"; image.lifetime = .keepAlways; add(image)
        let cancel = front().buttons["Cancel"].firstMatch; reveal(cancel); cancel.click()
        XCTAssertEqual(try tables(), before)
    }
}

extension TaskfoldMacUITests {
}

extension TaskfoldMacUITests {
}

extension TaskfoldMacUITests {
}

extension TaskfoldMacUITests {
}


extension TaskfoldMacUITests {
    @MainActor func testSourceCSVFileMappingReviewCancelSaveAndColdReturn() throws {
        guard ["com.dbakp.taskfold.mac.workflowteststeameditbridge.runner.xctrunner", "com.dbakp.taskfold.mac.workflowteststeameditbridge.runner"].contains(Bundle.main.bundleIdentifier ?? "") else { throw XCTSkip("Reserved isolated host required") }
        continueAfterFailure = false
        let app = XCUIApplication(); defer { app.terminate() }
        app.launchArguments = ["--uitesting", "--workflow-fixture", "--task-heading-fixture", "--subtask-organizer-fixture", "--heading-portability-template-fixture", "-localMode", "YES"]
        try launchHeadingWorkspace(app)
        let cache = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.workflowteststeameditbridge/Data/Library/Application Support/Taskfold/ui-testing.json")
        func tables() throws -> NSDictionary { try XCTUnwrap((JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as? NSDictionary)?["tables"] as? NSDictionary) }
        func front() -> XCUIElement { app.sheets.count > 0 ? app.sheets.element(boundBy: app.sheets.count - 1) : app.windows.firstMatch }
        func reveal(_ control: XCUIElement) {
            for _ in 0..<15 where !control.isHittable { front().scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -350) }
            XCTAssertTrue(control.exists && control.isHittable, app.debugDescription)
        }
        XCTAssertTrue(app.menuBars.menuBarItems["Window"].waitForExistence(timeout: 15)); let before = try tables()
        app.menuCommand("Window", "Templates")
        let file = URL(fileURLWithPath: "/tmp/taskfold-source-mapping-" + UUID().uuidString.lowercased() + ".csv")
        try Data("Name,Details,Kind,Done\nDesign context,Keep the context,heading,true\n* Ordinary action,Keep the action,task,true".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        func prepare() {
            let importFile = app.buttons["mapWorkflowCSVFile"]; reveal(importFile); importFile.click()
            app.typeKey("g", modifierFlags: [.command, .shift])
            let field = front().textFields.firstMatch; XCTAssertTrue(field.waitForExistence(timeout: 5)); field.click(); field.typeKey("a", modifierFlags: .command); field.typeText(file.path); field.typeKey(.return, modifierFlags: [])
            let open = app.sheets["open-panel"].buttons["OKButton"]; if open.waitForExistence(timeout: 3) { open.click() }
            for (key, value) in [("title","Name"),("notes","Details"),("type","Kind")] {
                let picker = app.descendants(matching: .any).matching(identifier: "mappedCSVColumn-" + key).firstMatch
                XCTAssertTrue(picker.waitForExistence(timeout: 8)); reveal(picker); picker.click()
                let option = app.menuItems[value]; XCTAssertTrue(option.waitForExistence(timeout: 5), app.debugDescription); option.click()
            }
            let review = app.buttons["reviewMappedCSV"]; reveal(review)
            XCTAssertTrue(renderedText(app.staticTexts["mappedCSVIgnoredColumns"]).contains("Done"))
            review.click(); reveal(app.buttons["confirmImportTemplate"])
        }
        prepare(); retainWindow(app, name: "Mac mapped source CSV full review before saving")
        let cancel = front().buttons["Cancel"].firstMatch; reveal(cancel); cancel.click(); XCTAssertEqual(try tables(), before)
        prepare(); app.buttons["confirmImportTemplate"].click()
        let after = try tables(), definitions = try XCTUnwrap(after["project_templates"] as? [[String: Any]])
        XCTAssertEqual(after["tasks"] as? NSArray, before["tasks"] as? NSArray)
        XCTAssertEqual(definitions.count, (before["project_templates"] as? [Any])!.count + 1)
        let imported = try XCTUnwrap(definitions.first { $0["name"] as? String == "Imported workflow" })
        let document = try XCTUnwrap(imported["document"] as? [String: Any]), tasks = try XCTUnwrap(document["tasks"] as? [[String: Any]])
        XCTAssertEqual(document["version"] as? Int, 2); XCTAssertEqual(tasks[0]["is_heading"] as? Bool, true)
        XCTAssertEqual(tasks[1]["title"] as? String, "* Ordinary action"); XCTAssertNil(tasks[0]["completed"])
        app.terminate(); app.launchArguments = ["--uitesting", "-localMode", "YES"]; try launchHeadingWorkspace(app)
        XCTAssertTrue(app.menuBars.menuBarItems["Window"].waitForExistence(timeout: 15)); app.menuCommand("Window", "Templates")
        XCTAssertTrue(app.buttons["workflowTemplate-" + (imported["id"] as! String)].waitForExistence(timeout: 8))
        XCTAssertEqual((try tables())["tasks"] as? NSArray, before["tasks"] as? NSArray)
        XCTAssertEqual(((try tables())["project_templates"] as? [[String: Any]])?.first { $0["id"] as? String == imported["id"] as? String } as NSDictionary?, imported as NSDictionary)
    }
}

final class SharedHeadingNativeTests: XCTestCase {
    private let bundle = "com.dbakp.taskfold.mac.workflowteststeameditbridge"
    private func saved() throws -> [String: Any] {
        let url = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/" + bundle + "/Data/Library/Application Support/Taskfold/ec240000-0000-4000-8000-000000000001.json")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }
    private func root() throws -> [String: Any] { try XCTUnwrap((try saved()["tables"] as? [String: [[String: Any]]])?["tasks"]?.first) }
    @MainActor private func open(_ app: XCUIApplication) throws {
        app.launch(); let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        XCTAssertEqual(running.count, 1); let url = try XCTUnwrap(running.first?.bundleURL)
        let opened = expectation(description: "Open isolated shared heading workspace")
        let config = NSWorkspace.OpenConfiguration(); config.activates = true; config.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in XCTAssertNil(error); opened.fulfill() }
        wait(for: [opened], timeout: 10); app.activate()
    }
    @MainActor func testSharedHeadingAutosaveUndoRedoAndColdQueue() throws {
        guard Bundle(for: Self.self).bundleIdentifier == bundle + ".runner" else { throw XCTSkip("Reserved isolated Mac host required") }
        continueAfterFailure = false; let app = XCUIApplication(); defer { app.terminate() }
        app.launchArguments = ["--team-editor-testing", "--team-editor-reset", "--team-heading-testing", "-appearance", "light"]
        try open(app); let picker = app.descendants(matching: .any).matching(identifier: "taskMoreMenu").firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 12), app.debugDescription); let before = try root(); picker.click()
        XCTAssertTrue(app.menuItems["Heading"].waitForExistence(timeout: 5), app.debugDescription); app.menuItems["Heading"].click()
        func waitType(_ heading: Bool) {
            let changed = expectation(for: NSPredicate { _, _ in (try? self.root())?["is_heading"] as? Bool == heading }, evaluatedWith: nil)
            wait(for: [changed], timeout: 12)
        }
        waitType(true); let after = try root()
        for key in ["title", "description", "user_id", "project_id", "task_generation", "subtasks", "opaque_future"] { XCTAssertEqual(after[key] as? NSObject, before[key] as? NSObject, key) }
        app.buttons["undoTeamHeading"].click(); waitType(false); app.buttons["redoTeamHeading"].click(); waitType(true)
        let final = try saved(), picture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); picture.name = "Mac shared heading autosave and typed Undo"; picture.lifetime = .keepAlways; add(picture)
        app.terminate(); app.launchArguments.removeAll { $0 == "--team-editor-reset" }; try open(app)
        XCTAssertTrue(picker.waitForExistence(timeout: 12)); XCTAssertEqual(try saved() as NSDictionary, final as NSDictionary)
    }
}

extension TeamWorkflowMacUITests {
    @MainActor func testHeadingWorkflowLostReplyColdRetryPreservesTypes() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app, lost: true, headings: true)
        review(app); shot(app, "mac-heading-workflow-review"); create(app)
        XCTAssertTrue(app.staticTexts["sharedWorkflowRecoveryMessage"].waitForExistence(timeout: 12), app.debugDescription)
        let requests = try XCTUnwrap(try state()["workflowRequests"] as? [String:[String:Any]])
        XCTAssertEqual(requests.count, 1)
        let body = try XCTUnwrap(requests.values.first?["_body"] as? [String:Any]); XCTAssertEqual(body["workflow_types_protocol"] as? Int, 1)
        let root = try XCTUnwrap((body["tasks"] as? [[String:Any]])?.first); XCTAssertEqual(root["is_heading"] as? Bool, true)
        let child = try XCTUnwrap((root["subtasks"] as? [[String:Any]])?.first); XCTAssertEqual(child["is_heading"] as? Bool, true)
        let work = try XCTUnwrap((child["subtasks"] as? [[String:Any]])?.first); XCTAssertNil(work["is_heading"]); XCTAssertEqual(work["title"] as? String, "Approve the design")
        app.terminate(); try launch(app, reset: false, headings: true)
        app.buttons["openWorkflowRecoveryFixture"].click()
        let saved = app.buttons["savedTeamWorkflowRequest"]; XCTAssertTrue(saved.waitForExistence(timeout: 10)); saved.click()
        let retry = app.buttons["retrySharedWorkflow"]; XCTAssertTrue(retry.waitForExistence(timeout: 8)); retry.click()
        let confirm = app.buttons.matching(identifier: "confirmSharedWorkflowRetry").firstMatch; XCTAssertTrue(confirm.waitForExistence(timeout: 5)); confirm.click()
        XCTAssertTrue(app.staticTexts["sharedWorkflowSuccess"].waitForExistence(timeout: 12), app.debugDescription)
        let after = try state(); XCTAssertEqual(after["workflowRequests"] as? NSDictionary, requests as NSDictionary); XCTAssertEqual(after["workflowCalls"] as? Int, 2)
        XCTAssertEqual((after["workflowReceipts"] as? [String:[String:Any]])?.values.first?["workflow_types_protocol"] as? Int, 1)
        shot(app, "mac-heading-workflow-original-confirmed")
    }
}

extension TeamWorkflowMacUITests {
    @MainActor func testPrivateHeadingWorkflowLostReplyColdRetryPreservesTypes() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app, lost: true, headings: true)
        let before = try cache(); review(app, personal: true); shot(app, "mac-private-heading-workflow-review"); create(app)
        XCTAssertTrue(app.staticTexts["sharedWorkflowRecoveryMessage"].waitForExistence(timeout: 12), app.debugDescription)
        let requests = try XCTUnwrap(try state()["workflowRequests"] as? [String:[String:Any]])
        XCTAssertEqual(requests.count, 1)
        let body = try XCTUnwrap(requests.values.first?["_body"] as? [String:Any]); XCTAssertEqual(body["workflow_types_protocol"] as? Int, 1)
        XCTAssertEqual((body["source"] as? [String:Any])?["kind"] as? String, "personal")
        let root = try XCTUnwrap((body["tasks"] as? [[String:Any]])?.first); XCTAssertEqual(root["is_heading"] as? Bool, true)
        let child = try XCTUnwrap((root["subtasks"] as? [[String:Any]])?.first); XCTAssertEqual(child["is_heading"] as? Bool, true)
        let work = try XCTUnwrap((child["subtasks"] as? [[String:Any]])?.first); XCTAssertNil(work["is_heading"]); XCTAssertEqual(work["title"] as? String, "Approve the design")
        app.terminate(); try launch(app, reset: false, headings: true)
        app.buttons["openWorkflowRecoveryFixture"].click()
        let saved = app.buttons["savedTeamWorkflowRequest"]; XCTAssertTrue(saved.waitForExistence(timeout: 10)); saved.click()
        let retry = app.buttons["retrySharedWorkflow"]; XCTAssertTrue(retry.waitForExistence(timeout: 8)); retry.click()
        let confirm = app.buttons.matching(identifier: "confirmSharedWorkflowRetry").firstMatch; XCTAssertTrue(confirm.waitForExistence(timeout: 5)); confirm.click()
        XCTAssertTrue(app.staticTexts["sharedWorkflowSuccess"].waitForExistence(timeout: 12), app.debugDescription)
        let after = try state(); XCTAssertEqual(after["workflowRequests"] as? NSDictionary, requests as NSDictionary); XCTAssertEqual(after["workflowCalls"] as? Int, 2)
        XCTAssertEqual((after["workflowReceipts"] as? [String:[String:Any]])?.values.first?["workflow_types_protocol"] as? Int, 1)
        XCTAssertEqual(rows(try cache(), "project_templates"), rows(before, "project_templates")); XCTAssertEqual(rows(try cache(), "tasks"), rows(before, "tasks"))
        shot(app, "mac-private-heading-workflow-original-confirmed")
    }
    @MainActor func testPrivateHeadingReviewBackPreservesSourceAfterRelaunch() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app, headings: true)
        let before = try cache(); review(app, personal: true)
        let back = app.buttons["backSharedWorkflow"]; reveal(back, app: app); back.click()
        XCTAssertTrue(app.buttons["reviewSharedWorkflow"].waitForExistence(timeout: 8)); XCTAssertEqual(try state()["workflowCalls"] as? Int, 0)
        app.terminate(); try launch(app, reset: false, headings: true)
        XCTAssertEqual(rows(try cache(), "project_templates"), rows(before, "project_templates")); XCTAssertEqual(rows(try cache(), "tasks"), rows(before, "tasks"))
        XCTAssertEqual(try state()["workflowCalls"] as? Int, 0)
    }
    @MainActor func testPrivateHeadingMissingWorkspaceSupportExplainsAndCreatesNothing() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app, headings: true, capabilityOff: true)
        let before = try cache(); review(app, personal: true, available: false)
        let message = app.staticTexts["sharedWorkflowMessage"]; XCTAssertTrue(message.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue((message.value as? String ?? message.label).contains("Headings aren’t available in this shared workspace"))
        XCTAssertFalse(app.buttons["createSharedWorkflow"].exists); XCTAssertEqual(try state()["workflowCalls"] as? Int, 0)
        XCTAssertEqual(rows(try cache(), "project_templates"), rows(before, "project_templates"))
        shot(app, "mac-private-heading-workspace-unavailable")
    }
    @MainActor func testHeadingClientGateKeepsDefinitionsAndTransferAvailable() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app, headings: true)
        let before = try cache(); app.buttons["openPrivateWorkflowRunFixture"].click()
        let run = app.buttons["runPrivateTemplateShared"]; XCTAssertTrue(run.waitForExistence(timeout: 10)); XCTAssertFalse(run.isEnabled)
        XCTAssertTrue(app.staticTexts["privateWorkflowHeadingUnavailable"].exists)
        app.terminate(); try launch(app, reset: false, headings: true)
        app.buttons["openTeamTemplateLibraryFixture"].click(); let item = app.buttons["teamTemplate-" + definition]; XCTAssertTrue(item.waitForExistence(timeout: 10)); item.click()
        let copy = app.buttons["copyTeamTemplate"]; XCTAssertTrue(copy.waitForExistence(timeout: 8)); XCTAssertTrue(copy.isEnabled)
        XCTAssertFalse(app.buttons["runTeamTemplate"].isEnabled); XCTAssertTrue(app.staticTexts["teamWorkflowHeadingUnavailable"].exists); XCTAssertTrue(app.buttons["exportTeamTemplate"].isEnabled)
        shot(app, "mac-heading-client-support-unavailable")
        let document = try XCTUnwrap((try state()["items"] as? [[String:Any]])?.first { $0["id"] as? String == self.definition }?["document"] as? NSDictionary)
        copy.click(); let save = app.buttons["saveTeamTemplateCopy"]; XCTAssertTrue(save.waitForExistence(timeout: 8)); save.click()
        XCTAssertTrue(app.buttons["copyTeamTemplate"].waitForExistence(timeout: 10))
        let templates = rows(try cache(), "project_templates") as! [[String:Any]], original = rows(before, "project_templates") as! [[String:Any]]
        let copies = templates.filter { $0["id"] as? String != original.first?["id"] as? String }
        XCTAssertEqual(copies.count, 1); XCTAssertEqual(copies[0]["document"] as? NSDictionary, document)
        XCTAssertEqual(templates.first { $0["id"] as? String == original.first?["id"] as? String } as NSDictionary?, original.first as NSDictionary?)
        XCTAssertEqual(rows(try cache(), "tasks"), rows(before, "tasks")); XCTAssertEqual(try state()["workflowCalls"] as? Int, 0)
        shot(app, "mac-heading-client-private-copy")
    }
}

extension TeamWorkflowMacUITests {
    @MainActor private func definitionReveal(_ control: XCUIElement, _ app: XCUIApplication, towardTop: Bool = false) {
        for _ in 0..<16 {
            if control.exists, control.isHittable { return }
            let surface = app.sheets.count > 0 ? app.sheets.element(boundBy: app.sheets.count - 1) : app.windows.firstMatch
            surface.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: towardTop ? 280 : -280)
        }
        XCTAssertTrue(control.exists && control.isHittable, app.debugDescription)
    }
    @MainActor private func definitionChoose(_ id: String, _ title: String, _ app: XCUIApplication, towardTop: Bool = false) {
        let picker = app.popUpButtons[id]; definitionReveal(picker, app, towardTop: towardTop); picker.click()
        let option = app.menuItems[title].firstMatch; XCTAssertTrue(option.waitForExistence(timeout: 5)); option.click()
    }
    @MainActor private func definitionRows(_ name: String) throws -> [[String:Any]] {
        let value = try cache(); return (value["tables"] as? [String:[[String:Any]]])?[name] ?? []
    }
    @MainActor private func definitionSaved(_ id: String) throws -> [String:Any] {
        try XCTUnwrap(try definitionRows("project_templates").first { $0["id"] as? String == id })
    }
    @MainActor private func definitionPrepareCSV(_ app: XCUIApplication) {
        app.buttons["openSharedTemplateFixture"].click()
        let intake = app.buttons["importWorkflowText"]; definitionReveal(intake, app); intake.click()
        let input = app.textViews["templateImportText"]; XCTAssertTrue(input.waitForExistence(timeout: 8)); input.click()
        input.typeText("Name,Kind,Done\nDesign context,heading,true\n* Ordinary action,task,true")
        let map = app.buttons["mapTemplateCSVText"]; definitionReveal(map, app); map.click()
        definitionChoose("mappedCSVColumn-title", "Name", app); definitionChoose("mappedCSVColumn-type", "Kind", app)
    }
    @MainActor func testCloudCSVHeadingDefinitionCancelSaveAndColdReturn() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app)
        let original = try definitionRows("tasks"), before = try definitionRows("project_templates")
        definitionPrepareCSV(app)
        let review = app.buttons["reviewMappedCSV"]; definitionReveal(review, app); review.click()
        let save = app.buttons["confirmImportTemplate"]; definitionReveal(save, app)
        let cancel = app.buttons["cancelImportTemplateReview"]; definitionReveal(cancel, app); cancel.click()
        XCTAssertEqual(try definitionRows("project_templates") as NSArray, before as NSArray)
        // The intake sheet is dismissed. Reopen it from the current template library.
        let intake = app.buttons["importWorkflowText"]; XCTAssertTrue(intake.waitForExistence(timeout: 8)); intake.click()
        let input = app.textViews["templateImportText"]; XCTAssertTrue(input.waitForExistence(timeout: 8)); input.click(); input.typeText("Name,Kind,Done\nDesign context,heading,true\n* Ordinary action,task,true")
        let map = app.buttons["mapTemplateCSVText"]; definitionReveal(map, app); map.click()
        definitionChoose("mappedCSVColumn-title", "Name", app); definitionChoose("mappedCSVColumn-type", "Kind", app)
        definitionReveal(review, app); review.click(); definitionReveal(save, app); shot(app, "cloud-heading-csv-review"); save.click()
        XCTAssertTrue(intake.waitForExistence(timeout: 10))
        let imported = try XCTUnwrap(try definitionRows("project_templates").first { $0["name"] as? String == "Imported workflow" })
        let document = try XCTUnwrap(imported["document"] as? [String:Any]), tasks = try XCTUnwrap(document["tasks"] as? [[String:Any]])
        XCTAssertEqual(document["version"] as? Int, 2); XCTAssertEqual(tasks[0]["is_heading"] as? Bool, true)
        XCTAssertEqual(tasks[1]["title"] as? String, "* Ordinary action"); XCTAssertNil(tasks[1]["is_heading"])
        XCTAssertTrue(tasks.allSatisfy { $0["completed"] == nil }); XCTAssertEqual(try definitionRows("tasks") as NSArray, original as NSArray)
        let open = app.buttons["workflowTemplate-" + (imported["id"] as! String)]; definitionReveal(open, app); open.click()
        let create = app.buttons["applyWorkflowTemplate"]; definitionReveal(create, app); XCTAssertFalse(create.isEnabled)
        app.terminate(); try launch(app, reset: false)
        XCTAssertEqual(try definitionSaved(imported["id"] as! String) as NSDictionary, imported as NSDictionary)
        XCTAssertEqual(try definitionRows("tasks") as NSArray, original as NSArray)
    }
    @MainActor private func definitionEditTask(_ app: XCUIApplication, id: String = "0") {
        app.buttons["openPrivateWorkflowRunFixture"].click()
        let edit = app.buttons["editTemplateDefinition"]; XCTAssertTrue(edit.waitForExistence(timeout: 8)); edit.click()
        let item = app.buttons["editTemplateTask-" + id]; definitionReveal(item, app); item.click()
        XCTAssertTrue(app.buttons["saveTemplateTask"].waitForExistence(timeout: 8))
    }
    @MainActor func testCloudTemplateHeadingDraftCancelSaveAndColdReturn() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app)
        let original = try definitionRows("tasks"), before = try definitionRows("project_templates")
        definitionEditTask(app); definitionChoose("templateTaskKind", "Heading", app)
        app.buttons["saveTemplateTask"].click(); XCTAssertTrue(app.buttons["saveTemplateDefinition"].waitForExistence(timeout: 8))
        XCTAssertEqual(try definitionRows("project_templates") as NSArray, before as NSArray)
        app.buttons["cancelTemplateDefinition"].click(); let discard = app.windows.buttons.matching(identifier: "Discard changes").firstMatch; XCTAssertTrue(discard.waitForExistence(timeout: 5)); discard.click()
        XCTAssertEqual(try definitionRows("project_templates") as NSArray, before as NSArray)
        app.buttons["editTemplateDefinition"].click(); let task = app.buttons["editTemplateTask-0"]; definitionReveal(task, app); task.click()
        definitionChoose("templateTaskKind", "Heading", app); app.buttons["saveTemplateTask"].click()
        shot(app, "cloud-template-heading-draft"); app.buttons["saveTemplateDefinition"].click()
        let id = try XCTUnwrap(before.first?["id"] as? String), saved = try definitionSaved(id)
        let doc = try XCTUnwrap(saved["document"] as? [String:Any]), root = try XCTUnwrap((doc["tasks"] as? [[String:Any]])?.first)
        XCTAssertEqual(doc["version"] as? Int, 2); XCTAssertEqual(root["is_heading"] as? Bool, true)
        XCTAssertEqual(try definitionRows("tasks") as NSArray, original as NSArray)
        app.terminate(); try launch(app, reset: false); XCTAssertEqual(try definitionSaved(id) as NSDictionary, saved as NSDictionary)
    }
    @MainActor func testNestedTemplateTypeEditPreservesWholeDefinition() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app, headings: true)
        let tasks = try definitionRows("tasks"), before = try XCTUnwrap(try definitionRows("project_templates").first), id = try XCTUnwrap(before["id"] as? String)
        definitionEditTask(app, id: "0.0"); definitionChoose("templateTaskKind", "Task", app)
        app.buttons["saveTemplateTask"].click(); app.buttons["saveTemplateDefinition"].click()
        let saved = try definitionSaved(id), doc = try XCTUnwrap(saved["document"] as? [String:Any]), root = try XCTUnwrap((doc["tasks"] as? [[String:Any]])?.first), child = try XCTUnwrap((root["subtasks"] as? [[String:Any]])?.first)
        XCTAssertEqual(doc["version"] as? Int, 2); XCTAssertEqual(root["is_heading"] as? Bool, true); XCTAssertEqual(child["is_heading"] as? Bool, false)
        XCTAssertEqual((child["subtasks"] as? [[String:Any]])?.first?["title"] as? String, "Approve the design")
        XCTAssertEqual(try definitionRows("tasks") as NSArray, tasks as NSArray)
        app.terminate(); try launch(app, reset: false, headings: true); XCTAssertEqual(try definitionSaved(id) as NSDictionary, saved as NSDictionary)
    }
    @MainActor func testCSVHeadingClientGateStillAllowsOrdinaryMapping() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app)
        let before = try definitionRows("project_templates"), tasks = try definitionRows("tasks")
        definitionPrepareCSV(app); let review = app.buttons["reviewMappedCSV"]; definitionReveal(review, app); review.click()
        let error = app.staticTexts["mappedCSVError"]; definitionReveal(error, app); XCTAssertTrue((error.value as? String ?? error.label).contains("cannot create heading templates"))
        XCTAssertEqual(try definitionRows("project_templates") as NSArray, before as NSArray)
        definitionChoose("mappedCSVColumn-type", "Not copied", app, towardTop: true); definitionReveal(review, app); review.click()
        let save = app.buttons["confirmImportTemplate"]; definitionReveal(save, app); XCTAssertTrue(save.isEnabled)
        shot(app, "client-off-ordinary-csv-review")
        app.buttons["cancelImportTemplateReview"].click(); XCTAssertEqual(try definitionRows("tasks") as NSArray, tasks as NSArray)
    }
    @MainActor func testClientOffTemplateEditsKeepExistingHeadingType() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try launch(app, headings: true)
        let before = try XCTUnwrap(try definitionRows("project_templates").first), id = try XCTUnwrap(before["id"] as? String), tasks = try definitionRows("tasks")
        definitionEditTask(app); let type = app.popUpButtons["templateTaskKind"]; XCTAssertTrue(type.exists); XCTAssertFalse(type.isEnabled)
        let title = app.textFields["templateTaskTitle"]; title.click(); title.typeText(" revised")
        app.buttons["saveTemplateTask"].click(); app.buttons["saveTemplateDefinition"].click()
        let saved = try definitionSaved(id), doc = try XCTUnwrap(saved["document"] as? [String:Any]), root = try XCTUnwrap((doc["tasks"] as? [[String:Any]])?.first)
        XCTAssertEqual(doc["version"] as? Int, 2); XCTAssertEqual(root["is_heading"] as? Bool, true); XCTAssertTrue((root["title"] as? String ?? "").contains("revised"))
        XCTAssertEqual(try definitionRows("tasks") as NSArray, tasks as NSArray)
        app.terminate(); try launch(app, reset: false, headings: true); XCTAssertEqual(try definitionSaved(id) as NSDictionary, saved as NSDictionary)
    }
}

extension SharedHeadingNativeTests {
    private func personalStateFile() -> URL {
        URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/" + bundle + "/Data/Library/Application Support/TaskfoldPersonalHeadingNativeFixture-workflowteststeameditbridge.json")
    }
    private func personalState() throws -> [String: Any] { try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: personalStateFile())) as? [String: Any]) }
    private func personalCachedSupport() throws -> Int? {
        let cache = try saved()
        return (((cache["teamWorkspace"] as? [String: Any])?["boundary"] as? [String: Any])?["raw"] as? [String: Any])?["personal_task_types_protocol"] as? Int
    }
    private func personalDelivered(_ attempts: Int) throws -> Bool {
        let cache = try saved(), state = try personalState()
        return (cache["pending"] as? [Any])?.isEmpty == true && (state["attempts"] as? [Any])?.count == attempts
    }
    private func personalUnconfirmed(_ attempts: Int) throws -> Bool {
        let cache = try saved(), state = try personalState()
        return (cache["pending"] as? [Any])?.count == 1 && (state["attempts"] as? [Any])?.count == attempts
    }
    private func personalPaused(_ attempts: Int) throws -> Bool {
        let cache = try saved(), state = try personalState(), support = try personalCachedSupport()
        return (cache["pending"] as? [Any])?.count == 1 && support == 0 && (state["attempts"] as? [Any])?.count == attempts
    }
    @MainActor private func personalWait(_ condition: @escaping () throws -> Bool) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (try? condition()) == true }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
    }
    @MainActor private func personalStart(_ app: XCUIApplication, reset: Bool = true, lost: Bool = false, unsupported: Bool = false) throws {
        guard [bundle + ".runner", bundle + ".runner.xctrunner"].contains(Bundle(for: Self.self).bundleIdentifier ?? "") else { throw XCTSkip("Reserved isolated Mac host required") }
        continueAfterFailure = false
        app.launchArguments = ["--team-editor-testing", "--team-heading-testing", "--personal-heading-testing", "-appearance", "light"] + (reset ? ["--team-editor-reset"] : []) + (lost ? ["--personal-heading-lose-reply"] : []) + (unsupported ? ["--personal-heading-capability-off"] : [])
        try open(app); XCTAssertTrue(app.descendants(matching: .any)["taskTitle"].waitForExistence(timeout: 15), app.debugDescription)
    }
    @MainActor private func personalChooseHeading(_ app: XCUIApplication, pause: Bool = false) throws {
        if pause { app.buttons["pausePersonalHeadingSupport"].click() }
        let picker = app.descendants(matching: .any)["taskMoreMenu"]; XCTAssertTrue(picker.waitForExistence(timeout: 8)); picker.click()
        XCTAssertTrue(app.menuItems["Heading"].waitForExistence(timeout: 5)); app.menuItems["Heading"].click()
    }
    @MainActor func testPersonalHeadingLostReplyPauseColdExactRetry() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try personalStart(app, lost: true)
        let before = try root(); try personalChooseHeading(app)
        personalWait { try self.personalUnconfirmed(1) }
        let state = try personalState(), queued = try XCTUnwrap((try saved()["pending"] as? [[String: Any]])?.first)
        XCTAssertNil(queued["teamTaskScope"]); XCTAssertEqual(state["transitions"] as? Int, 1); XCTAssertEqual(try root()["is_heading"] as? Bool, true)
        app.terminate(); try personalStart(app, reset: false)
        personalWait { try self.personalPaused(1) }
        app.buttons["restorePersonalHeadingSupport"].click(); app.terminate(); try personalStart(app, reset: false)
        personalWait { try self.personalDelivered(2) }
        let after = try root(), final = try personalState(), attempts = try XCTUnwrap(final["attempts"] as? [[String: Any]])
        XCTAssertEqual(attempts[0] as NSDictionary, attempts[1] as NSDictionary); XCTAssertEqual(final["transitions"] as? Int, 1); XCTAssertEqual(after["completion_version"] as? Int, 1)
        for key in ["title", "description", "subtasks", "task_generation", "user_id", "project_id", "opaque_future"] { XCTAssertEqual(after[key] as? NSObject, before[key] as? NSObject, key) }
        let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); image.name = "Mac personal heading original response confirmed after cold retry"; image.lifetime = .keepAlways; add(image)
    }
    @MainActor func testPersonalHeadingMissingSupportBeforeAutosaveKeepsVisibleQueue() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try personalStart(app); try personalChooseHeading(app, pause: true)
        personalWait { (try self.saved()["pending"] as? [Any])?.count == 1 }
        app.terminate(); try personalStart(app, reset: false)
        personalWait { try self.personalPaused(0) }
        XCTAssertEqual(try root()["is_heading"] as? Bool, true)
        app.buttons["restorePersonalHeadingSupport"].click(); app.terminate(); try personalStart(app, reset: false)
        personalWait { try self.personalDelivered(1) }
        XCTAssertEqual(try personalState()["transitions"] as? Int, 1); XCTAssertEqual(try root()["is_heading"] as? Bool, true)
    }
    @MainActor func testPersonalHeadingUnsupportedServiceKeepsOrdinaryEditing() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try personalStart(app, unsupported: true)
        let before = try root(); let kindMenu = app.descendants(matching: .any)["taskMoreMenu"]; if kindMenu.waitForExistence(timeout: 5) { kindMenu.click(); XCTAssertFalse(app.menuItems["Heading"].exists); app.typeKey(.escape, modifierFlags: []) }
        let title = app.textFields["taskTitle"]; XCTAssertTrue(title.exists); title.click(); title.typeKey("a", modifierFlags: .command); title.typeText("Personal heading proof revised"); title.typeKey(.tab, modifierFlags: [])
        personalWait { try self.personalDelivered(1) }
        XCTAssertEqual(try root()["title"] as? String, "Personal heading proof revised"); XCTAssertTrue(try root()["is_heading"] is NSNull)
        XCTAssertEqual(try root()["description"] as? String, before["description"] as? String); XCTAssertEqual(try personalState()["transitions"] as? Int, 0)
    }
}


extension SharedHeadingNativeTests {
    @MainActor private func workflowDismissAlert(_ app: XCUIApplication, containing message: String) {
        let alert = app.sheets.matching(NSPredicate(format: "label == %@", "alert")).firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), app.debugDescription)
        let warning = alert.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", message, message)).firstMatch
        XCTAssertTrue(warning.exists, "The actual Cocoa warning must contain the expected message")
        alert.buttons["OK"].click()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: alert)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
    }
    private func workflowPeerFile() throws -> URL { return personalStateFile().deletingLastPathComponent().appendingPathComponent("TaskfoldWorkflowUndoNativeFixture-workflowteststeameditbridge.json") }
    private func workflowPeer() throws -> [String: Any] { try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: workflowPeerFile())) as? [String: Any]) }
    private func workflowCache() throws -> [String: Any] { return try saved() }
    private func workflowRows() throws -> [String: [[String: Any]]] { try XCTUnwrap(workflowPeer()["rows"] as? [String: [[String: Any]]]) }
    @MainActor private func workflowWait(_ condition: @escaping () throws -> Bool) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (try? condition()) == true }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 25), .completed)
    }
    @MainActor private func workflowStart(_ app: XCUIApplication, reset: Bool = true, lost: Bool = false, hold: Bool = false, scale: Int? = nil, scaleProof: String? = nil, localHistory: Bool = false, failSave: Bool = false, staleHistory: Bool = false, localPreparation: Bool = false, rejectProjection: Bool = false) throws {
        guard [bundle + ".runner", bundle + ".runner.xctrunner"].contains(Bundle(for: Self.self).bundleIdentifier ?? "") else { throw XCTSkip("Reserved isolated Mac host required") }
        continueAfterFailure = false
        app.launchArguments = ["--team-editor-testing", "--team-heading-testing", "--personal-heading-testing", "--personal-workflow-undo-testing", "-appearance", "light"] + (reset ? ["--team-editor-reset"] : []) + (lost ? ["--workflow-undo-lose-reply"] : []) + (hold ? ["--workflow-preparation-hold"] : []) + (scale.map { ["--workflow-commit-scale", "--workflow-commit-count=\($0)"] } ?? []) + (scaleProof.map { ["--workflow-commit-proof=\($0)"] } ?? []) + (localHistory ? ["--workflow-local-history-scale"] : []) + (failSave ? ["--workflow-local-history-fail-save"] : [])
        if staleHistory { app.launchArguments.append("--workflow-history-change-source") }
        if rejectProjection { app.launchArguments.append("--workflow-reject-prepared-projection") }
        if localPreparation { app.launchArguments.append("--workflow-local-preparation-testing") }
        try open(app)
        XCTAssertTrue(app.buttons["openNativeWorkflow"].waitForExistence(timeout: 15), app.debugDescription)
        workflowWait { try self.workflowCachedSupport() == 1 || !reset }
        let authoring = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND (label == %@ OR value == %@)", "nativeHeadingAuthoringState", "Heading authoring ready", "Heading authoring ready")).firstMatch
        XCTAssertTrue(authoring.waitForExistence(timeout: 8), "Prepare this reserved host with --headings before running heading workflow acceptance")
    }
    private func workflowCachedSupport() throws -> Int? {
        let cache = try workflowCache()
        return (((cache["teamWorkspace"] as? [String: Any])?["boundary"] as? [String: Any])?["raw"] as? [String: Any])?["personal_workflow_undo_protocol"] as? Int
    }
    @MainActor private func workflowCreate(_ app: XCUIApplication) throws {
        app.buttons["openNativeWorkflow"].click()
        let create = app.buttons["applyWorkflowTemplate"]

        XCTAssertTrue(create.waitForExistence(timeout: 8), app.debugDescription); create.click()
        workflowWait { try self.workflowSettled(tasks: 3, attempts: 0) }
        let rows = try workflowRows()
        XCTAssertEqual(rows["projects"]?.count, 2); XCTAssertEqual(rows["sections"]?.count, 1); XCTAssertEqual(rows["labels"]?.count, 1); XCTAssertEqual(rows["view_orders"]?.count, 2)
        let heading = try XCTUnwrap(rows["tasks"]?.first { $0["title"] as? String == "Design instructions" })
        XCTAssertEqual(heading["is_heading"] as? Bool, true)
        XCTAssertEqual(heading["description"] as? String, "Keep the layout readable.\nCheck contrast and spacing.")
        XCTAssertEqual((heading["subtasks"] as? [[String: Any]])?.first?["title"] as? String, "Approve the layout")
    }
    private func workflowSettled(tasks: Int, attempts: Int) throws -> Bool {
        let cache = try workflowCache(), peer = try workflowPeer(), remote = try workflowRows()
        guard (cache["pending"] as? [Any])?.isEmpty == true, (peer["attempts"] as? [Any])?.count == attempts,
              remote["tasks"]?.count == tasks, let local = cache["tables"] as? [String: [[String: Any]]] else { return false }
        for table in ["projects", "sections", "labels", "tasks", "view_orders", "project_templates"] {
            let expected = Dictionary((remote[table] ?? []).map { ($0["id"] as! String, $0 as NSDictionary) }, uniquingKeysWith: { a, _ in a })
            let actual = Dictionary((local[table] ?? []).map { ($0["id"] as! String, $0 as NSDictionary) }, uniquingKeysWith: { a, _ in a })
            if expected as NSDictionary != actual as NSDictionary { return false }
        }
        return true
    }
    @MainActor func testPrivateWorkflowNativeCreateUndoRedoAndColdReturn() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try workflowStart(app); try workflowCreate(app)
        let first = try workflowRows()
        app.buttons["undoNativeWorkflow"].click(); workflowWait { try self.workflowSettled(tasks: 1, attempts: 1) }
        XCTAssertEqual(try workflowPeer()["transitions"] as? Int, 1)
        app.buttons["redoNativeWorkflow"].click(); workflowWait { try self.workflowSettled(tasks: 3, attempts: 1) }
        let restored = try workflowRows()
        for table in ["projects", "sections", "labels", "tasks", "view_orders"] {
            XCTAssertEqual(Set((first[table] ?? []).compactMap { $0["id"] as? String }), Set((restored[table] ?? []).compactMap { $0["id"] as? String }))
        }
        for old in first["tasks"] ?? [] where old["title"] as? String != "Personal heading proof" {
            let current = try XCTUnwrap(restored["tasks"]?.first { $0["id"] as? String == old["id"] as? String })
            XCTAssertNotEqual(current["task_generation"] as? String, old["task_generation"] as? String)
            for key in ["title", "description", "subtasks", "labels", "is_heading", "project_id", "section_id"] { XCTAssertEqual(current[key] as? NSObject, old[key] as? NSObject, key) }
        }
        app.buttons["undoNativeWorkflow"].click(); workflowWait { try self.workflowSettled(tasks: 1, attempts: 2) }
        app.buttons["redoNativeWorkflow"].click(); workflowWait { try self.workflowSettled(tasks: 3, attempts: 2) }
        let final = try workflowRows(); app.terminate(); try workflowStart(app, reset: false)
        workflowWait { try self.workflowSettled(tasks: 3, attempts: 2) }; XCTAssertEqual(try workflowRows() as NSDictionary, final as NSDictionary)
        let picture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); picture.name = "Private workflow restored after cold return"; picture.lifetime = .keepAlways; add(picture)
    }
    @MainActor func testPrivateWorkflowNativeLostUndoReplyPausesAndRetriesExactly() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try workflowStart(app, lost: true); try workflowCreate(app)
        app.buttons["undoNativeWorkflow"].click()
        workflowWait { let cache = try self.workflowCache(), peer = try self.workflowPeer(); return (cache["pending"] as? [Any])?.count == 1 && (peer["attempts"] as? [Any])?.count == 1 }
        let first = try XCTUnwrap((try workflowPeer()["attempts"] as? [[String: Any]])?.first)
        let pending = try XCTUnwrap((try workflowCache()["pending"] as? [[String: Any]])?.first)
        XCTAssertEqual(pending["method"] as? String, "WORKFLOW_UNDO")
        app.terminate(); try workflowStart(app, reset: false)
        workflowWait { try self.workflowCachedSupport() == 0 && (self.workflowCache()["pending"] as? [Any])?.count == 1 }
        XCTAssertEqual((try workflowPeer()["attempts"] as? [Any])?.count, 1)
        app.buttons["restoreNativeWorkflowSupport"].click()
        workflowWait { try self.workflowSettled(tasks: 1, attempts: 2) }
        XCTAssertEqual((try workflowPeer()["attempts"] as? [[String: Any]])?.last as NSDictionary?, first as NSDictionary)
        XCTAssertEqual(try workflowPeer()["transitions"] as? Int, 1)
        XCTAssertEqual((try workflowPeer()["receipts"] as? [String: Any])?.count, 1)
    }
    @MainActor func testPrivateWorkflowNativeIncomingWorkRefusesWholeUndo() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try workflowStart(app); try workflowCreate(app)
        let first = try workflowRows(); app.buttons["addIncomingWorkflowTask"].click(); app.buttons["undoNativeWorkflow"].click()
        workflowWait { try self.workflowSettled(tasks: 4, attempts: 1) }
        XCTAssertEqual(try workflowPeer()["transitions"] as? Int, 0)
        let after = try workflowRows()
        for (table, rows) in first { for row in rows { XCTAssertEqual(after[table]?.first { $0["id"] as? String == row["id"] as? String } as NSDictionary?, row as NSDictionary) } }
        let incoming = app.textNamed("Later incoming work")
        for _ in 0..<4 { if incoming.exists && incoming.isHittable { break }; app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -350) }
        XCTAssertTrue(incoming.waitForExistence(timeout: 5)); XCTAssertTrue(incoming.isHittable)
        let picture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); picture.name = "Refused workflow Undo preserves incoming work"; picture.lifetime = .keepAlways; add(picture)
        app.terminate(); try workflowStart(app, reset: false); workflowWait { try self.workflowSettled(tasks: 4, attempts: 1) }
    }

    @MainActor private func workflowBeginHeldPreparation(_ app: XCUIApplication) {
        app.buttons["openNativeWorkflow"].click()
        let create = app.buttons["applyWorkflowTemplate"]
        XCTAssertTrue(create.waitForExistence(timeout: 8)); create.click()
        XCTAssertTrue(app.buttons["cancelWorkflowPreparation"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(create.isEnabled, "One preparation must not start duplicate runs")
        XCTAssertTrue(app.staticTexts["workflowPreparationStatus"].exists)
    }
    @MainActor private func workflowAssertNoLateSave(cache: [String: Any], remote: [String: [[String: Any]]]) throws {
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let current = try? self.workflowCache(), let peer = try? self.workflowRows() else { return true }
            return current as NSDictionary != cache as NSDictionary || peer as NSDictionary != remote as NSDictionary
        }, object: nil)
        changed.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 12), .completed, "Cancelled preparation must not save after its worker returns")
        XCTAssertEqual(try workflowCache() as NSDictionary, cache as NSDictionary)
        XCTAssertEqual(try workflowRows() as NSDictionary, remote as NSDictionary)
    }
    @MainActor func testPrivateWorkflowNativePreparationCancelKeepsWorkspaceAndCanRetry() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try workflowStart(app, hold: true)
        let before = try workflowCache(), remote = try workflowRows()
        workflowBeginHeldPreparation(app)
        let picture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); picture.name = "Cancellable workflow preparation"; picture.lifetime = .keepAlways; add(picture)
        app.buttons["cancelWorkflowPreparation"].click()
        XCTAssertTrue(app.buttons["applyWorkflowTemplate"].isEnabled)
        try workflowAssertNoLateSave(cache: before, remote: remote)
        app.buttons["Done"].firstMatch.click()
        try workflowCreate(app)
    }
    @MainActor func testPrivateWorkflowNativePreparationDismissKeepsWorkspaceAfterColdReturn() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try workflowStart(app, hold: true)
        let before = try workflowCache(), remote = try workflowRows()
        workflowBeginHeldPreparation(app)
        app.buttons["Done"].firstMatch.click()
        XCTAssertTrue(app.buttons["openNativeWorkflow"].waitForExistence(timeout: 5))
        try workflowAssertNoLateSave(cache: before, remote: remote)
        app.terminate(); try workflowStart(app, reset: false)
        XCTAssertEqual(try workflowCache() as NSDictionary, before as NSDictionary)
        XCTAssertEqual(try workflowRows() as NSDictionary, remote as NSDictionary)
    }

    @MainActor private func workflowMeasureCommit(count: Int, localHistory: Bool = false, failSave: Bool = false, staleHistory: Bool = false, rejectProjection: Bool = false) throws {
        let app = XCUIApplication()
        defer {
            if app.state != .notRunning && app.buttons["restoreScaleFixture"].exists && app.buttons["restoreScaleFixture"].isEnabled { app.buttons["restoreScaleFixture"].click() }
            app.terminate()
        }
        let proof = UUID().uuidString.lowercased()
        try workflowStart(app, scale: count, scaleProof: proof, localHistory: localHistory, failSave: failSave, staleHistory: staleHistory, rejectProjection: rejectProjection)
        let file = personalStateFile().deletingLastPathComponent().appendingPathComponent("TaskfoldTeamLibraryNativeFixture-workflowteststeameditbridge/commit-scale-\(proof).json")
        let initial = try XCTUnwrap((try workflowCache())["tables"] as? [String: [[String: Any]]])
        app.activate()
        let measure = app.buttons["measureWorkflowCommit"]
        XCTAssertTrue(measure.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(measure.isHittable, app.debugDescription)
        measure.click()
        // A successful UI event must actually enter the measurement action.
        // Otherwise a foreground-window interruption looks like a slow save.
        let started = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.buttons["restoreScaleFixture"].exists && app.buttons["restoreScaleFixture"].isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [started], timeout: 10), .completed, "The measurement action did not start; no save result is expected")
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: file.path) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 180), .completed)
        let data = try Data(contentsOf: file), value = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let receipt = XCTAttachment(data: data, uniformTypeIdentifier: "public.json"); receipt.name = "Workflow commit scale \(count)"; receipt.lifetime = .keepAlways; add(receipt)
        XCTAssertEqual(value["proof"] as? String, proof)
        XCTAssertEqual(value["normalizationSetupUsed"] as? Bool, !localHistory || staleHistory, "Only an exactly admitted worker bypasses ordinary normalization setup")
        XCTAssertNil(value["widgetError"], "Native widget publication failed: \(value["widgetError"] ?? "unknown")")
        if localHistory {
            XCTAssertEqual(value["preparedLocalHistoryUsed"] as? Bool, !staleHistory && !rejectProjection)
            XCTAssertEqual(value["preparedProjectionUsed"] as? Bool, !staleHistory && !rejectProjection)
            XCTAssertEqual(value["preparedValidationUsed"] as? Bool, !staleHistory)
            XCTAssertEqual(value["preparedNormalizationUsed"] as? Bool, !staleHistory)
            XCTAssertEqual(value["preparedUndoUsed"] as? Bool, !staleHistory)
            XCTAssertEqual(value["preparedEncodingUsed"] as? Bool, !staleHistory && !failSave && !rejectProjection)
            XCTAssertGreaterThan(value["mainActorPreparationPulses"] as? Int ?? 0, 0)
            XCTAssertEqual(value["sourceEditPreserved"] as? Bool, true)
        }
        if failSave {
            XCTAssertTrue(localHistory)
            XCTAssertEqual(value["saved"] as? Bool, false)
            XCTAssertFalse((value["error"] as? String ?? "").isEmpty)
            XCTAssertEqual(value["tasks"] as? Int, 1)
            XCTAssertEqual(value["pending"] as? Int, 0)
            XCTAssertEqual(value["undoCommands"] as? Int, 0)
            XCTAssertEqual(value["rootHistoryCount"] as? Int, 100)
            XCTAssertEqual(value["nodeHistoryCount"] as? Int, 200)
            XCTAssertEqual(value["priorRootHistoryPreserved"] as? Bool, true)
            XCTAssertEqual(value["priorNodeHistoryPreserved"] as? Bool, true)
            let file = personalStateFile().deletingLastPathComponent().appendingPathComponent("Taskfold/local.json")
            let cache = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            let tables = try XCTUnwrap(cache["tables"] as? [String: [[String: Any]]])
            XCTAssertEqual(tables["tasks"]?.count, 1)
            XCTAssertEqual(tables["task_activity"]?.count, 100)
            XCTAssertEqual(tables["task_node_activity"]?.count, 200)
            XCTAssertEqual((cache["pending"] as? [Any])?.count, 0)
            return
        }
        XCTAssertEqual(value["saved"] as? Bool, true, String(decoding: data, as: UTF8.self))
        XCTAssertEqual(value["commands"] as? Int, count * 4 + 1)
        XCTAssertEqual(value["tasks"] as? Int, count + (initial["tasks"]?.count ?? 0))
        XCTAssertEqual(value["pending"] as? Int, localHistory ? 0 : count * 4 + 1)
        XCTAssertEqual(value["undoCommands"] as? Int, 1)
        let localFile = personalStateFile().deletingLastPathComponent().appendingPathComponent("Taskfold/local.json")
        let cache = localHistory ? try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: localFile)) as? [String: Any]) : try workflowCache()
        let tables = try XCTUnwrap(cache["tables"] as? [String: [[String: Any]]])
        if localHistory { XCTAssertEqual(tables["projects"]?.count, 1) }
        for table in ["tasks", "sections", "labels", "view_orders"] { XCTAssertEqual(tables[table, default: []].count, count + (localHistory ? (table == "tasks" ? 1 : 0) : (initial[table]?.count ?? 0)), table) }
        XCTAssertEqual(value["taskRevisionDelta"] as? Int, count == 0 ? 0 : 1, "Publish changed task rows once; project-only runs leave the task source unchanged")
        XCTAssertEqual(value["widgetIdle"] as? Bool, true)
        XCTAssertEqual(value["widgetAccount"] as? String, localHistory ? "local" : "ec240000-0000-4000-8000-000000000001")
        if localHistory {
            XCTAssertEqual(value["localHistory"] as? Bool, true)
            XCTAssertEqual(value["priorRootHistoryPreserved"] as? Bool, true)
            XCTAssertEqual(value["priorNodeHistoryPreserved"] as? Bool, true)
            XCTAssertEqual(value["rootHistoryCount"] as? Int, count + 100)
            XCTAssertEqual(value["nodeHistoryCount"] as? Int, 200)
            XCTAssertEqual(tables["task_activity"]?.count, count + 100)
            XCTAssertEqual(tables["task_node_activity"]?.count, 200)
            XCTAssertEqual((cache["pending"] as? [Any])?.count, 0)
            if count == 1000 {
                app.buttons["undoNativeWorkflow"].click()
                workflowWait {
                    guard let data = try? Data(contentsOf: localFile),
                          let current = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let rows = current["tables"] as? [String: [[String: Any]]] else { return false }
                    return rows["tasks"]?.count == 1 && (current["pending"] as? [Any])?.isEmpty == true &&
                        rows["task_activity"]?.count == count + 100 && rows["task_node_activity"]?.count == 200
                }
            }
        }
        XCTAssertEqual(value["widgetLists"] as? Int, count + 1, "Background publication must retain all label/project lists")
    }
    @MainActor func testPrivateWorkflowNativeBackgroundWidgetFencesAndRecovery() throws {
        let app = XCUIApplication(); defer { app.terminate() }
        let proof = UUID().uuidString.lowercased()
        try workflowStart(app, scale: 1000, scaleProof: proof)
        let file = personalStateFile().deletingLastPathComponent().appendingPathComponent("TaskfoldTeamLibraryNativeFixture-workflowteststeameditbridge/WidgetPublicationChecks/\(proof)/result.json")
        app.buttons["checkBackgroundWidgets"].click()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: file.path) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 45), .completed)
        let data = try Data(contentsOf: file)
        let checks = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Bool], String(decoding: data, as: UTF8.self))
        XCTAssertEqual(checks.count, 5)
        XCTAssertTrue(checks.values.allSatisfy { $0 }, String(decoding: data, as: UTF8.self))
        let evidence = XCTAttachment(data: data, uniformTypeIdentifier: "public.json"); evidence.name = "Background widget fences"; evidence.lifetime = .keepAlways; add(evidence)
    }
    @MainActor func testPrivateWorkflowNativeCommitScale1000PublishesOnce() throws { try workflowMeasureCommit(count: 1000) }
    @MainActor func testPrivateWorkflowNativeCommitScale5000PublishesOnce() throws { try workflowMeasureCommit(count: 5000) }
    @MainActor func testPrivateWorkflowNativeLocalHistory1000PublishesOnce() throws { try workflowMeasureCommit(count: 1000, localHistory: true) }
    @MainActor func testPrivateWorkflowNativeLocalHistory5000PublishesOnce() throws { try workflowMeasureCommit(count: 5000, localHistory: true) }
    @MainActor func testPrivateWorkflowNativeRejectedProjectionReplaysEveryOrdinaryRow() throws { try workflowMeasureCommit(count: 1000, localHistory: true, rejectProjection: true) }
    @MainActor func testPrivateWorkflowNativeRejectedProjectOnlyProjectionCreatesItsProject() throws { try workflowMeasureCommit(count: 0, localHistory: true, rejectProjection: true) }

    @MainActor func testPrivateWorkflowActualLocalViewUsesPreparedHistoryAndUndo() throws {
        let app = XCUIApplication()
        defer {
            if app.state != .notRunning && app.buttons["restoreLocalWorkflowFixture"].exists { app.buttons["restoreLocalWorkflowFixture"].click() }
            app.terminate()
        }
        try workflowStart(app, localPreparation: true)
        app.buttons["prepareLocalWorkflow"].click()
        let ready = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND (label == %@ OR value == %@)", "localWorkflowFixtureState", "Local workflow ready", "Local workflow ready")).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 10), app.debugDescription)
        let file = (personalStateFile()).deletingLastPathComponent().appendingPathComponent("Taskfold/local.json")
        func cache() throws -> [String: Any] { try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]) }
        let before = try cache()
        app.buttons["openNativeWorkflow"].click()
        let create = app.buttons["applyWorkflowTemplate"]
        if !create.waitForExistence(timeout: 8) {
            let image = XCTAttachment(screenshot: app.screenshot()); image.name = "Local workflow presentation"; image.lifetime = .keepAlways; add(image)
            XCTFail(app.debugDescription); return
        }
        app.buttons["applyWorkflowTemplate"].click()
        let used = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND (label == %@ OR value == %@)", "preparedHistoryState", "Prepared history used", "Prepared history used")).firstMatch
        XCTAssertTrue(used.waitForExistence(timeout: 15), app.debugDescription)
        let saved = try cache(), tables = try XCTUnwrap(saved["tables"] as? [String: [[String: Any]]])
        XCTAssertEqual(tables["tasks"]?.count, 2); XCTAssertEqual(tables["projects"]?.count, 2)
        XCTAssertEqual(tables["task_activity"]?.count, 2); XCTAssertEqual(tables["task_node_activity"]?.count, 1)
        XCTAssertEqual((saved["pending"] as? [Any])?.count, 0)
        app.buttons["undoNativeWorkflow"].click()
        workflowWait { try ((cache()["tables"] as? [String: [[String: Any]]])?["tasks"] ?? []).isEmpty }
        let undone = try cache(), original = try XCTUnwrap(before["tables"] as? [String: [[String: Any]]]), current = try XCTUnwrap(undone["tables"] as? [String: [[String: Any]]])
        XCTAssertEqual(current["project_templates"] as? NSArray, original["project_templates"] as? NSArray)
        XCTAssertEqual((undone["pending"] as? [Any])?.count, 0)
    }
    @MainActor func testPrivateWorkflowNativePreparedHistoryRejectsChangedSource() throws { try workflowMeasureCommit(count: 1000, localHistory: true, staleHistory: true) }
    @MainActor func testPrivateWorkflowNativeLocalHistoryFailureKeepsSavedHistory() throws { try workflowMeasureCommit(count: 1000, localHistory: true, failSave: true) }

    @MainActor func testPrivateWorkflowNativeSaveFailureRestoresPresentationAndRetries() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try workflowStart(app)
        let before = try workflowCache(), remote = try workflowRows()
        app.buttons["failNativeWorkflowSave"].click(); app.buttons["openNativeWorkflow"].click()
        let create = app.buttons["applyWorkflowTemplate"]
        XCTAssertTrue(create.waitForExistence(timeout: 8)); create.click()
        let alert = app.sheets.matching(NSPredicate(format: "label == %@", "alert")).firstMatch
        if alert.exists { workflowDismissAlert(app, containing: "could not be saved") }
        else {
            let warnings = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", "could not be saved", "could not be saved"))
            for _ in 0..<5 {
                if warnings.allElementsBoundByIndex.contains(where: { $0.isHittable }) { break }
                app.sheets.firstMatch.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -300)
            }
            XCTAssertTrue(warnings.allElementsBoundByIndex.contains(where: { $0.isHittable }), "The failed save must show a readable message in the workflow sheet")
        }
        XCTAssertEqual(try workflowCache() as NSDictionary, before as NSDictionary)
        XCTAssertEqual(try workflowRows() as NSDictionary, remote as NSDictionary)
        create.click()
        workflowWait { try self.workflowSettled(tasks: 3, attempts: 0) }
        XCTAssertTrue(app.buttons["openNativeWorkflow"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["applyWorkflowTemplate"].exists, "The successful retry must close the creation sheet")
        let visible = app.textNamed("Design instructions")
        for _ in 0..<5 { if visible.exists && visible.isHittable { break }; app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -300) }
        XCTAssertTrue(visible.exists && visible.isHittable, "The successful retry must refresh the actual task list")
    }

    @MainActor func testPrivateWorkflowNativeOversizeRefusalRollsBackBeforeSave() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try workflowStart(app)
        let before = try workflowCache(), remote = try workflowRows()
        app.buttons["oversizedNativeWorkflow"].click()
        workflowDismissAlert(app, containing: "too large to create")
        XCTAssertEqual(try workflowCache() as NSDictionary, before as NSDictionary)
        XCTAssertEqual(try workflowRows() as NSDictionary, remote as NSDictionary)
        XCTAssertFalse(app.buttons["undoNativeWorkflow"].isEnabled)
        app.terminate(); try workflowStart(app, reset: false)
        XCTAssertEqual(try workflowCache() as NSDictionary, before as NSDictionary)
    }

    @MainActor func testPrivateWorkflowNativeUnsupportedUndoPreservesWorkspace() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try workflowStart(app); try workflowCreate(app)
        let first = try workflowRows(); app.buttons["pauseNativeWorkflowSupport"].click()
        workflowWait { try self.workflowCachedSupport() == 0 }
        app.buttons["undoNativeWorkflow"].click()
        workflowDismissAlert(app, containing: "safely undo workflows")
        XCTAssertTrue(try workflowSettled(tasks: 3, attempts: 0)); XCTAssertEqual(try workflowRows() as NSDictionary, first as NSDictionary)
        app.buttons["restoreNativeWorkflowSupport"].click(); workflowWait { try self.workflowCachedSupport() == 1 }
        app.buttons["undoNativeWorkflow"].click(); workflowWait { try self.workflowSettled(tasks: 1, attempts: 1) }
    }
}

extension TaskfoldMacUITests {
    @MainActor private func noteProofTables() throws -> NSDictionary { try outputTables() }
    @MainActor private func noteProofCache() throws -> NSDictionary {
        let file = URL(fileURLWithPath: "/Users/" + NSUserName()).appendingPathComponent("Library/Containers/com.dbakp.taskfold.mac.workflowteststeameditbridge/Data/Library/Application Support/Taskfold/ui-testing.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary)
    }
    @MainActor private func noteProofTask() throws -> [String: Any] {
        let tables = try noteProofTables()
        return try XCTUnwrap((tables["tasks"] as? [[String: Any]])?.first { $0["title"] as? String == "Prepare workflow brief" })
    }
    @MainActor private func noteProofWait(_ condition: @escaping () throws -> Bool) {
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (try? condition()) == true }, object: nil)], timeout: 12), .completed)
    }
    @MainActor private func noteProofOpen(_ app: XCUIApplication) {
        let today = app.textNamed("Today").firstMatch
        XCTAssertTrue(today.waitForExistence(timeout: 15)); today.click()
        let row = app.staticTexts["title-f1810000-0000-4000-8000-000000000001"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription); row.click(); app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.textViews["taskDescription"].waitForExistence(timeout: 8), app.debugDescription)
    }
    @MainActor private func noteProofStart(_ app: XCUIApplication, flags: [String] = []) throws {
        guard ["com.dbakp.taskfold.mac.workflowteststeameditbridge.runner", "com.dbakp.taskfold.mac.workflowteststeameditbridge.runner.xctrunner"].contains(Bundle.main.bundleIdentifier ?? "") else { throw XCTSkip("Reserved isolated host required") }
        continueAfterFailure = false
        app.launchArguments = ["--uitesting", "--workflow-fixture", "--task-heading-fixture", "-localMode", "YES", "-appearance", "light"] + flags
        try launchHeadingWorkspace(app); noteProofOpen(app)
        XCTAssertEqual(app.textViews["taskDescription"].value as? String, "Keep the original notes.")
    }
    @MainActor private func noteProofFormat(_ app: XCUIApplication) -> XCUIElement {
        // "Format notes…" is in the inspector's "⋯" menu (the "Aa" chip is gone).
        let menu = app.descendants(matching: .any)["taskMoreMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5)); menu.click()
        let button = app.menuItems["openNoteFormatting"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5)); button.click()
        let editor = app.textViews["noteFormatText"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(editor.value as? String, "Keep the original notes.")
        return editor
    }
    @MainActor private func noteProofAssertOnlyDescription(_ expected: String, before: NSDictionary) throws {
        let after = try noteProofTables(), oldTasks = try XCTUnwrap(before["tasks"] as? [[String: Any]])
        var normalized = try XCTUnwrap(after as? [String: Any]), tasks = try XCTUnwrap(after["tasks"] as? [[String: Any]])
        let index = try XCTUnwrap(tasks.firstIndex { $0["title"] as? String == "Prepare workflow brief" })
        XCTAssertEqual(tasks[index]["description"] as? String, expected)
        tasks[index]["description"] = oldTasks.first { $0["id"] as? String == tasks[index]["id"] as? String }?["description"]
        normalized["tasks"] = tasks
        XCTAssertEqual(normalized as NSDictionary, before, "Formatting must preserve every unrelated table and field")
    }
    @MainActor private func noteProofShot(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
    }
    @MainActor func testMacNotesSelectionPreviewApplyUndoAndColdReturn() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try noteProofStart(app)
        let before = try noteProofTables(), editor = noteProofFormat(app)
        editor.click(); editor.typeKey("a", modifierFlags: .command); app.buttons["noteFormat-bold"].click()
        XCTAssertEqual(editor.value as? String, "**Keep the original notes.**")
        let preview = app.buttons["Preview"].exists ? app.buttons["Preview"] : app.radioButtons["Preview"]
        XCTAssertTrue(preview.exists); preview.click()
        XCTAssertTrue(app.textNamed("Keep the original notes.").waitForExistence(timeout: 8), app.debugDescription)
        noteProofShot(app, "Mac formatted note preview")
        app.buttons["applyNoteFormatting"].click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        noteProofWait { try self.noteProofTask()["description"] as? String == "**Keep the original notes.**" }
        try noteProofAssertOnlyDescription("**Keep the original notes.**", before: before)
        app.textNamed("Today").firstMatch.click(); app.typeKey("z", modifierFlags: .command)
        noteProofWait { try self.noteProofTables() == before }
        app.typeKey("z", modifierFlags: [.command, .shift])
        noteProofWait { try self.noteProofTask()["description"] as? String == "**Keep the original notes.**" }
        let saved = try noteProofTables()
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
        app.launchArguments = ["--uitesting", "-localMode", "YES", "-appearance", "light"]
        try launchHeadingWorkspace(app); noteProofOpen(app)
        XCTAssertEqual(app.textViews["taskDescription"].value as? String, "**Keep the original notes.**")
        XCTAssertEqual(try noteProofTables(), saved)
    }
    @MainActor private func noteProofHeading(_ app: XCUIApplication) {
        app.descendants(matching: .any).matching(identifier: "noteFormat-heading").firstMatch.click()
        let item = app.menuItems["Heading 2"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription); item.click()
    }
    @MainActor func testMacNotesFormattingCancelPreservesWholeWorkspace() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try noteProofStart(app)
        let before = try noteProofTables(), cacheBefore = try noteProofCache(), editor = noteProofFormat(app)
        noteProofHeading(app); XCTAssertEqual(editor.value as? String, "## Keep the original notes.")
        XCTAssertEqual(try noteProofTables(), before)
        app.sheets.buttons["Cancel"].firstMatch.click()
        let discard = app.windows.buttons["Discard changes"].firstMatch; XCTAssertTrue(discard.waitForExistence(timeout: 5)); discard.click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8)); XCTAssertEqual(app.textViews["taskDescription"].value as? String, "Keep the original notes.")
        XCTAssertEqual(try noteProofTables(), before)
        XCTAssertEqual(try noteProofCache(), cacheBefore, "Cancel also preserves queues, widget tokens and all other snapshot metadata")
        noteProofShot(app, "Mac formatter cancellation preserves original notes")
    }
    @MainActor func testMacNotesFailedApplyRetainsFormattedDraftAndCanRetry() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try noteProofStart(app, flags: ["--note-save-failure-once"])
        let before = try noteProofTables(), cacheBefore = try noteProofCache(), editor = noteProofFormat(app)
        noteProofHeading(app); app.buttons["applyNoteFormatting"].click()
        let error = app.staticTexts["noteFormatError"]; XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(error.isHittable); XCTAssertTrue(app.buttons["Copy text"].isHittable); XCTAssertTrue(app.buttons["applyNoteFormatting"].isHittable)
        XCTAssertEqual(editor.value as? String, "## Keep the original notes."); XCTAssertEqual(try noteProofTables(), before)
        XCTAssertEqual(try noteProofCache(), cacheBefore, "A failed Apply cannot change any persisted snapshot metadata")
        noteProofShot(app, "Mac failed note save keeps complete warning and retry")
        app.buttons["applyNoteFormatting"].click(); XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        noteProofWait { try self.noteProofTask()["description"] as? String == "## Keep the original notes." }
        try noteProofAssertOnlyDescription("## Keep the original notes.", before: before)
    }
    @MainActor func testMacNotesStaleApplyPreservesNewerSavedNote() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try noteProofStart(app, flags: ["--note-format-concurrent-edit"])
        let editor = noteProofFormat(app); noteProofHeading(app)
        app.buttons["simulateConcurrentNoteEdit"].click()
        noteProofWait { try self.noteProofTask()["description"] as? String == "Updated elsewhere while formatting." }
        let newer = try noteProofTables(), newerCache = try noteProofCache()
        app.buttons["applyNoteFormatting"].click()
        let error = app.staticTexts["noteFormatError"]; XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue((error.value as? String ?? error.label).contains("notes changed"))
        XCTAssertTrue(error.isHittable); XCTAssertTrue(app.buttons["Copy text"].isHittable)
        XCTAssertEqual(editor.value as? String, "## Keep the original notes."); XCTAssertEqual(try noteProofTables(), newer)
        XCTAssertEqual(try noteProofCache(), newerCache, "Stale Apply preserves the complete newer snapshot")
        noteProofShot(app, "Mac stale formatting keeps newer note and original draft")
        app.sheets.buttons["Cancel"].firstMatch.click(); let discard = app.windows.buttons["Discard changes"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5)); discard.click(); XCTAssertEqual(try noteProofTables(), newer)
        app.terminate(); app.launchArguments = ["--uitesting", "-localMode", "YES", "-appearance", "light"]
        try launchHeadingWorkspace(app); noteProofOpen(app)
        XCTAssertEqual(app.textViews["taskDescription"].value as? String, "Updated elsewhere while formatting.")
        XCTAssertEqual(try noteProofTables(), newer)
        XCTAssertEqual(try noteProofCache(), newerCache, "Cold return preserves the complete newer snapshot")
    }
}


extension TaskfoldMacUITests {
    @MainActor func testMacPrintCommandReopensAndTracksCurrentList() throws {
        let app = XCUIApplication(); defer { app.terminate() }
        try outputStart(app, longNotes: false)
        let before = try outputTables()
        let title = app.staticTexts["printDocumentTitle"]
        XCTAssertTrue(title.label == "Today" || title.value as? String == "Today")
        app.buttons["closePrintReview"].click()
        XCTAssertTrue(title.waitForNonExistence(timeout: 8))
        // On Today ⌘P is Plan (day-ring design); Print or Export stays in the File menu.
        app.menuCommand("File", "Print or Export…")
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(title.label == "Today" || title.value as? String == "Today")
        app.buttons["closePrintReview"].click()
        XCTAssertTrue(title.waitForNonExistence(timeout: 8))
        app.textNamed("Inbox").firstMatch.click()
        app.typeKey("p", modifierFlags: .command)
        let inboxReady = title.waitForExistence(timeout: 10)
        if !inboxReady {
            let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            image.name = "Print command after selecting Inbox"; image.lifetime = .keepAlways; add(image)
        }
        XCTAssertTrue(inboxReady)
        XCTAssertTrue(title.label == "Inbox" || title.value as? String == "Inbox")
        XCTAssertTrue(app.staticTexts["printPageCount"].waitForExistence(timeout: 10))
        app.buttons["closePrintReview"].click()
        XCTAssertEqual(try outputTables(), before, "Print commands must not mutate saved work")
    }
}


extension TaskfoldMacUITests {
    @MainActor func testMacPrintCommandDisablesInCalendarAndReturnsToList() throws {
        let app = XCUIApplication(); defer { app.terminate() }
        try outputStart(app, longNotes: false)
        let before = try outputTables()
        app.buttons["closePrintReview"].click()
        XCTAssertTrue(app.staticTexts["printDocumentTitle"].waitForNonExistence(timeout: 8))
        app.textNamed("Calendar").firstMatch.click()
        app.menuBars.menuBarItems["File"].click()
        let command = app.menuItems["Print or Export…"].firstMatch
        XCTAssertTrue(command.waitForExistence(timeout: 5))
        XCTAssertFalse(command.isEnabled, "A departed list cannot remain printable over Calendar")
        app.typeKey(.escape, modifierFlags: [])
        let navigation = app.menuBars.menuBarItems["View"]
        navigation.click()
        navigation.menuItems["Today"].firstMatch.click()
        let child = "subtask:" + (try JSONEncoder().encode(["f1810000-0000-4000-8000-000000000001", "f5810000-0000-4000-8000-000000000001"])).base64EncodedString()
        XCTAssertTrue(app.staticTexts["title-" + child].waitForExistence(timeout: 10), "Return to the task list, not Calendar's Today control")
        app.menuBars.menuBarItems["File"].click()
        XCTAssertTrue(command.waitForExistence(timeout: 5))
        XCTAssertTrue(command.isEnabled, "Returning to a list restores its window's Print command")
        command.click()
        let title = app.staticTexts["printDocumentTitle"]
        let ready = title.waitForExistence(timeout: 10)
        if !ready {
            let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            image.name = "Print after returning from Calendar"; image.lifetime = .keepAlways; add(image)
        }
        XCTAssertTrue(ready)
        XCTAssertTrue(title.label == "Today" || title.value as? String == "Today")
        app.buttons["closePrintReview"].click()
        XCTAssertEqual(try outputTables(), before)
    }
}

extension TaskfoldMacUITests {
    @MainActor private func importedHeadingTask() throws -> [String: Any] {
        try XCTUnwrap((try outputTables()["tasks"] as? [[String: Any]])?.first { $0["id"] as? String == "f1810000-0000-4000-8000-000000000001" })
    }
    @MainActor private func importedHeadingAssert(_ before: [String: Any], title: String, heading: Bool, revision: Int) throws {
        var actual = try importedHeadingTask(), expected = before
        XCTAssertEqual(actual["title"] as? String, title)
        XCTAssertEqual(actual["is_heading"] as? Bool, heading)
        XCTAssertEqual(actual["completion_version"] as? Int, revision)
        for key in ["title", "is_heading", "completion_version"] { actual.removeValue(forKey: key); expected.removeValue(forKey: key) }
        XCTAssertEqual(actual as NSDictionary, expected as NSDictionary, "Conversion preserves every other field, including source metadata and nested work")
    }
    @MainActor private func importedHeadingReview(_ app: XCUIApplication) -> XCUIElement {
        let review = app.buttons["reviewImportedHeading"]; outputReveal(review, app); review.click()
        let title = app.staticTexts["headingConversionTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        return title
    }
    @MainActor func testMacImportedHeadingReviewCancelUndoRedoChildAndColdReturn() throws {
        let app = XCUIApplication(); defer { app.terminate() }
        try noteProofStart(app, flags: ["--heading-conversion-fixture", "--subtask-organizer-fixture"])
        let before = try importedHeadingTask(), tables = try outputTables()
        let title = importedHeadingReview(app)
        XCTAssertEqual(title.value as? String ?? title.label, "Plan tomorrow #work p1")
        app.buttons["headingConversionCancel"].click()
        XCTAssertEqual(try outputTables(), tables)
        _ = importedHeadingReview(app)
        let toggle = app.descendants(matching: .any).matching(identifier: "headingConversionRemoveMarker").firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5)); toggle.click()
        XCTAssertEqual(title.value as? String ?? title.label, "* Plan tomorrow #work p1")
        toggle.click(); noteProofShot(app, "Mac imported heading complete review")
        app.buttons["headingConversionApply"].click()
        noteProofWait { try self.importedHeadingTask()["is_heading"] as? Bool == true }
        try importedHeadingAssert(before, title: "Plan tomorrow #work p1", heading: true, revision: 1)
        for key in tables.allKeys.compactMap({ $0 as? String }) where key != "tasks" { XCTAssertEqual(try outputTables()[key] as? NSObject, tables[key] as? NSObject, key) }
        app.textNamed("Today").firstMatch.click(); app.typeKey("z", modifierFlags: .command)
        noteProofWait { try self.importedHeadingTask()["is_heading"] as? Bool == false }
        try importedHeadingAssert(before, title: "* Plan tomorrow #work p1", heading: false, revision: 2)
        app.typeKey("z", modifierFlags: [.command, .shift])
        noteProofWait { try self.importedHeadingTask()["is_heading"] as? Bool == true }
        try importedHeadingAssert(before, title: "Plan tomorrow #work p1", heading: true, revision: 3)
        noteProofOpen(app)
        let child = app.buttons["subtaskCompletion-0"]
        for _ in 0..<12 where !child.isHittable { app.scrollViews.containing(.textView, identifier: "taskDescription").firstMatch.scroll(byDeltaX: 0, deltaY: -240) }
        XCTAssertTrue(child.isHittable, app.debugDescription); XCTAssertEqual(child.label, "Complete Planning"); child.click()
        noteProofWait { ((try self.importedHeadingTask()["subtasks"] as? [[String: Any]])?.first?["completed"] as? Bool) == true }
        let completed = try importedHeadingTask()
        XCTAssertEqual(completed["completed"] as? Bool, false); XCTAssertEqual(completed["is_heading"] as? Bool, true)
        XCTAssertEqual((try outputTables()["tasks"] as? [Any])?.count, 1, "Completing a child does not complete or duplicate its heading")
        app.textNamed("Today").firstMatch.click(); app.typeKey("z", modifierFlags: .command)
        noteProofWait { ((try self.importedHeadingTask()["subtasks"] as? [[String: Any]])?.first?["completed"] as? Bool) == false }
        try importedHeadingAssert(before, title: "Plan tomorrow #work p1", heading: true, revision: 3)
        let saved = try outputTables(); app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        app.launchArguments = ["--uitesting", "-localMode", "YES", "-appearance", "light"]
        try launchHeadingWorkspace(app); noteProofOpen(app)
        XCTAssertTrue(app.descendants(matching: .any)["taskKindStatus"].exists)
        XCTAssertFalse(app.buttons["reviewImportedHeading"].exists)
        XCTAssertEqual(try outputTables(), saved)
    }
    @MainActor func testMacImportedHeadingLongEditedTitleReviewAndColdReturn() throws {
        let app = XCUIApplication(); defer { app.terminate() }
        try noteProofStart(app, flags: ["--heading-conversion-fixture", "--heading-conversion-long-title", "--heading-conversion-edited-title", "--subtask-organizer-fixture"])
        let before = try importedHeadingTask(), original = try XCTUnwrap(before["title"] as? String)
        let title = importedHeadingReview(app)
        XCTAssertEqual(title.value as? String ?? title.label, original)
        noteProofShot(app, "Mac long imported heading source and current wording")
        let toggle = app.descendants(matching: .any).matching(identifier: "headingConversionRemoveMarker").firstMatch
        outputReveal(toggle, app); toggle.click()
        XCTAssertEqual(title.value as? String ?? title.label, String(original.dropFirst(2)))
        toggle.click(); noteProofShot(app, "Mac long edited heading explicit marker choice")
        app.buttons["headingConversionApply"].click()
        noteProofWait { try self.importedHeadingTask()["is_heading"] as? Bool == true }
        try importedHeadingAssert(before, title: original, heading: true, revision: 1)
        let saved = try outputTables(); app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        app.launchArguments = ["--uitesting", "-localMode", "YES", "-appearance", "light"]
        try launchHeadingWorkspace(app); noteProofOpen(app)
        XCTAssertEqual(try outputTables(), saved)
    }
}

/// A genuine cross-process file presenter owned by the test runner. The shipping
/// app receives an ordinary picker URL and uses its normal NSFileCoordinator.
private final class TemplateProviderHold: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let lock = NSLock()
    private var completions: [(Error?) -> Void] = []
    private var released = false
    private var requests = 0
    var wasAsked: Bool { lock.lock(); defer { lock.unlock() }; return requests > 0 }
    init(_ url: URL) { presentedItemURL = url; presentedItemOperationQueue.maxConcurrentOperationCount = 1 }
    func savePresentedItemChanges(completionHandler: @escaping (Error?) -> Void) {
        lock.lock(); requests += 1
        let finish = released
        if !finish { completions.append(completionHandler) }
        lock.unlock()
        if finish { completionHandler(nil) }
    }
    func release() {
        lock.lock(); released = true
        let callbacks = completions; completions = []
        lock.unlock(); callbacks.forEach { $0(nil) }
    }
}

extension TaskfoldMacUITests {
    @MainActor func testTemplateProviderCancelRetryAndColdReturn() throws {
        guard Bundle(for: Self.self).bundleIdentifier == "com.dbakp.taskfold.mac.workflowteststemplatecancel.runner" else {
            throw XCTSkip("Dedicated template-provider host required")
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Taskfold-template-provider-proof.json")
        try Data(#"{"format":"taskfold-template","version":1,"name":"Provider retry workflow","document":{"version":1,"kind":"project","projects":[{"id":"p","name":"Synthetic retry"}],"sections":[],"tasks":[{"id":"t","title":"Review recovered workflow","description":"Synthetic provider cancellation proof.","project_id":"p","labels":[],"subtasks":[],"planned_offset":0}]}}"#.utf8).write(to: file, options: .atomic)
        defer { try? FileManager.default.removeItem(at: file) }
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--workflow-fixture", "--section=inbox"]
        app.launch(); defer { app.terminate() }
        let cache = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.workflowteststemplatecancel/Data/Library/Application Support/Taskfold/ui-testing.json")
        let before = try Data(contentsOf: cache)
        app.menuCommand("Window", "Templates")
        func choose() {
            let button = app.buttons["importWorkflowTemplate"]
            XCTAssertTrue(button.waitForExistence(timeout: 8), app.debugDescription); button.click()
            XCTAssertTrue(app.sheets.buttons["Open"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            app.typeKey("g", modifierFlags: [.command, .shift])
            let path = app.sheets.comboBoxes.firstMatch.exists ? app.sheets.comboBoxes.firstMatch : app.sheets.textFields.firstMatch
            XCTAssertTrue(path.waitForExistence(timeout: 5), app.debugDescription)
            path.click(); app.typeKey("a", modifierFlags: .command); path.typeText(file.path)
            app.typeKey(.return, modifierFlags: [])
            let row = app.sheets.textFields.matching(NSPredicate(format: "value == %@", file.lastPathComponent)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription); row.click()
            let open = app.sheets.buttons["Open"].firstMatch
            XCTAssertTrue(open.isEnabled); open.click()
        }
        let presenter = TemplateProviderHold(file)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { presenter.release(); NSFileCoordinator.removeFilePresenter(presenter) }
        choose()
        let cancel = app.buttons["cancelTemplateFileRead"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(presenter.wasAsked, "Normal app read must reach the real cross-process presenter")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Held template provider offers Cancel"; shot.lifetime = .keepAlways; add(shot)
        cancel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(try Data(contentsOf: cache), before)
        presenter.release(); NSFileCoordinator.removeFilePresenter(presenter)
        let late = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: app.textFields["importTemplateName"])
        late.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [late], timeout: 2), .completed)
        choose()
        XCTAssertTrue(app.textFields["importTemplateName"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(app.textFields["importTemplateName"].value as? String, "Provider retry workflow")
        app.buttons["cancelImportTemplateReview"].click()
        XCTAssertEqual(try Data(contentsOf: cache), before)
        app.terminate(); app.launchArguments = ["--uitesting", "--section=inbox"]; app.launch()
        app.menuCommand("Window", "Templates")
        XCTAssertTrue(app.buttons["importWorkflowTemplate"].waitForExistence(timeout: 8))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as? NSDictionary, try JSONSerialization.jsonObject(with: before) as? NSDictionary)
    }
}

extension TaskfoldMacUITests {
    @MainActor private func voiceMacTables() throws -> [String: Any] {
        let file = URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.workflowteststeameditbridge/Data/Library/Application Support/Taskfold/ui-testing.json")
        let cache = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        return try XCTUnwrap(cache["tables"] as? [String: Any])
    }
    @MainActor private func voiceMacTasks() throws -> [[String: Any]] { try XCTUnwrap(voiceMacTables()["tasks"] as? [[String: Any]]) }
    private func voiceMacBytes(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) }
    @MainActor private func voiceMacWait(_ condition: @escaping () throws -> Bool) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (try? condition()) == true }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
    }
    @MainActor private func voiceMacStart(_ app: XCUIApplication, denied: Bool = false) throws {
        guard ["com.dbakp.taskfold.mac.workflowteststeameditbridge.runner", "com.dbakp.taskfold.mac.workflowteststeameditbridge.runner.xctrunner"].contains(Bundle.main.bundleIdentifier ?? "") else { throw XCTSkip("Reserved isolated voice host required") }
        continueAfterFailure = false
        app.launchArguments = ["--uitesting", "--workflow-fixture", "--voice-fixture", "-localMode", "YES", "-appearance", denied ? "dark" : "light"]
        if denied { app.launchArguments.append("--voice-denial-fixture") }
        try launchHeadingWorkspace(app)
        XCTAssertTrue(app.menuBars.menuBarItems["File"].waitForExistence(timeout: 15), app.debugDescription); app.activate(); app.menuCommand("File", "Add Multiple Tasks…")
        XCTAssertTrue(app.textViews["multiLineText"].waitForExistence(timeout: 8), app.debugDescription)
    }
    @MainActor private func voiceMacRecord(_ app: XCUIApplication) throws -> XCUIElement {
        app.buttons["openVoiceDraft"].click()
        let transcript = app.textViews["voiceTranscript"]
        XCTAssertTrue(transcript.waitForExistence(timeout: 8), app.debugDescription)
        app.buttons["voiceStart"].click()
        voiceMacWait { app.buttons["voiceApply"].isEnabled }
        XCTAssertEqual(transcript.value as? String, "Review the layout tomorrow p2\nSend the design notes")
        return transcript
    }
    @MainActor func testMacVoiceReviewCorrectionCancelApplySaveUndoAndColdReturn() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try voiceMacStart(app)
        let before = try voiceMacTables(), originalTasks = try voiceMacTasks(), originalIDs = Set(originalTasks.compactMap { $0["id"] as? String })
        let source = app.textViews["multiLineText"]; source.click(); source.typeText("Typed starting task")
        _ = try voiceMacRecord(app)
        app.buttons["voiceCancel"].click()
        XCTAssertEqual(source.value as? String, "Typed starting task")
        XCTAssertEqual(try voiceMacBytes(voiceMacTables()), try voiceMacBytes(before))
        let transcript = try voiceMacRecord(app)
        transcript.click(); transcript.typeKey("a", modifierFlags: .command); transcript.typeText("Approve color contrast tomorrow p1\nSend the design notes")
        XCTAssertEqual(transcript.value as? String, "Approve color contrast tomorrow p1\nSend the design notes")
        app.buttons["voiceApply"].click()
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertEqual(source.value as? String, "Typed starting task\nApprove color contrast tomorrow p1\nSend the design notes")
        XCTAssertEqual(try voiceMacBytes(voiceMacTables()), try voiceMacBytes(before), "Apply must change only draft text")
        app.buttons["reviewMultiLine"].click()
        XCTAssertTrue(app.textFields["multiLineTitle-2"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["multiLineTitle-2"].value as? String, "Approve color contrast")
        app.buttons["saveMultiLine"].click()
        voiceMacWait { try self.voiceMacTasks().count == originalTasks.count + 3 }
        let created = try voiceMacTasks().filter { !originalIDs.contains($0["id"] as? String ?? "") }
        XCTAssertEqual(Set(created.compactMap { $0["title"] as? String }), ["Typed starting task", "Approve color contrast", "Send the design notes"])
        let scheduled = try XCTUnwrap(created.first { $0["title"] as? String == "Approve color contrast" })
        XCTAssertEqual(scheduled["priority"] as? Int, 1); XCTAssertFalse((scheduled["due_date"] as? String ?? "").isEmpty)
        XCTAssertTrue(created.allSatisfy { ($0["project_id"] as? String ?? "").isEmpty })
        app.textNamed("Inbox").firstMatch.click(); app.typeKey("z", modifierFlags: .command)
        voiceMacWait { try Set(self.voiceMacTasks().compactMap { $0["id"] as? String }) == originalIDs }
        XCTAssertEqual(try voiceMacBytes(voiceMacTasks()), try voiceMacBytes(originalTasks))
        app.typeKey("z", modifierFlags: [.command, .shift])
        let createdIDs = Set(created.compactMap { $0["id"] as? String })
        voiceMacWait { try Set(self.voiceMacTasks().compactMap { $0["id"] as? String }) == originalIDs.union(createdIDs) }
        let redone = try voiceMacTasks().filter { createdIDs.contains($0["id"] as? String ?? "") }
        for prior in created {
            var before = prior, after = try XCTUnwrap(redone.first { $0["id"] as? String == prior["id"] as? String })
            XCTAssertNotEqual(after["task_generation"] as? String, before["task_generation"] as? String)
            before.removeValue(forKey: "task_generation"); after.removeValue(forKey: "task_generation")
            XCTAssertEqual(try voiceMacBytes(after), try voiceMacBytes(before))
        }
        let saved = try voiceMacBytes(voiceMacTables())
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        app.launchArguments = ["--uitesting", "-localMode", "YES", "-appearance", "light"]
        try launchHeadingWorkspace(app)
        XCTAssertTrue(app.menuBars.menuBarItems["File"].waitForExistence(timeout: 10))
        XCTAssertEqual(try voiceMacBytes(voiceMacTables()), saved)
        let proof = XCTAttachment(data: try voiceMacBytes(redone), uniformTypeIdentifier: "public.json")
        proof.name = "Mac reviewed voice tasks after explicit Add Undo Redo and cold return"; proof.lifetime = .keepAlways; add(proof)
    }
    @MainActor func testMacVoiceSyntheticRefusalKeepsCorrectionAndParentDraft() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try voiceMacStart(app, denied: true)
        let before = try voiceMacBytes(voiceMacTables())
        let source = app.textViews["multiLineText"]; source.click(); source.typeText("Keep original draft")
        app.buttons["openVoiceDraft"].click()
        let transcript = app.textViews["voiceTranscript"]; XCTAssertTrue(transcript.waitForExistence(timeout: 8)); transcript.click(); transcript.typeText("Keep corrected transcript")
        app.buttons["voiceStart"].click()
        XCTAssertTrue(app.staticTexts["voiceNotice"].waitForExistence(timeout: 5))
        XCTAssertEqual(transcript.value as? String, "Keep corrected transcript"); XCTAssertTrue(app.buttons["voiceApply"].isEnabled)
        XCTAssertEqual(try voiceMacBytes(voiceMacTables()), before)
        app.buttons["voiceCancel"].click()
        XCTAssertEqual(source.value as? String, "Keep original draft")
        app.buttons["openVoiceDraft"].click()
        XCTAssertTrue(transcript.waitForExistence(timeout: 5)); transcript.click(); transcript.typeText("Recovered typed task")
        app.buttons["voiceStart"].click(); XCTAssertTrue(app.staticTexts["voiceNotice"].waitForExistence(timeout: 5))
        app.buttons["voiceApply"].click()
        XCTAssertEqual(source.value as? String, "Keep original draft\nRecovered typed task")
        XCTAssertEqual(try voiceMacBytes(voiceMacTables()), before)
        app.buttons["Done"].firstMatch.click()
        XCTAssertEqual(try voiceMacBytes(voiceMacTables()), before, "Closing an unapplied task draft must never save voice proposals")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        app.launchArguments = ["--uitesting", "-localMode", "YES", "-appearance", "dark"]
        try launchHeadingWorkspace(app)
        XCTAssertTrue(app.menuBars.menuBarItems["File"].waitForExistence(timeout: 10))
        XCTAssertEqual(try voiceMacBytes(voiceMacTables()), before)
    }
}

extension TaskfoldMacUITests {
    @MainActor private func outputRace(csv: Bool, pinned: Bool = false) throws {
        let app = XCUIApplication(); defer { app.terminate() }
        try outputStart(app, longNotes: !csv, race: csv ? "workspace" : "source", pinned: pinned)
        let before = try outputTables()
        if csv { app.buttons["openTaskCSV"].click(); XCTAssertTrue(app.staticTexts["csvRowCount"].waitForExistence(timeout: 10)) }
        let control = app.buttons[csv ? "saveTaskCSV" : "saveTaskPDF"]; outputReveal(control, app); control.click()
        let panel = app.sheets["save-panel"], save = panel.buttons["OKButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), app.debugDescription)
        let output = URL(fileURLWithPath: "/tmp/taskfold-output-refusal-" + UUID().uuidString.lowercased() + (csv ? ".csv" : ".pdf"))
        let name = panel.textFields["saveAsNameTextField"]; name.click(); name.typeKey("a", modifierFlags: .command); name.typeText(output.lastPathComponent)
        app.typeKey("g", modifierFlags: [.command, .shift])
        let location = outputFront(app).textFields.firstMatch; XCTAssertTrue(location.waitForExistence(timeout: 5))
        location.click(); location.typeKey("a", modifierFlags: .command); location.typeText("/tmp"); location.typeKey(.return, modifierFlags: [])
        let signal = URL(fileURLWithPath: "/Users/" + NSUserName()).appendingPathComponent("Library/Containers/com.dbakp.taskfold.mac.workflowteststeameditbridge/Data/Library/Application Support/Taskfold/task-output-race-control.txt")
        XCTAssertEqual(try String(contentsOf: signal, encoding: .utf8), "waiting")
        let token = try String(contentsOf: signal.deletingLastPathComponent().appendingPathComponent("task-output-race-notification.txt"), encoding: .utf8)
        let prefix = "com.dbakp.taskfold.output-race."
        XCTAssertTrue(token.hasPrefix(prefix)); XCTAssertNotNil(UUID(uuidString: String(token.dropFirst(prefix.count))))
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(token), object: nil, userInfo: nil, deliverImmediately: true)
        let applied = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (try? String(contentsOf: signal, encoding: .utf8)) == (csv ? "applied-workspace" : "applied-source") }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 10), .completed)
        XCTAssertTrue(save.waitForNonExistence(timeout: 12), "The real Save panel must close on revocation")
        XCTAssertFalse(app.buttons["saveTaskPDF"].exists); XCTAssertFalse(app.buttons["saveTaskCSV"].exists)
        XCTAssertFalse(app.staticTexts["printStatus"].exists); XCTAssertFalse(app.staticTexts["csvExportStatus"].exists)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path)); XCTAssertEqual(app.state, .runningForeground)
        XCTAssertEqual(try outputTables(), before)
        let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); image.name = csv ? "CSV Save revoked by workspace incarnation" : "PDF Save revoked by changed source"; image.lifetime = .keepAlways; add(image)
        app.terminate(); app.launchArguments = ["--uitesting", "-localMode", "YES"]; try launchHeadingWorkspace(app)
        XCTAssertEqual(try outputTables(), before)
    }
    @MainActor func testPinnedNotePDFSaveRevokesChangedSourceWithoutWriting() throws { try outputRace(csv: false, pinned: true) }
    @MainActor func testPDFSavePanelRevokesChangedSourceWithoutWriting() throws { try outputRace(csv: false) }
    @MainActor func testCSVSavePanelRevokesWorkspaceWithoutWriting() throws { try outputRace(csv: true) }
}


extension TaskfoldMacUITests {
    @MainActor func testPDFReviewedTransferSaveReadbackAndCancel() throws { try outputPDFSave(pinned: false) }
    @MainActor func testPinnedNotePDFSaveReadbackCancelAndColdReturn() throws { try outputPDFSave(pinned: true) }
    @MainActor private func outputPDFSave(pinned: Bool) throws {
        let app = XCUIApplication(); defer { app.terminate() }; try outputStart(app, longNotes: true, pinned: pinned)
        let before = try outputTables(), file = try outputSave("saveTaskPDF", suffix: "pdf", app)
        let bytes = try Data(contentsOf: file), pdf = try XCTUnwrap(PDFDocument(data: bytes)), text = try XCTUnwrap(pdf.string)
        XCTAssertGreaterThan(pdf.pageCount, 1); XCTAssertTrue(text.contains("Design section 1")); XCTAssertTrue(text.contains("Design section 8")); XCTAssertTrue(text.contains("FINAL-NATIVE-PRINT-INSTRUCTION"))
        let artifact = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf"); artifact.name = "Guarded native PDF saved on Mac"; artifact.lifetime = .keepAlways; add(artifact)
        app.buttons["saveTaskPDF"].click(); let cancel = app.sheets["save-panel"].buttons["CancelButton"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10)); cancel.click(); XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["printStatus"].exists); XCTAssertEqual(try outputTables(), before)
        app.buttons["closePrintReview"].click(); app.terminate(); app.launchArguments = ["--uitesting", "-localMode", "YES"]; try launchHeadingWorkspace(app)
        XCTAssertEqual(try outputTables(), before)
    }
}


extension TaskfoldMacUITests {

    private var assignmentRootID: String { "a5110000-0000-4000-8000-000000000001" }
    private var assignmentSourceID: String { "a5110000-0000-4000-8000-000000000002" }
    private var assignmentDestinationID: String { "a5110000-0000-4000-8000-000000000003" }
    private var assignmentTokens: [String] { [#""é":9007199254740993"#, #""e\u0301":17"#, #""future":{"keep":"exact"}"#] }
    @MainActor private func assignmentRead(_ cache: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as? [String: Any])
    }
    @MainActor private func assignmentAttach(_ cache: URL, name: String) throws {
        let attachment = XCTAttachment(data: try Data(contentsOf: cache), uniformTypeIdentifier: "public.json")
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    @MainActor private func assignmentEquivalent(_ first: Data, _ second: Data) throws {
        // Cache dictionary order is not stable across process launches. Exact
        // opaque tokens are checked separately and the exported snapshots also
        // receive an independent lossless comparison outside Foundation.
        XCTAssertTrue((try XCTUnwrap(JSONSerialization.jsonObject(with: first) as? NSDictionary)).isEqual(try JSONSerialization.jsonObject(with: second)))
    }
    @MainActor private func assignmentVerifySaved(_ cache: URL) throws {
        let text = try String(contentsOf: cache, encoding: .utf8)
        for token in assignmentTokens { XCTAssertTrue(text.contains(token), "Missing exact original token: " + token) }
        let snapshot = try assignmentRead(cache)
        let root = try XCTUnwrap(((snapshot["tables"] as? [String: Any])?["tasks"] as? [[String: Any]])?.first { $0["id"] as? String == assignmentRootID })
        XCTAssertEqual(root["project_id"] as? String, assignmentDestinationID)
        XCTAssertTrue(root["assigned_to"] is NSNull); XCTAssertTrue(root["section_id"] is NSNull)
        XCTAssertEqual(root["title"] as? String, "Project change preservation proof")
        let children = try XCTUnwrap(root["subtasks"] as? [Any]); XCTAssertEqual(children.count, 2); XCTAssertEqual(children[1] as? String, "Legacy text")
        let child = try XCTUnwrap(children[0] as? [String: Any]); XCTAssertTrue(child["assigned_to"] is NSNull)
        let nested = try XCTUnwrap((child["subtasks"] as? [[String: Any]])?.first)
        XCTAssertTrue(nested["assigned_to"] is NSNull); XCTAssertTrue(nested["subtasks"] is NSNull)
        let saved = XCTAttachment(data: Data(text.utf8), uniformTypeIdentifier: "public.json"); saved.name = "Actual saved project change cache"; saved.lifetime = .keepAlways; add(saved)
    }

    @MainActor private func assignmentCache() -> URL {
        URL(fileURLWithPath: "/Users/" + NSUserName() + "/Library/Containers/com.dbakp.taskfold.mac.workflowteststeameditbridge/Data/Library/Application Support/Taskfold/ui-testing.json")
    }
    @MainActor private func assignmentStart(_ app: XCUIApplication, unsupported: Bool) throws -> URL {
        guard ["com.dbakp.taskfold.mac.workflowteststeameditbridge.runner", "com.dbakp.taskfold.mac.workflowteststeameditbridge.runner.xctrunner"].contains(Bundle.main.bundleIdentifier ?? "") else { throw XCTSkip("Reserved synthetic host required") }
        continueAfterFailure = false
        app.launchArguments = ["--uitesting", "--workflow-fixture", "--assignment-tree-fixture", "-localMode", "YES", "-appearance", "dark"]
        if unsupported { app.launchArguments.append("--assignment-tree-unsupported") }
        try launchHeadingWorkspace(app)
        XCTAssertTrue(app.menuBars.menuBarItems["Window"].waitForExistence(timeout: 15), app.debugDescription)
        let cache = assignmentCache()
        app.launchArguments.removeAll { ["--workflow-fixture", "--assignment-tree-fixture", "--assignment-tree-unsupported"].contains($0) }
        let today = app.textNamed("Today").firstMatch; XCTAssertTrue(today.waitForExistence(timeout: 10)); today.click()
        let row = app.staticTexts["title-" + assignmentRootID].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription); row.click(); app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.textFields["taskTitle"].waitForExistence(timeout: 8), app.debugDescription)
        return cache
    }
    @MainActor private func assignmentChooseDestination(_ app: XCUIApplication) {
        openDestination(app)
        let picker = app.popUpButtons["taskProjectPicker"]
        let inspector = app.scrollViews.containing(.textField, identifier: "taskTitle").firstMatch
        if inspector.exists {
            for _ in 0..<12 where !picker.isHittable { inspector.scroll(byDeltaX: 0, deltaY: -220) }
        } else { outputReveal(picker, app) }
        XCTAssertTrue(picker.isHittable, app.debugDescription); picker.click()
        let choice = picker.menuItems["Assignment destination"]
        XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription); choice.click()
    }
    @MainActor func testProjectChangePreservesExactChecklistThroughSaveAndColdReturn() throws {
        let app = XCUIApplication(); defer { app.terminate() }
        let cache = try assignmentStart(app, unsupported: false)
        try assignmentAttach(cache, name: "Original project change source")
        assignmentChooseDestination(app)
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let snapshot = try? self.assignmentRead(cache), let root = ((snapshot["tables"] as? [String: Any])?["tasks"] as? [[String: Any]])?.first else { return false }
            return root["project_id"] as? String == self.assignmentDestinationID
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 12), .completed, app.debugDescription)
        try assignmentVerifySaved(cache)
        retainWindow(app, name: "Mac native project destination saved")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
        let before = try Data(contentsOf: cache)
        try launchHeadingWorkspace(app)
        let today = app.textNamed("Today").firstMatch; XCTAssertTrue(today.waitForExistence(timeout: 10)); today.click()
        XCTAssertTrue(app.staticTexts["title-" + assignmentRootID].waitForExistence(timeout: 12))
        try assignmentVerifySaved(cache); try assignmentEquivalent(Data(contentsOf: cache), before)
    }
    @MainActor func testProjectChangeUnsupportedChecklistRefusesWithoutChangingSource() throws {
        let app = XCUIApplication(); defer { app.terminate() }
        let cache = try assignmentStart(app, unsupported: true), before = try Data(contentsOf: cache)
        try assignmentAttach(cache, name: "Unsupported project change source")
        assignmentChooseDestination(app)
        let warning = app.staticTexts["taskProjectMoveFailure"]
        XCTAssertTrue(warning.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(warning.value as? String ?? warning.label, "Review this task’s checklist before changing its project. Your task is unchanged.")
        openDestination(app); XCTAssertEqual(app.popUpButtons["taskProjectPicker"].value as? String, "Assignment origin")
        let viewport = detailsScroll(app)
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            warning.isHittable && warning.frame.minY >= viewport.frame.minY + 4 && warning.frame.maxY <= viewport.frame.maxY - 4
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 8), .completed, "The complete review message must be visible without another scroll")
        retainWindow(app, name: "Mac unsupported project move keeps original selection")
        XCTAssertEqual(try Data(contentsOf: cache), before)
        try assignmentAttach(cache, name: "Unsupported source after refusal")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
        try assignmentEquivalent(Data(contentsOf: cache), before)
        try launchHeadingWorkspace(app); XCTAssertTrue(app.menuBars.menuBarItems["Window"].waitForExistence(timeout: 12))
        try assignmentAttach(cache, name: "Unsupported source after cold return")
        try assignmentEquivalent(Data(contentsOf: cache), before)
    }
}

extension TaskfoldMacUITests {

    @MainActor private func assignmentWaitForRoot(_ cache: URL, project: String, assignee: String?, app: XCUIApplication) throws {
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let snapshot = try? self.assignmentRead(cache), let root = ((snapshot["tables"] as? [String: Any])?["tasks"] as? [[String: Any]])?.first(where: { $0["id"] as? String == self.assignmentRootID }) else { return false }
            return root["project_id"] as? String == project && (assignee == nil ? root["assigned_to"] is NSNull : root["assigned_to"] as? String == assignee)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 12), .completed, app.debugDescription)
        let text = try String(contentsOf: cache, encoding: .utf8)
        for token in assignmentTokens { XCTAssertTrue(text.contains(token), "Missing exact original token: " + token) }
    }

    @MainActor func testProjectMoveExplicitAssigneeUndoRedoAndColdReturn() throws {
        let app = XCUIApplication(); defer { app.terminate() }
        let cache = try assignmentStart(app, unsupported: false)
        try assignmentAttach(cache, name: "Explicit assignment original")
        let beforePreview = try Data(contentsOf: cache)
        let preview = app.staticTexts["subtaskReadOnly-0"]
        let previewInspector = app.scrollViews.containing(.textField, identifier: "taskTitle").firstMatch
        for _ in 0..<12 where !preview.isHittable { previewInspector.scroll(byDeltaX: 0, deltaY: -180) }
        XCTAssertTrue(preview.isHittable, app.debugDescription)
        XCTAssertEqual(preview.value as? String ?? preview.label, "Preserve every detail")
        let previewShot = XCTAttachment(screenshot: preview.screenshot()); previewShot.name = "Exact preserved subtask title is readable"; previewShot.lifetime = .keepAlways; add(previewShot)
        XCTAssertEqual(try Data(contentsOf: cache), beforePreview, "Reading the preview must not rewrite its source")
        let readOnlyCompletion = app.buttons["subtaskCompletion-0"]
        XCTAssertEqual(readOnlyCompletion.label, "Complete Preserve every detail")
        XCTAssertFalse(readOnlyCompletion.isEnabled, "Previewing preserved metadata must not enable the replacement writer")
        openDestination(app); let returnPicker = app.popUpButtons["taskProjectPicker"]
        for _ in 0..<12 where !returnPicker.isHittable { previewInspector.scroll(byDeltaX: 0, deltaY: 180) }
        assignmentChooseDestination(app)
        // The Mac autosaves the move before the separate assignee selection.
        try assignmentWaitForRoot(cache, project: assignmentDestinationID, assignee: nil, app: app)
        // Accessibility menu selection leaves the popup open. Close it before
        // routing Escape to the list, then reopen the new source-bound editor.
        app.typeKey(.escape, modifierFlags: [])
        let taskRow = app.staticTexts["title-" + assignmentRootID].firstMatch
        taskRow.click(); app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.textFields["taskTitle"].waitForNonExistence(timeout: 5), app.debugDescription)
        taskRow.click(); app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.textFields["taskTitle"].waitForExistence(timeout: 8), app.debugDescription)
        openAssigneePicker(app)
        let selfChoice = app.buttons["assign-member-ui-testing"]
        XCTAssertTrue(selfChoice.waitForExistence(timeout: 8), app.debugDescription); selfChoice.click()
        try assignmentWaitForRoot(cache, project: assignmentDestinationID, assignee: "ui-testing", app: app)
        try assignmentAttach(cache, name: "Explicit assignment moved")
        // Give the list keyboard focus so its history receives Undo.
        let row = app.staticTexts["title-" + assignmentRootID].firstMatch
        row.click(); app.typeKey("z", modifierFlags: .command)
        try assignmentWaitForRoot(cache, project: assignmentDestinationID, assignee: nil, app: app)
        app.typeKey("z", modifierFlags: .command)
        try assignmentWaitForRoot(cache, project: assignmentSourceID, assignee: "ui-testing", app: app)
        try assignmentAttach(cache, name: "Explicit assignment undone")
        app.typeKey("z", modifierFlags: [.command, .shift])
        try assignmentWaitForRoot(cache, project: assignmentDestinationID, assignee: nil, app: app)
        app.typeKey("z", modifierFlags: [.command, .shift])
        try assignmentWaitForRoot(cache, project: assignmentDestinationID, assignee: "ui-testing", app: app)
        try assignmentAttach(cache, name: "Explicit assignment redone")
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
        let saved = try Data(contentsOf: cache)
        try launchHeadingWorkspace(app)
        let today = app.textNamed("Today").firstMatch; XCTAssertTrue(today.waitForExistence(timeout: 10)); today.click()
        XCTAssertTrue(app.staticTexts["title-" + assignmentRootID].waitForExistence(timeout: 12))
        try assignmentWaitForRoot(cache, project: assignmentDestinationID, assignee: "ui-testing", app: app)
        try assignmentEquivalent(Data(contentsOf: cache), saved)
        try assignmentAttach(cache, name: "Explicit assignment cold return")
    }
}

extension TaskfoldMacUITests {
    @MainActor func testMacFreshNoteHeadingKeysNeverChangeTheTaskPriority() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try noteProofStart(app)
        let before = try noteProofTables(), editor = noteProofFormat(app)
        editor.click(); editor.typeKey("a", modifierFlags: .command)
        // Do not open Text style first: lazy menu registration previously sent
        // this exact key to the underlying task's Priority command instead.
        for (key, expected) in [("1", "# Keep the original notes."), ("2", "## Keep the original notes."), ("3", "### Keep the original notes."), ("0", "Keep the original notes.")] {
            editor.typeKey(key, modifierFlags: [.command, .option])
            XCTAssertEqual(editor.value as? String, expected)
            XCTAssertEqual(try noteProofTables(), before, "Formatting keys must not edit task priority or any other saved field")
        }
        editor.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5)); XCTAssertEqual(try noteProofTables(), before)
    }
    @MainActor func testMacNoteFormattingKeyboardStylesApplyUndoAndColdReturn() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try noteProofStart(app)
        let before = try noteProofTables(), editor = noteProofFormat(app)
        editor.click(); editor.typeKey("a", modifierFlags: .command)
        for (key, flags, expected) in [("b", XCUIElement.KeyModifierFlags.command, "**Keep the original notes.**"),
                                       ("i", .command, "_Keep the original notes._"),
                                       ("x", [.command, .shift], "~~Keep the original notes.~~")] {
            editor.typeKey(key, modifierFlags: flags); XCTAssertEqual(editor.value as? String, expected)
            editor.typeKey(key, modifierFlags: flags); XCTAssertEqual(editor.value as? String, "Keep the original notes.")
        }
        for (key, expected) in [("1", "# Keep the original notes."), ("3", "### Keep the original notes."), ("0", "Keep the original notes.")] {
            editor.typeKey(key, modifierFlags: [.command, .option]); XCTAssertEqual(editor.value as? String, expected)
        }
        editor.typeKey("1", modifierFlags: [.command, .option])
        editor.typeKey(.rightArrow, modifierFlags: []); editor.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(editor.exists, "Return inserts a line rather than applying the note")
        editor.typeText("Keyboard note")
        let expected = "# Keep the original notes.\nKeyboard note"
        XCTAssertEqual(editor.value as? String, expected); XCTAssertEqual(try noteProofTables(), before)
        noteProofShot(app, "Mac note keyboard styles and new line")
        editor.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        noteProofWait { try self.noteProofTask()["description"] as? String == expected }
        try noteProofAssertOnlyDescription(expected, before: before)
        app.textNamed("Today").firstMatch.click(); app.typeKey("z", modifierFlags: .command)
        noteProofWait { try self.noteProofTables() == before }
        app.typeKey("z", modifierFlags: [.command, .shift])
        noteProofWait { try self.noteProofTask()["description"] as? String == expected }
        let saved = try noteProofTables()
        app.typeKey("q", modifierFlags: .command); XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
        app.launchArguments = ["--uitesting", "-localMode", "YES", "-appearance", "light"]
        try launchHeadingWorkspace(app); noteProofOpen(app)
        XCTAssertEqual(app.textViews["taskDescription"].value as? String, expected)
        XCTAssertEqual(try noteProofTables(), saved)
    }
    @MainActor func testMacNoteFormattingKeyboardLinkScopeAndEscapeDiscard() throws {
        let app = XCUIApplication(); defer { app.terminate() }; try noteProofStart(app)
        let before = try noteProofTables(), cache = try noteProofCache(), editor = noteProofFormat(app)
        editor.click(); editor.typeKey("a", modifierFlags: .command)
        let linkButton = app.buttons["noteFormat-link"]
        let tools = app.scrollViews.containing(.button, identifier: "noteFormat-bold").firstMatch
        for _ in 0..<5 where !linkButton.isHittable { tools.scroll(byDeltaX: 250, deltaY: 0) }
        XCTAssertTrue(linkButton.isHittable); linkButton.click()
        let address = app.textFields["noteLinkURL"]; XCTAssertTrue(address.waitForExistence(timeout: 5)); address.click()
        address.typeKey("b", modifierFlags: .command)
        address.typeKey("1", modifierFlags: [.command, .option])
        address.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(address.exists); XCTAssertTrue(editor.exists)
        XCTAssertEqual(editor.value as? String, "Keep the original notes.")
        XCTAssertEqual(try noteProofCache(), cache)
        address.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(address.waitForNonExistence(timeout: 5)); XCTAssertTrue(editor.exists)
        editor.click(); editor.typeKey("a", modifierFlags: .command); editor.typeKey("b", modifierFlags: .command)
        XCTAssertEqual(editor.value as? String, "**Keep the original notes.**")
        editor.typeKey(.escape, modifierFlags: [])
        let discard = app.windows.buttons["Discard changes"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5)); discard.click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        XCTAssertEqual(try noteProofTables(), before); XCTAssertEqual(try noteProofCache(), cache)
    }

    /// The Weekly Review sheet must not leave the title of the view behind it (here Inbox/Today/a project) in the window's title bar.
    @MainActor func testWeeklyReviewWindowTitle() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--child-rows-fixture"]; app.launch(); defer { app.terminate() }
        let tools = app.menuButtons["sidebarTools"].firstMatch.exists ? app.menuButtons["sidebarTools"].firstMatch : app.descendants(matching: .any)["sidebarTools"].firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertNotEqual(app.windows.firstMatch.title, "Weekly Review", "Before opening, the window shows its own view")
        tools.click(); app.menuItems["Weekly review"].firstMatch.click()
        XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 8), "The review is open\n" + app.debugDescription)
        let end = Date().addingTimeInterval(5)
        while app.windows.firstMatch.title != "Weekly Review", Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertEqual(app.windows.firstMatch.title, "Weekly Review", app.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5), "Escape closes the review")
        let back = Date().addingTimeInterval(5)
        while app.windows.firstMatch.title == "Weekly Review", Date() < back { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertNotEqual(app.windows.firstMatch.title, "Weekly Review", "Closing restores the view's title")
    }
}

// MARK: Craft moments (Phase 11.15). `--craft-fixture=last` leaves one open task today (45m) so completing it closes the ring.
extension TaskfoldMacUITests {
    private func craftText(_ element: XCUIElement) -> String { [element.label, (element.value as? String) ?? ""].filter { !$0.isEmpty }.joined(separator: " ") }
    private func craftCounters(_ app: XCUIApplication) -> [String: Int] {
        let element = app.descendants(matching: .any)["craftCounters"].firstMatch
        let text = element.exists ? ((element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label) : ""
        var result: [String: Int] = [:]
        for pair in text.split(separator: " ") { let parts = pair.split(separator: "="); if parts.count == 2, let n = Int(parts[1]) { result[String(parts[0])] = n } }
        return result
    }
    private func waitForCraft(_ app: XCUIApplication, _ key: String, _ value: Int, timeout: TimeInterval = 8) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if craftCounters(app)[key] == value { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return craftCounters(app)[key] == value
    }

    /// Acceptance 1 and 3: the last task closes the ring once, the store is already done at the click, and "Day done" appears with tomorrow's line.
    @MainActor func testCraftRingClosesOnceWhenLastTaskIsDone() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--craft-fixture=last"]; app.launch(); defer { app.terminate() }
        let complete = app.buttons["Complete Plan something worth looking forward to"]
        XCTAssertTrue(complete.waitForExistence(timeout: 15))
        XCTAssertEqual(craftCounters(app)["close"], 0); XCTAssertEqual(craftCounters(app)["done"], 4); XCTAssertEqual(craftCounters(app)["of"], 5)
        complete.click()
        // The data write happens at the click, not after the linger or the animation.
        XCTAssertTrue(waitForCraft(app, "done", 5, timeout: 1), "The completion is saved at the click: \(craftCounters(app))")
        XCTAssertTrue(waitForCraft(app, "close", 1), "The ring closed: \(craftCounters(app))")
        let ring = app.descendants(matching: .any)["todayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 5))
        let said = craftText(ring)
        XCTAssertTrue(said.contains("Day done"), "Hero says Day done: \(said)")
        let tomorrow = app.descendants(matching: .any)["todayRingDetail"].firstMatch
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 5)); XCTAssertTrue(craftText(tomorrow).hasPrefix("Tomorrow:"), "Tomorrow's line: \(craftText(tomorrow))")
        // Reopen and complete again the same day: it never replays.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(craftCounters(app)["close"], 1)
    }

    /// Acceptance 4: with "Play sound on completion" off the ring closes silently.
    @MainActor func testCraftRingCloseIsSilentWithSoundOff() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--craft-fixture=last", "-playCompletionSound", "NO"]; app.launch(); defer { app.terminate() }
        let complete = app.buttons["Complete Plan something worth looking forward to"]
        XCTAssertTrue(complete.waitForExistence(timeout: 15)); complete.click()
        XCTAssertTrue(waitForCraft(app, "close", 1), "The ring still closes: \(craftCounters(app))")
        XCTAssertEqual(craftCounters(app)["sound"], 0, "No cue with the setting off")
    }

    /// With the setting on (default) the two-note cue sounds once.
    @MainActor func testCraftRingCloseSoundsOnceWithSoundOn() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--craft-fixture=last", "-playCompletionSound", "YES"]; app.launch(); defer { app.terminate() }
        let complete = app.buttons["Complete Plan something worth looking forward to"]
        XCTAssertTrue(complete.waitForExistence(timeout: 15)); complete.click()
        XCTAssertTrue(waitForCraft(app, "close", 1)); XCTAssertEqual(craftCounters(app)["sound"], 1)
    }

    /// The ring closes from every way of completing a task, not only the list's checkbox (the observer reads Today's ring).
    /// (a) The task editor: the checkbox in the details popover. Sound on: one cue.
    @MainActor func testCraftRingClosesFromTheTaskEditor() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--craft-fixture=last", "-playCompletionSound", "YES"]; app.launch(); defer { app.terminate() }
        let title = app.staticTexts["title-cr-plan"]
        XCTAssertTrue(title.waitForExistence(timeout: 15)); XCTAssertEqual(craftCounters(app)["close"], 0)
        title.doubleClick()
        XCTAssertTrue(app.descendants(matching: .any)["taskTitle"].waitForExistence(timeout: 10), "Double-click opens the details popover")
        let complete = app.descendants(matching: .any)["taskComplete"].firstMatch
        XCTAssertTrue(complete.waitForExistence(timeout: 10)); complete.click()
        XCTAssertTrue(waitForCraft(app, "done", 5, timeout: 3), "\(craftCounters(app))")
        XCTAssertTrue(waitForCraft(app, "close", 1), "The ring closed from the editor: \(craftCounters(app))")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(craftCounters(app)["close"], 1, "Never more than once a day"); XCTAssertEqual(craftCounters(app)["sound"], 1)
    }

    /// (b) Calendar's day planner, which completes through its own button. Sound off: closes, silent.
    @MainActor func testCraftRingClosesFromTheCalendarPlanner() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--craft-fixture=last", "--section=calendar", "--calendar-mode=day", "-playCompletionSound", "NO"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.plannerScheduleMenu.waitForExistence(timeout: 15)); app.plannerMenuCommand("plannerShowAllDay")
        let complete = app.buttons["plannerComplete-cr-plan"]
        XCTAssertTrue(complete.waitForExistence(timeout: 10)); XCTAssertEqual(craftCounters(app)["close"], 0); complete.click()
        XCTAssertTrue(waitForCraft(app, "close", 1), "The ring closed from Calendar: \(craftCounters(app))")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(craftCounters(app)["close"], 1); XCTAssertEqual(craftCounters(app)["sound"], 0, "No cue with the setting off")
    }

    /// (c) Bulk select: select everything and complete it in one go (Space on the selection).
    @MainActor func testCraftRingClosesFromBulkSelect() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--craft-fixture=open", "-playCompletionSound", "YES"]; app.launch(); defer { app.terminate() }
        let first = app.textNamed("Review the Q4 numbers")
        XCTAssertTrue(first.waitForExistence(timeout: 15)); first.click(); app.typeKey("a", modifierFlags: .command)
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(waitForCraft(app, "done", 5, timeout: 3), "\(craftCounters(app))")
        XCTAssertTrue(waitForCraft(app, "close", 1), "The ring closed from a bulk completion: \(craftCounters(app))")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(craftCounters(app)["close"], 1); XCTAssertEqual(craftCounters(app)["sound"], 1)
    }

    /// Opening the app on a day that was already done shows the closed ring and plays nothing.
    @MainActor func testCraftRelaunchOnADoneDayDoesNotPlayTheClose() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--craft-fixture=done", "-playCompletionSound", "YES"]; app.launch(); defer { app.terminate() }
        let ring = app.descendants(matching: .any)["todayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 15)); XCTAssertTrue(craftText(ring).contains("Day done"), craftText(ring))
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertEqual(craftCounters(app)["close"], 0); XCTAssertEqual(craftCounters(app)["sound"], 0)
    }

    /// Completing a task that does not finish the day never closes the ring.
    @MainActor func testCraftRingDoesNotCloseWhileTasksRemain() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--craft-fixture=open"]; app.launch(); defer { app.terminate() }
        let complete = app.buttons["Complete Call the plumber"]
        XCTAssertTrue(complete.waitForExistence(timeout: 15)); complete.click()
        XCTAssertTrue(waitForCraft(app, "done", 1), "\(craftCounters(app))")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(craftCounters(app)["close"], 0)
    }

    /// The fold: the completed row stays for its linger, then leaves the list.
    @MainActor func testCraftFoldedRowLeavesTheList() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--craft-fixture=fold"]; app.launch(); defer { app.terminate() }
        let complete = app.buttons["Complete Call the plumber"]
        XCTAssertTrue(complete.waitForExistence(timeout: 15)); complete.click()
        XCTAssertTrue(waitForCraft(app, "done", 1))
        XCTAssertTrue(waitForDisappearance(complete, timeout: 5), "The row folds away after the linger")
        XCTAssertTrue(app.buttons["Complete Renew the parking permit"].exists, "The rows below stay")
    }

    /// Acceptance 5: an empty Today says "A clear day."; the Inbox sentence and the capsules appear only when the Inbox / Someday hold something.
    @MainActor func testCraftEmptyTodayOffersInboxOnlyWhenItHoldsTasks() throws {
        let bare = XCUIApplication(); bare.launchArguments = ["--uitesting", "--craft-fixture=empty"]; bare.launch()
        XCTAssertTrue(bare.descendants(matching: .any)["emptyTitle"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(craftText(bare.descendants(matching: .any)["emptyTitle"].firstMatch).contains("A clear day."))
        XCTAssertEqual(craftText(bare.descendants(matching: .any)["emptyLine"].firstMatch), "Nothing is due.")
                XCTAssertFalse(bare.buttons["emptyOpenInbox"].exists); XCTAssertFalse(bare.buttons["emptyPickSomeday"].exists)
        XCTAssertFalse(bare.descendants(matching: .any)["todayRing"].exists, "A clear day drops the teach line")
        XCTAssertFalse(bare.descendants(matching: .any)["todayRingGraphic"].exists, "and the hero ring")
        XCTAssertTrue(bare.staticTexts["listTitle"].exists || bare.descendants(matching: .any)["listTitle"].exists, "the title stays")
        bare.terminate()
        let full = XCUIApplication(); full.launchArguments = ["--uitesting", "--craft-fixture=empty-inbox"]; full.launch(); defer { full.terminate() }
        XCTAssertTrue(full.descendants(matching: .any)["emptyTitle"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(craftText(full.descendants(matching: .any)["emptyLine"].firstMatch).contains("2 tasks in Inbox are waiting for a day."))
        XCTAssertTrue(full.buttons["emptyOpenInbox"].exists); XCTAssertTrue(full.buttons["emptyPickSomeday"].exists)
        full.buttons["emptyOpenInbox"].click()
        XCTAssertTrue(full.staticTexts["Read that article about slow productivity"].waitForExistence(timeout: 5), "Open Inbox goes to the Inbox")
    }

    /// A day with an unestimated task still teaches: the teach line and the ring stay.
    @MainActor func testTodayWithUnestimatedTaskKeepsTeachLine() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--day-ring-fixture=f"]; app.launch(); defer { app.terminate() }
        let teach = app.descendants(matching: .any)["todayRing"].firstMatch
        XCTAssertTrue(teach.waitForExistence(timeout: 15))
        XCTAssertTrue(craftText(teach).contains("No estimates yet"), craftText(teach))
        XCTAssertTrue(app.descendants(matching: .any)["todayRingGraphic"].firstMatch.exists)
    }

    /// The leftover: Schedule my day offers "Also place This Evening tasks", off by default; switching it on places the held evening tasks after working hours.
    @MainActor func testScheduleMyDayAlsoPlacesEveningTasksWhenChosen() throws {
        let app = XCUIApplication(); app.launchArguments = ["--uitesting", "--schedule-fixture", "--schedule-evening"]; app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.descendants(matching: .any)["scheduleProposalHeader"].firstMatch.waitForExistence(timeout: 15))
        let option = app.descendants(matching: .any)["scheduleIncludeEvening"].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5), "The option shows when evening tasks are held")
        XCTAssertTrue(scheduleHeadline(app).hasPrefix("Proposed: 3 blocks"), "Off: unchanged, \(scheduleHeadline(app))")
        option.click()
        let end = Date().addingTimeInterval(8)
        while Date() < end, !scheduleHeadline(app).hasPrefix("Proposed: 5 blocks") { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertTrue(scheduleHeadline(app).hasPrefix("Proposed: 5 blocks"), "On: two evening blocks join, after 17:30, \(scheduleHeadline(app))")
        option.click()
        let back = Date().addingTimeInterval(8)
        while Date() < back, !scheduleHeadline(app).hasPrefix("Proposed: 3 blocks") { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertTrue(scheduleHeadline(app).hasPrefix("Proposed: 3 blocks"), "Off again, \(scheduleHeadline(app))")
    }
}

/// Switching Settings tabs must not move anything: the window keeps one frame, the tab strip and the top of the pane stay
/// put, while each tab appears and while its content settles. Before this check the window fitted each tab's measured
/// height and animated between them, so the window bottom and centre-anchored content jumped on every switch.
final class SettingsLayoutUITests: XCTestCase {
    override func setUp() { super.setUp(); continueAfterFailure = false }
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @MainActor func testSwitchingSettingsTabsKeepsTheWindowAndHeaderStill() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--preview", "--preview-account", "--open-settings=general"]
        app.launch(); defer { app.terminate() }
        let general = element(app, "settingsTab-general")
        XCTAssertTrue(general.waitForExistence(timeout: 15), app.debugDescription)
        let window = app.windows.matching(NSPredicate(format: "title IN %@", ["General", "Reminders", "Appearance", "Agents", "Account", "Privacy"])).firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5), app.debugDescription)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5)) // the first tab settles (its async content included)
        let frame = window.frame, strip = general.frame, pane = element(app, "settingsPane").frame
        XCTAssertFalse(pane.isEmpty, "The pane is exposed as settingsPane")
        var report: [String] = []
        // Every tab, then back again in reverse, so each transition (tall to short and short to tall) is crossed.
        let order = ["reminders", "appearance", "agents", "account", "privacy", "general", "privacy", "account", "agents", "appearance", "reminders", "general"]
        for tab in order {
            element(app, "settingsTab-" + tab).click()
            // Sample while the switch happens and while the new pane settles (an animated resize took 0.2 s).
            let end = Date().addingTimeInterval(1.2)
            var samples: [(CGRect, CGRect, CGRect)] = []
            while Date() < end { samples.append((window.frame, general.frame, element(app, "settingsPane").frame)) }
            for (w, s, p) in samples {
                if abs(w.minX - frame.minX) > 0.5 || abs(w.maxY - frame.maxY) > 0.5 || abs(w.width - frame.width) > 0.5 || abs(w.height - frame.height) > 0.5 { report.append("\(tab): window \(w) ≠ \(frame)") }
                if abs(s.minY - strip.minY) > 0.5 || abs(s.minX - strip.minX) > 0.5 { report.append("\(tab): tab strip \(s) ≠ \(strip)") }
                if abs(p.minY - pane.minY) > 0.5 || abs(p.height - pane.height) > 0.5 { report.append("\(tab): pane \(p) ≠ \(pane)") }
            }
            print("settings-layout \(tab): \(samples.count) samples, last window \(samples.last.map { "\($0.0)" } ?? "-")")
        }
        XCTAssertTrue(report.isEmpty, "Settings moved while switching tabs:\n" + report.prefix(40).joined(separator: "\n"))
    }
}
