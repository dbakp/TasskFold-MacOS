import XCTest

/// Phase 11.13 on the Mac: the morning card and the wrap-up card on Today, reached with `--briefing-fixture=<state>`. The fixture
/// pins the clock the cards read (08:12, or 17:48 for the wrap-up) to today's date, so these pass at any hour. Demo data only.
final class BriefingUITests: XCTestCase {
    override func setUp() { super.setUp(); continueAfterFailure = false }

    @MainActor private func launch(_ variant: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--briefing-fixture=\(variant)", "-appearance", "light"]
        app.launch()
        return app
    }
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func text(_ e: XCUIElement) -> String { let v = "\(e.value ?? "")"; return v.isEmpty ? e.label : v }
    @MainActor private func eventually(_ timeout: TimeInterval = 8, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if condition() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return condition()
    }
    /// Today has loaded when its title is on screen; a card that is absent is then really absent.
    @MainActor private func todayLoaded(_ app: XCUIApplication) { XCTAssertTrue(element(app, "listTitle").waitForExistence(timeout: 15), app.debugDescription) }
    @MainActor private func morningCard(_ app: XCUIApplication) -> XCUIElement {
        let card = element(app, "briefingMorningCard")
        XCTAssertTrue(card.waitForExistence(timeout: 15), app.debugDescription)
        return card
    }

    /// Acceptance 1 (shown): an unplanned day at 08:12 shows the card, with the three facts and the one button.
    @MainActor func testMorningCardShowsTheFactsAndTheButtons() {
        let app = launch("morning"); defer { app.terminate() }
        let card = morningCard(app)
        let weekday = Date().formatted(.dateTime.weekday(.wide))
        XCTAssertTrue(card.label.hasPrefix(weekday + " at a glance. "), card.label)
        XCTAssertTrue(card.label.contains("3 meetings, first at 9:30"), card.label)
        XCTAssertTrue(card.label.contains("4 hours 30 minutes free"), card.label)
        XCTAssertTrue(card.label.contains("6 planned, 3 hours 45 minutes, fits with 45 minutes to spare"), card.label)
        XCTAssertTrue(card.label.contains("Consider dropping Tidy the downloads folder. Overdue for 9 days"), card.label)
        XCTAssertEqual(element(app, "briefingPrimary").label, "Schedule My Day")
        XCTAssertTrue(element(app, "briefingNotToday").exists)
        XCTAssertTrue(element(app, "briefingSomeday").exists)
        XCTAssertFalse(element(app, "briefingWrapUpCard").exists, "one card at a time")
    }

    /// Acceptance 1 (dismissed): "Not today" removes the card and it does not come back.
    @MainActor func testNotTodayHidesTheCardAndItStaysHidden() {
        let app = launch("morning"); defer { app.terminate() }
        _ = morningCard(app)
        element(app, "briefingNotToday").click()
        XCTAssertTrue(eventually { !self.element(app, "briefingMorningCard").exists }, "the card leaves")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertFalse(element(app, "briefingMorningCard").exists, "and stays gone")
    }
    @MainActor func testADismissedDayShowsNoCard() {
        let app = launch("dismissed"); defer { app.terminate() }
        todayLoaded(app)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertFalse(element(app, "briefingMorningCard").exists)
    }
    @MainActor func testAPlannedDayShowsNoCard() {
        let app = launch("planned"); defer { app.terminate() }
        todayLoaded(app)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertFalse(element(app, "briefingMorningCard").exists)
    }
    @MainActor func testNothingPlannedAndNothingOverdueShowsNoCard() {
        let app = launch("quiet"); defer { app.terminate() }
        todayLoaded(app)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertFalse(element(app, "briefingMorningCard").exists)
        XCTAssertFalse(element(app, "briefingWrapUpCard").exists)
    }

    /// Acceptance 2: Someday moves the suggested task out of Today with the usual undo.
    @MainActor func testSomedayMovesTheSuggestionAndUndoBringsItBack() {
        let app = launch("morning"); defer { app.terminate() }
        _ = morningCard(app)
        let row = app.staticTexts["title-br-downloads"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the task is overdue in Today")
        element(app, "briefingSomeday").click()
        XCTAssertTrue(eventually { !row.exists }, "it left Today for Someday")
        XCTAssertTrue(eventually { !self.element(app, "briefingSomeday").exists }, "and the card has nothing left to suggest")
        XCTAssertTrue(element(app, "confirmationToast").waitForExistence(timeout: 5), "the usual toast")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["title-br-downloads"].waitForExistence(timeout: 8), "Undo puts it back")
        XCTAssertTrue(element(app, "briefingSomeday").waitForExistence(timeout: 8), "and the suggestion returns")
    }

    /// Acceptance 3: the fit line says what does not fit, in words VoiceOver reads too.
    @MainActor func testTheFitLineNamesTheOverrun() {
        let app = launch("amber"); defer { app.terminate() }
        let card = morningCard(app)
        XCTAssertTrue(card.label.contains("7 planned, 5 hours 45 minutes, about 1 hour 15 minutes more than your free time"), card.label)
    }

    /// Without calendar access the first line falls back to working hours.
    @MainActor func testWithoutCalendarAccessTheCardUsesWorkingHours() {
        let app = launch("nocalendar"); defer { app.terminate() }
        let card = morningCard(app)
        XCTAssertTrue(card.label.contains("8 hours of working hours"), card.label)
        XCTAssertFalse(card.label.contains("meetings"), card.label)
    }

    /// The primary button follows the estimates: Schedule My Day opens the Day view's proposal.
    @MainActor func testScheduleMyDayOpensTheProposal() {
        let app = launch("morning"); defer { app.terminate() }
        _ = morningCard(app)
        element(app, "briefingPrimary").click()
        XCTAssertTrue(element(app, "scheduleProposalHeader").waitForExistence(timeout: 15), app.debugDescription)
    }
    /// With no estimates the button reads Plan My Day and opens Plan your day at the Estimate step.
    @MainActor func testWithoutEstimatesTheButtonOpensPlanYourDay() {
        let app = launch("noestimates"); defer { app.terminate() }
        _ = morningCard(app)
        XCTAssertEqual(element(app, "briefingPrimary").label, "Plan My Day")
        XCTAssertTrue(morningCard(app).label.contains("6 planned, no estimates yet"), morningCard(app).label)
        element(app, "briefingPrimary").click()
        XCTAssertTrue(element(app, "dayPlanSteps").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element(app, "dayPlanEstimateRow").waitForExistence(timeout: 10), "it opens at the Estimate step")
    }

    /// Design review phase 12, item 5: after hours the wrap-up card carries the one "Shut Down"; the header's own
    /// "Shut down" capsule is hidden while the card shows, and returns to offer the plan once the day is not after hours.
    @MainActor func testWrapUpCardLeavesOneShutDown() {
        let app = launch("wrapup"); defer { app.terminate() }
        XCTAssertTrue(element(app, "briefingWrapUpCard").waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(element(app, "briefingShutDown").exists, "the card keeps its Shut Down")
        XCTAssertEqual(element(app, "briefingShutDown").label, "Shut Down")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(element(app, "dayShutdown").exists, "the header capsule is hidden while the wrap-up card shows")
        let shutDowns = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Shut down"))
        XCTAssertEqual(shutDowns.count, 1, "one Shut Down on Today\n" + app.debugDescription)
        // The morning keeps its header capsule: hiding is tied to the wrap-up card, not to the fixture.
        let morning = launch("morning"); defer { morning.terminate() }
        todayLoaded(morning)
        XCTAssertTrue(element(morning, "planDay").waitForExistence(timeout: 10), morning.debugDescription)
    }

    /// Acceptance 4: at 17:48 with two open tasks the wrap-up card shows; Shut Down opens the existing flow; once the day is
    /// closed the card is gone.
    @MainActor func testWrapUpCardOpensShutdownAndLeavesAfterIt() {
        let app = launch("wrapup"); defer { app.terminate() }
        let card = element(app, "briefingWrapUpCard")
        XCTAssertTrue(card.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(element(app, "briefingWrapUpText").label == "Wrap up the day. 5 done, 2 still open", element(app, "briefingWrapUpText").label)
        XCTAssertFalse(element(app, "briefingMorningCard").exists, "one card at a time")
        element(app, "briefingShutDown").click()
        let all = element(app, "shutdownAllTomorrow")
        XCTAssertTrue(all.waitForExistence(timeout: 10), app.debugDescription)
        all.click()
        let close = element(app, "shutdownClose")
        XCTAssertTrue(close.waitForExistence(timeout: 10), app.debugDescription)
        close.click()
        let done = element(app, "shutdownDoneButton")
        XCTAssertTrue(done.waitForExistence(timeout: 10), app.debugDescription)
        done.click()
        XCTAssertTrue(eventually(10) { !self.element(app, "briefingWrapUpCard").exists }, "Shutdown has run, so the card is gone")
    }

    /// Two numbers on one screen never disagree: the card's capacity and overrun are the Today ring's.
    @MainActor func testTheCardAndTheRingAgreeInEveryState() {
        for (variant, ring, card) in [("morning", "of 4 hours 30 minutes free", "4 hours 30 minutes free"),
                                      ("nocalendar", "of 8 hours free", "8 hours of working hours"),
                                      ("amber", "1 hour 15 minutes over", "about 1 hour 15 minutes more than your free time")] {
            let app = launch(variant)
            let label = morningCard(app).label
            let ringLabel = element(app, "todayRing").label
            XCTAssertTrue(ringLabel.contains(ring), "\(variant): ring \(ringLabel)")
            XCTAssertTrue(label.contains(card), "\(variant): card \(label)")
            if variant != "amber" { XCTAssertTrue(ringLabel.contains("3 hours 45 minutes planned"), ringLabel); XCTAssertTrue(label.contains("3 hours 45 minutes"), label) }
            app.terminate()
        }
    }
}
