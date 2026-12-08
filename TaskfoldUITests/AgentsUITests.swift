import XCTest
import AppKit

/// Phase 11.7 on the Mac, driven through the isolated `--agents-fixture --agents-demo` workspace: the Agents tab, the Connect
/// sheet, the activity log with Undo, row attribution and the non-blocking pairing question. Demo content only: three fictional
/// connections (Claude Desktop, Claude Code · laptop scripts, a paused Research helper) and a log of five changes.
/// Needs an unlocked Mac with accessibility granted to the test runner. Nothing here reaches the hosted project, and the fixture
/// keeps connections, the log and secrets in memory.
final class AgentsUITests: XCTestCase {
    override func setUp() { super.setUp(); continueAfterFailure = false }

    private let desktop = "7Q4-K2M", code = "HJK-MNP", research = "R8K-2PD"

    @MainActor private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--preview", "--agents-fixture", "--agents-no-socket", "--agents-demo"] + extra
        app.launch()
        return app
    }
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor private func eventually(_ timeout: TimeInterval = 8, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if condition() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return condition()
    }
    /// XCUIElement.screenshot() asks SkyLight which display holds the element (XCElementSnapshot.displayID), and the test runner is a
    /// background process that has not connected to the WindowServer yet, so that call aborts with CGS_REQUIRE_INIT (did_initialize)
    /// and xcodebuild reports the test as failed. Touching CoreGraphics once connects the runner first.
    private static let windowServerConnected: Bool = { _ = CGMainDisplayID(); _ = NSScreen.screens.count; return true }()
    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        _ = Self.windowServerConnected
        let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
    }
    private func text(_ app: XCUIApplication, _ string: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", string, string)).firstMatch
    }
    private func isOn(_ element: XCUIElement) -> Bool { ("\(element.value ?? "0")") == "1" }

    // MARK: Agents tab

    @MainActor func testAgentsTabMainSwitchAndConnections() throws {
        let app = launch(["--open-settings=agents"]); defer { app.terminate() }
        let toggle = element(app, "agentsMainSwitch")
        XCTAssertTrue(toggle.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(isOn(toggle))
        // The sixth tab sits between Appearance and Account.
        let tabs = ["settingsTab-general", "settingsTab-reminders", "settingsTab-appearance", "settingsTab-agents", "settingsTab-account", "settingsTab-privacy"]
        let frames = tabs.map { element(app, $0).frame.minX }
        XCTAssertEqual(frames, frames.sorted(), "tab order")
        XCTAssertEqual(element(app, "settingsTab-agents").label, "Agents")
        // The honest sentence is verbatim.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value == %@", "Agents connect through a helper inside Taskfold. Taskfold sends nothing anywhere. What an agent reads is sent to that agent’s own service, for example its maker’s cloud model.")).firstMatch.exists, app.debugDescription)
        for id in [desktop, code, research] { XCTAssertTrue(element(app, "agentRow-" + id).exists, id) }
        XCTAssertTrue(text(app, "Paused · not used for 30 days").exists)
        XCTAssertTrue(element(app, "agentResume-" + research).exists)
        XCTAssertTrue(text(app, "Work, Writing · no notes").exists)
        XCTAssertTrue(text(app, "All projects · no notes").exists)
        XCTAssertTrue(text(app, "Keep 30 days ·").exists || app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Keep 30 days' OR value BEGINSWITH 'Keep 30 days'")).firstMatch.exists)
        XCTAssertTrue(element(app, "agentsOpenLog").exists)
        shot(app, "agents-tab")
        // Off: only the switch and the sentence remain.
        toggle.click()
        XCTAssertTrue(eventually { !self.element(app, "agentRow-" + self.desktop).exists && !element(app, "agentsConnect").exists })
        XCTAssertFalse(isOn(toggle))
        toggle.click()
        XCTAssertTrue(eventually { self.element(app, "agentRow-" + self.desktop).exists })
    }

    @MainActor func testMainSwitchIsOffByDefaultOnAFreshInstall() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--preview", "--agents-fixture", "--agents-no-socket", "--agents-main-switch=off", "--open-settings=agents"]
        app.launch(); defer { app.terminate() }
        let toggle = element(app, "agentsMainSwitch")
        XCTAssertTrue(toggle.waitForExistence(timeout: 12))
        XCTAssertFalse(isOn(toggle))
        XCTAssertFalse(element(app, "agentsConnect").exists)
        XCTAssertFalse(element(app, "agentRow-" + desktop).exists)
    }

    // MARK: Connect sheet

    @MainActor func testConnectSheetShowsTheRightSnippetAndNeverOffersDelete() throws {
        let app = launch(["--open-settings=agents", "--agents-open-connect"]); defer { app.terminate() }
        let snippet = element(app, "agentSnippet")
        XCTAssertTrue(snippet.waitForExistence(timeout: 12), app.debugDescription)
        func snippetText() -> String { snippet.value as? String ?? snippet.label }
        XCTAssertTrue(snippetText().hasPrefix("\"taskfold\": { \"command\": \""), snippetText())
        XCTAssertTrue(snippetText().contains("/Contents/MacOS/taskfold-mcp"), snippetText())
        XCTAssertTrue(snippetText().contains("\"--connection\""), snippetText())
        element(app, "agentKind-claudeCode").click()
        XCTAssertTrue(eventually { snippetText().hasPrefix("claude mcp add taskfold -- \"") }, snippetText())
        XCTAssertTrue(snippetText().contains("taskfold-mcp\" --connection "), snippetText())
        element(app, "agentKind-other").click()
        XCTAssertTrue(eventually { snippetText().hasPrefix("\"/") }, snippetText())
        // Read and Add start ticked; Change, Complete and notes are opt-in; Delete is shown and cannot be ticked.
        XCTAssertTrue(isOn(element(app, "agentScope-read"))); XCTAssertTrue(isOn(element(app, "agentScope-add")))
        XCTAssertFalse(isOn(element(app, "agentScope-change"))); XCTAssertFalse(isOn(element(app, "agentScope-complete"))); XCTAssertFalse(isOn(element(app, "agentIncludeNotes")))
        let delete = element(app, "agentScope-delete")
        XCTAssertTrue(delete.exists); XCTAssertFalse(delete.isEnabled); XCTAssertFalse(isOn(delete))
        XCTAssertTrue(delete.label.contains("Not available to agents"), delete.label)
        XCTAssertTrue(text(app, "Shared projects excluded").exists)
        XCTAssertTrue(element(app, "agentProject-inbox").exists)
        let note = element(app, "agentPairingNote")
        XCTAssertTrue(note.exists); XCTAssertTrue((note.value as? String ?? note.label).contains("match the code"))
        shot(app, "agents-connect-sheet")
        // Done registers the connection: it appears in the list, waiting for its first connection.
        element(app, "agentConnectDone").click()
        XCTAssertTrue(eventually { text(app, "Waiting for its first connection").exists }, app.debugDescription)
    }

    @MainActor func testCancellingTheConnectSheetRegistersNothing() throws {
        let app = launch(["--open-settings=agents", "--agents-open-connect"]); defer { app.terminate() }
        XCTAssertTrue(element(app, "agentSnippet").waitForExistence(timeout: 12))
        element(app, "agentConnectCopy").click()      // Copy registers the code so a helper can use it at once
        element(app, "agentConnectCancel").click()    // Cancel takes an unused one back
        XCTAssertTrue(eventually { !text(app, "Waiting for its first connection").exists && self.element(app, "agentsMainSwitch").exists })
        XCTAssertFalse(text(app, "Waiting for its first connection").exists)
    }

    // MARK: Edit, pause, remove

    @MainActor func testEditPauseResumeAndRemoveAConnection() throws {
        let app = launch(["--open-settings=agents"]); defer { app.terminate() }
        let edit = element(app, "agentEdit-" + desktop)
        XCTAssertTrue(edit.waitForExistence(timeout: 12), app.debugDescription)
        edit.click()
        XCTAssertTrue(element(app, "agentEditSheet").waitForExistence(timeout: 6))
        XCTAssertTrue(isOn(element(app, "agentScope-read"))); XCTAssertTrue(isOn(element(app, "agentScope-complete")))
        XCTAssertFalse(isOn(element(app, "agentScope-change")))
        XCTAssertFalse(element(app, "agentScope-delete").isEnabled)
        // Turn Change on and save: the pills follow.
        element(app, "agentScope-change").click()
        element(app, "agentEditDone").click()
        XCTAssertTrue(eventually { !self.element(app, "agentEditSheet").exists })
        XCTAssertTrue(eventually { text(app, "Change").exists }, app.debugDescription)
        // Pause: the row says so and offers Resume.
        element(app, "agentEdit-" + desktop).click()
        XCTAssertTrue(element(app, "agentEditPause").waitForExistence(timeout: 6))
        element(app, "agentEditPause").click()
        XCTAssertTrue(eventually { element(app, "agentResume-" + self.desktop).exists }, app.debugDescription)
        element(app, "agentResume-" + desktop).click()
        XCTAssertTrue(eventually { element(app, "agentEdit-" + self.desktop).exists })
        // Remove asks first, then the row is gone.
        element(app, "agentEdit-" + desktop).click()
        XCTAssertTrue(element(app, "agentEditRemove").waitForExistence(timeout: 6))
        element(app, "agentEditRemove").click()
        let confirm = element(app, "Remove")
        XCTAssertTrue(confirm.waitForExistence(timeout: 6), app.debugDescription)
        confirm.click()
        XCTAssertTrue(eventually { !self.element(app, "agentRow-" + self.desktop).exists }, app.debugDescription)
        XCTAssertTrue(element(app, "agentRow-" + code).exists)
    }

    // MARK: Activity log

    @MainActor func testActivityLogShowsSessionsUndoAndChangedSince() throws {
        let app = launch(["--agents-open-log"]); defer { app.terminate() }
        let window = app.windows["Agent Activity"]
        XCTAssertTrue(window.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(text(app, "Claude Desktop").exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Read 42 tasks in Today, Work and Writing' OR value CONTAINS 'Read 42 tasks in Today, Work and Writing'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH '5 changes' OR value ENDSWITH '5 changes'")).firstMatch.exists, app.debugDescription)
        let changedSince = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'agentChangedSince-'"))
        XCTAssertEqual(changedSince.count, 1, "the moved task was changed later")
        let undo = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'agentUndo-'"))
        XCTAssertEqual(undo.count, 5, "four undoable changes in the first session plus the one from yesterday")
        shot(app, "agents-activity-log")
        // Undo one: the completion of “Send invoices” is reopened and its row says Undone.
        undo.element(boundBy: 3).click()
        XCTAssertTrue(eventually { app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'agentUndone-'")).count == 1 }, app.debugDescription)
        // Undo All takes back the rest of that session; the changed-since row stays.
        element(app, "agentUndoAll-" + desktop).click()
        XCTAssertTrue(eventually { app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'agentUndone-'")).count == 4 }, app.debugDescription)
        XCTAssertEqual(changedSince.count, 1)
        XCTAssertFalse(element(app, "agentUndoAll-" + desktop).isEnabled)
    }

    // MARK: Attribution

    @MainActor func testAgentRowsShowWhoAddedThemAndThePopoverHeaderOffersUndo() throws {
        let app = launch(["--section=all"]); defer { app.terminate() }
        let attribution = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'agentAttribution-'"))
        XCTAssertTrue(attribution.firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(text(app, "Claude").exists || attribution.firstMatch.label.contains("Claude"))
        shot(app, "agents-attributed-row")
        // The details popover of an agent-added task says so, with Undo.
        let title = text(app, "Book the venue for the March offsite")
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        title.click(); app.typeKey(.return, modifierFlags: [])
        let header = element(app, "agentAddedBy")
        XCTAssertTrue(header.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Added by Claude Desktop · ' OR value BEGINSWITH 'Added by Claude Desktop · '")).firstMatch.exists, app.debugDescription)
        XCTAssertTrue(element(app, "agentAddedByUndo").exists)
        shot(app, "agents-popover-header")
    }

    // MARK: The question is a panel, not a modal alert

    @MainActor func testThePairingQuestionIsANonModalPanelWithDontAllowAsDefault() throws {
        let app = launch(["--agents-show-prompt=pairing"]); defer { app.terminate() }
        let deny = element(app, "agentPromptDeny")
        XCTAssertTrue(deny.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(element(app, "agentPromptAllow").exists)
        XCTAssertEqual(element(app, "agentPromptCode").shownText, "Code 7Q4-K2M")
        // The rest of the app still answers while the question is open: the main window can be read and clicked.
        XCTAssertTrue(app.windows.count >= 2)
        XCTAssertTrue(app.outlines.firstMatch.exists || app.tables.firstMatch.exists || app.scrollViews.firstMatch.exists)
        // Return answers the default button, which is Don’t Allow, so the panel closes.
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(eventually { !deny.exists }, app.debugDescription)
    }
}
