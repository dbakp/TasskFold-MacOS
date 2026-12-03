import XCTest
@testable import TaskfoldCore

final class AgentAccessTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let on = AgentSettings(mainSwitch: true)

    private func connection(_ scopes: Set<AutomationScope> = [.read, .create], limit: AgentProjectLimit = .all,
                            notes: Bool = false, shared: Bool = false, kind: AgentKind = .claudeDesktop) -> AgentConnection {
        AgentConnection(id: "7Q4-K2M", displayName: "Claude Desktop", kind: kind, scopes: scopes, projectLimit: limit,
                        includeNotes: notes, includeShared: shared, createdAt: t0)
    }
    private func task(_ id: String, project: String? = nil, shared: Bool = false, notes: String? = "secret", done: Bool = false) -> AgentTaskSnapshot {
        AgentTaskSnapshot(id: id, title: "Task \(id)", notes: notes, projectID: project, isShared: shared, due: t0, priority: 2, isDone: done)
    }

    // MARK: Connection

    func testDeleteIsNeverGrantable() throws {
        XCTAssertFalse(AgentConnection.grantableScopes.contains(.delete))
        var c = connection([.read, .delete])
        XCTAssertEqual(c.scopes, [.read])
        c.scopes = [.read, .delete, .update]
        XCTAssertEqual(c.scopes, [.read, .update])
        let json = #"{"id":"AAA-BBB","displayName":"X","kind":"other","scopes":["tasks:delete","tasks:read"],"projectLimit":{"all":{}},"createdAt":0}"#
        let decoded = try JSONDecoder().decode(AgentConnection.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.scopes, [.read])
        XCTAssertEqual(AgentAccess.check(c, tool: .listTasks, settings: on), .allowed)
        for tool in AgentTool.allCases { XCTAssertNotEqual(tool.requiredScope, .delete) }
    }

    func testDefaultsAndCodableRoundTrip() throws {
        var rng = SystemRandomNumberGenerator()
        let c = AgentConnection.new(name: "  ", kind: .claudeCode, now: t0, using: &rng)
        XCTAssertEqual(c.scopes, [.read, .create])
        XCTAssertFalse(c.includeNotes); XCTAssertFalse(c.includeShared); XCTAssertFalse(c.paused)
        XCTAssertEqual(c.projectLimit, .all)
        XCTAssertEqual(c.displayName, "Claude Code")
        XCTAssertEqual(c.shortName, "Claude")
        XCTAssertEqual(c.secretReference, "taskfold.agent." + c.id)
        var d = connection(limit: .only(["inbox", "work"]), notes: true); d.lastUsedAt = t0
        let back = try JSONDecoder().decode(AgentConnection.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back, d)
        let text = String(decoding: try JSONEncoder().encode(d), as: UTF8.self)
        XCTAssertFalse(text.contains("secret"))
        XCTAssertEqual(AgentConnection(id: "A", displayName: "Cursor IDE", kind: .other, createdAt: t0).shortName, "Cursor")
    }

    func testPairingCodes() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let code = AgentConnection.makePairingCode(using: &rng)
            XCTAssertEqual(code.count, 7)
            XCTAssertEqual(AgentConnection.normalizedPairingCode(code), code)
            XCTAssertFalse(code.contains(where: { "01OIL".contains($0) }))
        }
        XCTAssertEqual(AgentConnection.normalizedPairingCode(" 7q4k2m "), "7Q4-K2M")
        XCTAssertEqual(AgentConnection.normalizedPairingCode("7q4-k2m"), "7Q4-K2M")
        XCTAssertNil(AgentConnection.normalizedPairingCode("7Q4-K2"))
        XCTAssertNil(AgentConnection.normalizedPairingCode("7Q4-K20"))
    }

    func testAutoPauseAfterThirtyDaysAndResume() {
        let day = 86_400.0
        var c = connection(); c.lastUsedAt = t0
        XCTAssertFalse(c.shouldAutoPause(now: t0.addingTimeInterval(30 * day - 1)))
        XCTAssertTrue(c.shouldAutoPause(now: t0.addingTimeInterval(30 * day)))
        c.applyAutoPause(now: t0.addingTimeInterval(31 * day))
        XCTAssertTrue(c.paused)
        let later = t0.addingTimeInterval(40 * day)
        XCTAssertEqual(AgentAccess.check(c, tool: .listTasks, settings: on), .denied(.paused))
        XCTAssertEqual(AgentDenial.paused.message, "This connection is paused in Taskfold Settings ▸ Agents.")
        c.resume(now: later)
        XCTAssertFalse(c.paused); XCTAssertFalse(c.shouldAutoPause(now: later.addingTimeInterval(day)))
        let unused = connection()   // never used: counts from creation
        XCTAssertTrue(unused.shouldAutoPause(now: t0.addingTimeInterval(31 * day)))
        var used = unused; used.markUsed(at: t0.addingTimeInterval(20 * day))
        XCTAssertFalse(used.shouldAutoPause(now: t0.addingTimeInterval(31 * day)))
    }

    // MARK: Authorisation

    func testScopeMapping() {
        let expected: [AgentTool: AutomationScope] = [.listTasks: .read, .getTask: .read, .listProjects: .read, .getDay: .read, .proposeSchedule: .read,
                                                      .addTasks: .create, .updateTask: .update, .completeTask: .complete, .reopenTask: .complete]
        XCTAssertEqual(Set(AgentTool.allCases), Set(expected.keys))
        for (tool, scope) in expected { XCTAssertEqual(tool.requiredScope, scope, tool.rawValue) }
        XCTAssertFalse(AgentTool.listTasks.isWrite); XCTAssertTrue(AgentTool.addTasks.isWrite)
    }

    func testReadAndCreateScopesRejectCompleteWithScopeError() {
        let c = connection([.read, .create])
        XCTAssertEqual(AgentAccess.check(c, tool: .completeTask, targets: [AgentTarget(taskID: "1")], settings: on), .denied(.scopeMissing(.complete)))
        XCTAssertEqual(AgentAccess.check(c, tool: .reopenTask, settings: on), .denied(.scopeMissing(.complete)))
        XCTAssertEqual(AgentAccess.check(c, tool: .updateTask, settings: on), .denied(.scopeMissing(.update)))
        XCTAssertEqual(AgentAccess.check(c, tool: .listTasks, settings: on), .allowed)
        XCTAssertEqual(AgentAccess.check(c, tool: .addTasks, itemCount: 1, settings: on), .allowed)
        XCTAssertEqual(AgentAccess.check(connection([.create]), tool: .getDay, settings: on), .denied(.scopeMissing(.read)))
        XCTAssertEqual(AgentAccess.check(connection([.read, .complete, .update]), tool: .completeTask, targets: [AgentTarget(taskID: "1")], settings: on), .allowed)
    }

    func testMainSwitchOffDeniesEverythingAndPausedToo() {
        var c = connection([.read, .create, .update, .complete])
        for tool in AgentTool.allCases {
            XCTAssertEqual(AgentAccess.check(c, tool: tool, itemCount: 1, settings: AgentSettings(mainSwitch: false)), .denied(.mainSwitchOff), tool.rawValue)
        }
        c.paused = true
        for tool in AgentTool.allCases { XCTAssertEqual(AgentAccess.check(c, tool: tool, itemCount: 1, settings: on), .denied(.paused), tool.rawValue) }
    }

    func testProjectLimit() {
        let c = connection([.read, .update], limit: .only(["inbox", "work"]))
        XCTAssertEqual(AgentAccess.check(c, tool: .getTask, targets: [AgentTarget(projectID: "work")], settings: on), .allowed)
        XCTAssertEqual(AgentAccess.check(c, tool: .getTask, targets: [AgentTarget(projectID: nil)], settings: on), .allowed)
        XCTAssertEqual(AgentAccess.check(c, tool: .getTask, targets: [AgentTarget(projectID: "writing")], settings: on), .denied(.projectOutsideLimit))
        XCTAssertEqual(AgentAccess.check(c, tool: .updateTask, targets: [AgentTarget(projectID: "work"), AgentTarget(projectID: "writing")], settings: on), .denied(.projectOutsideLimit))
        XCTAssertFalse(AgentProjectLimit.only([]).allows(projectID: nil))
        XCTAssertTrue(AgentProjectLimit.all.allows(projectID: "anything"))
    }

    func testSharedProjectsExcludedUnlessAllowed() {
        let shared = AgentTarget(projectID: "team", isShared: true)
        XCTAssertEqual(AgentAccess.check(connection(), tool: .getTask, targets: [shared], settings: on), .denied(.sharedProjectExcluded))
        XCTAssertEqual(AgentAccess.check(connection(shared: true), tool: .getTask, targets: [shared], settings: on), .allowed)
        // The limit still applies to a shared project that is allowed.
        XCTAssertEqual(AgentAccess.check(connection(limit: .only(["work"]), shared: true), tool: .getTask, targets: [shared], settings: on), .denied(.projectOutsideLimit))
    }

    func testAddTasksCapOfTwentyFive() {
        let c = connection()
        XCTAssertEqual(AgentAccess.check(c, tool: .addTasks, itemCount: 25, settings: on), .allowed)
        XCTAssertEqual(AgentAccess.check(c, tool: .addTasks, itemCount: 26, settings: on), .denied(.tooManyToAdd(max: 25)))
        XCTAssertEqual(AgentAccess.check(c, tool: .addTasks, itemCount: 0, settings: on), .denied(.nothingToAdd))
        XCTAssertEqual(AgentDenial.tooManyToAdd(max: 25).message, "Add at most 25 tasks per call.")
        XCTAssertEqual(AgentAccess.check(connection(limit: .only(["work"])), tool: .addTasks, targets: [AgentTarget(projectID: "writing")], itemCount: 3, settings: on), .denied(.projectOutsideLimit))
    }

    func testRedactionFiltersProjectsSharedAndNotes() {
        let tasks = [task("a", project: "work"), task("b", project: "writing"), task("c", project: "work", shared: true), task("d", project: nil)]
        let c = connection(limit: .only(["work", "inbox"]))
        let out = AgentAccess.redact(tasks, for: c)
        XCTAssertEqual(out.map(\.id), ["a", "d"])
        XCTAssertTrue(out.allSatisfy { $0.notes == nil })
        XCTAssertEqual(AgentAccess.redact(tasks, for: connection(limit: .only(["work", "inbox"]), notes: true)).first?.notes, "secret")
        XCTAssertEqual(AgentAccess.redact(tasks, for: connection(limit: .only(["work", "inbox"]), shared: true)).map(\.id), ["a", "c", "d"])
        XCTAssertNil(AgentAccess.redact(task("x", project: "writing"), for: c))
        XCTAssertEqual(tasks[0].notes, "secret")   // the input is untouched
        let projects = [AgentProjectInfo(id: "work", name: "Work"), AgentProjectInfo(id: "writing", name: "Writing"), AgentProjectInfo(id: "team", name: "Team", isShared: true)]
        XCTAssertEqual(AgentAccess.visibleProjects(projects, for: connection(limit: .only(["work", "team"]))).map(\.id), ["work"])
        XCTAssertEqual(AgentAccess.visibleProjects(projects, for: connection(shared: true)).map(\.id), ["work", "writing", "team"])
    }

    // MARK: Guards

    func testBulkThreshold() {
        XCTAssertEqual(AgentGuards.bulkGate(changing: 10), .proceed)
        XCTAssertEqual(AgentGuards.bulkGate(changing: 11), .needsConfirmation(count: 11))
        XCTAssertEqual(AgentGuards.bulkGate(changing: 14), .needsConfirmation(count: 14))
        XCTAssertEqual(AgentGuards.bulkGate(changing: 14, threshold: 20), .proceed)
        XCTAssertEqual(AgentGuards.bulkGate(changing: 3, threshold: 2), .needsConfirmation(count: 3))
        XCTAssertEqual(AgentGuards.bulkGate(changing: 1, threshold: 0), .proceed)
        XCTAssertEqual(AgentSettings().bulkThreshold, 10)
    }

    func testRateLimitBurstAndEdges() {
        var limiter = AgentRateLimiter()
        for _ in 0..<60 { XCTAssertEqual(limiter.consume(at: t0), .allowed) }
        XCTAssertEqual(limiter.consume(at: t0), .limited(retryAfter: 1))
        XCTAssertEqual(limiter.consume(at: t0.addingTimeInterval(0.5)), .limited(retryAfter: 1))
        XCTAssertEqual(limiter.consume(at: t0.addingTimeInterval(1)), .allowed)
        XCTAssertEqual(limiter.consume(at: t0.addingTimeInterval(1)), .limited(retryAfter: 1))
        // A full minute later the bucket is full again, and never over capacity.
        XCTAssertEqual(limiter.consume(60, at: t0.addingTimeInterval(1000)), .allowed)
        XCTAssertEqual(limiter.consume(at: t0.addingTimeInterval(1000)), .limited(retryAfter: 1))
    }

    func testRateLimitMultiAndClockEdges() {
        var limiter = AgentRateLimiter()
        XCTAssertEqual(limiter.consume(25, at: t0), .allowed)
        XCTAssertEqual(limiter.consume(25, at: t0), .allowed)
        XCTAssertEqual(limiter.consume(25, at: t0), .limited(retryAfter: 15))   // all or nothing: 10 left, needs 15 more
        XCTAssertEqual(limiter.consume(10, at: t0), .allowed)
        XCTAssertEqual(limiter.consume(61, at: t0), .limited(retryAfter: .infinity))
        // Clock moving backwards neither refills nor crashes.
        XCTAssertEqual(limiter.consume(at: t0.addingTimeInterval(-30)), .limited(retryAfter: 1))
        XCTAssertEqual(limiter.consume(at: t0.addingTimeInterval(1)), .allowed)
    }

    func testRateLimitsAreIndependentPerConnection() {
        var limits = AgentRateLimits()
        XCTAssertEqual(limits.consume(60, connectionID: "AAA-AAA", at: t0), .allowed)
        XCTAssertEqual(limits.consume(1, connectionID: "AAA-AAA", at: t0), .limited(retryAfter: 1))
        XCTAssertEqual(limits.consume(1, connectionID: "BBB-BBB", at: t0), .allowed)
    }

    // MARK: Activity log

    private func addedEntry(_ id: String, at time: Date, connection c: AgentConnection? = nil) -> AgentActivityEntry {
        .added(c ?? connection(), time: time, task: task(id))
    }

    func testReadSummary() {
        XCTAssertEqual(AgentActivityLog.readSummary(count: 42, places: ["Today", "Work", "Writing"]), "Read 42 tasks in Today, Work and Writing")
        XCTAssertEqual(AgentActivityLog.readSummary(count: 1, places: ["Inbox"]), "Read 1 task in Inbox")
        XCTAssertEqual(AgentActivityLog.readSummary(count: 5, places: ["Today", "Work"]), "Read 5 tasks in Today and Work")
        XCTAssertEqual(AgentActivityLog.readSummary(count: 0, places: []), "Read 0 tasks")
        XCTAssertEqual(AgentActivityEntry.read(connection(), time: t0, taskCount: 42, places: ["Today"]).summary, "Read 42 tasks in Today")
    }

    func testSessionGroupingGapUnderTwoMinutes() {
        let a = connection(), b = AgentConnection(id: "BBB-BBB", displayName: "Other", kind: .other, createdAt: t0)
        var log = AgentActivityLog()
        for s in [0.0, 60, 119, 238, 239] { log.append(addedEntry("t\(Int(s))", at: t0.addingTimeInterval(s), connection: a)) }   // chain: gaps 60, 59, 119, 1
        log.append(addedEntry("x", at: t0.addingTimeInterval(240), connection: a))
        log.append(addedEntry("y", at: t0.addingTimeInterval(500), connection: a))                                                 // gap 260: new session
        log.append(addedEntry("o", at: t0.addingTimeInterval(10), connection: b))
        log.append(addedEntry("p", at: t0.addingTimeInterval(130), connection: b))                                                  // gap exactly 120: new session
        let sessions = log.sessions()
        XCTAssertEqual(sessions.count, 4)
        XCTAssertEqual(sessions.filter { $0.connectionID == a.id }.map { $0.entries.count }.sorted(), [1, 6])
        XCTAssertEqual(sessions.filter { $0.connectionID == b.id }.map { $0.entries.count }, [1, 1])
        XCTAssertEqual(sessions.first?.entries.first?.taskID, "y")          // newest first
        let big = sessions.first { $0.entries.count == 6 }!
        XCTAssertEqual(big.start, t0); XCTAssertEqual(big.end, t0.addingTimeInterval(240)); XCTAssertEqual(big.changeCount, 6)
    }

    func testSessionSeparatesReadsFromChangesAndOutOfOrderInput() {
        var log = AgentActivityLog()
        log.append(.added(connection(), time: t0.addingTimeInterval(30), task: task("n")))
        log.append(.read(connection(), time: t0, taskCount: 42, places: ["Today", "Work", "Writing"]))
        let s = log.sessions()
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].entries.map(\.kind), [.read, .added])
        XCTAssertEqual(s[0].changeCount, 1)
        XCTAssertEqual(s[0].readSummaries, ["Read 42 tasks in Today, Work and Writing"])
        XCTAssertEqual(s[0].connectionName, "Claude")
        XCTAssertEqual(AgentActivityLog().sessions().count, 0)
    }

    func testRetentionPruning() {
        let day = 86_400.0, now = t0.addingTimeInterval(100 * day)
        var log = AgentActivityLog()
        log.append(addedEntry("old", at: now.addingTimeInterval(-30 * day - 1)))
        log.append(addedEntry("edge", at: now.addingTimeInterval(-30 * day)))
        log.append(addedEntry("new", at: now.addingTimeInterval(-1 * day)))
        XCTAssertEqual(log.pruned(now: now).entries.compactMap(\.taskID), ["edge", "new"])
        XCTAssertEqual(log.pruned(now: now, days: 7).entries.compactMap(\.taskID), ["new"])
        XCTAssertEqual(log.entries.count, 3)   // pure
    }

    func testLogCodableRoundTrip() throws {
        var log = AgentActivityLog()
        log.append(addedEntry("a", at: t0))
        log.append(.read(connection(), time: t0, taskCount: 3, places: ["Work"]))
        let back = try JSONDecoder().decode(AgentActivityLog.self, from: JSONEncoder().encode(log))
        XCTAssertEqual(back, log)
    }

    // MARK: Undo

    func testChangedEntryRecordsOnlyDifferingFields() {
        let before = task("1"), after = { var t = task("1"); t.title = "New"; t.priority = 1; return t }()
        let entry = AgentActivityEntry.changed(connection(), time: t0, before: before, after: after)
        XCTAssertEqual(Set(entry.after.keys), ["title", "priority"])
        XCTAssertEqual(entry.before, ["title": "Task 1", "priority": "2"])
        XCTAssertEqual(entry.taskTitle, "New")
    }

    func testUndoInverses() {
        let c = connection([.read, .create, .update, .complete])
        let original = task("1")
        let edited = { var t = original; t.title = "Edited"; t.due = nil; return t }()
        // add: delete the created task (the only delete agents can cause)
        XCTAssertEqual(AgentUndo.plan(for: .added(c, time: t0, task: original), current: original), .available(.deleteCreatedTask(taskID: "1")))
        // change: restore before-values
        let changed = AgentActivityEntry.changed(c, time: t0, before: original, after: edited)
        XCTAssertEqual(AgentUndo.plan(for: changed, current: edited),
                       .available(.restoreFields(taskID: "1", values: ["title": "Task 1", "due": AgentField.format(t0)])))
        // complete <-> reopen
        var done = original; done.isDone = true
        XCTAssertEqual(AgentUndo.plan(for: .completed(c, time: t0, task: original), current: done), .available(.reopen(taskID: "1")))
        XCTAssertEqual(AgentUndo.plan(for: .reopened(c, time: t0, task: done), current: original), .available(.complete(taskID: "1")))
    }

    func testChangedSinceDisablesUndo() {
        let c = connection()
        let original = task("1")
        let edited = { var t = original; t.title = "Edited"; return t }()
        let changed = AgentActivityEntry.changed(c, time: t0, before: original, after: edited)
        var later = edited; later.title = "Someone else"
        XCTAssertEqual(AgentUndo.plan(for: changed, current: later), .changedSince)
        XCTAssertTrue(AgentUndo.changedSince(changed, current: later))
        // a field the agent didn't touch changing later does not block the undo
        var otherField = edited; otherField.priority = 4
        XCTAssertEqual(AgentUndo.plan(for: changed, current: otherField), .available(.restoreFields(taskID: "1", values: ["title": "Task 1"])))
        // completed by the agent, then reopened by the user
        let completed = AgentActivityEntry.completed(c, time: t0, task: original)
        XCTAssertEqual(AgentUndo.plan(for: completed, current: original), .changedSince)
        // added, then edited later
        XCTAssertEqual(AgentUndo.plan(for: .added(c, time: t0, task: original), current: edited), .changedSince)
    }

    func testUndoUnavailableStates() {
        let c = connection(), original = task("1")
        XCTAssertEqual(AgentUndo.plan(for: .added(c, time: t0, task: original), current: nil), .taskGone)
        XCTAssertEqual(AgentUndo.plan(for: .read(c, time: t0, taskCount: 1, places: []), current: original), .notUndoable)
        var undone = AgentActivityEntry.added(c, time: t0, task: original); undone.undoneAt = t0
        XCTAssertEqual(AgentUndo.plan(for: undone, current: original), .alreadyUndone)
    }

    func testUndoAllSkipsChangedSinceAndUnwindsNewestFirst() {
        let c = connection([.read, .create, .update, .complete])
        let a = task("a"), b = task("b"), n = task("n")
        let edited = { var t = a; t.title = "A2"; return t }()
        var log = AgentActivityLog()
        log.append(.added(c, time: t0, task: n))
        log.append(.changed(c, time: t0.addingTimeInterval(10), before: a, after: edited))
        log.append(.completed(c, time: t0.addingTimeInterval(20), task: b))
        log.append(.read(c, time: t0.addingTimeInterval(25), taskCount: 3, places: []))
        let session = log.sessions()[0]
        var bDone = b; bDone.isDone = true
        var nTouched = n; nTouched.title = "Edited by me"
        let plans = AgentUndo.planAll(for: session, current: ["a": edited, "b": bDone, "n": nTouched])
        XCTAssertEqual(plans.map(\.entry.kind), [.completed, .changed, .added])
        XCTAssertEqual(plans[0].plan, .available(.reopen(taskID: "b")))
        XCTAssertEqual(plans[1].plan, .available(.restoreFields(taskID: "a", values: ["title": "Task a"])))
        XCTAssertEqual(plans[2].plan, .changedSince)
    }

    // MARK: Attribution

    func testAttributionWindowTwentyFourHours() {
        let hour = 3_600.0
        var log = AgentActivityLog()
        log.append(.added(connection(), time: t0, task: task("fresh")))
        log.append(.added(connection(), time: t0.addingTimeInterval(-2 * hour), task: task("edge")))
        log.append(.added(connection(), time: t0.addingTimeInterval(-30 * hour), task: task("stale")))
        log.append(.read(connection(), time: t0, taskCount: 1, places: []))
        let now = t0.addingTimeInterval(22 * hour)
        var map = log.attributions(now: now)
        XCTAssertEqual(Set(map.keys), ["fresh", "edge"])      // edge is exactly 24 h old: still shown
        XCTAssertEqual(map["fresh"]?.shortName, "Claude")
        XCTAssertEqual(map["fresh"]?.kind, .added)
        map = log.attributions(now: t0.addingTimeInterval(24 * hour + 1))
        XCTAssertTrue(map.isEmpty)   // both past 24 h
        XCTAssertEqual(log.attributions(now: t0.addingTimeInterval(25 * hour), windowHours: 48).keys.sorted(), ["edge", "fresh"])
        XCTAssertTrue(log.attributions(now: t0, windowHours: 0).keys.contains("fresh"))
        XCTAssertFalse(log.attributions(now: t0.addingTimeInterval(1), windowHours: 0).keys.contains("fresh"))
    }

    func testAttributionUsesLatestWriteAndSkipsUndone() {
        let c = connection([.read, .create, .update, .complete])
        let a = task("a"), edited = { var t = a; t.title = "A2"; return t }()
        var log = AgentActivityLog()
        log.append(.added(c, time: t0, task: a))
        log.append(.changed(c, time: t0.addingTimeInterval(60), before: a, after: edited))
        XCTAssertEqual(log.attributions(now: t0.addingTimeInterval(120))["a"]?.kind, .changed)
        log.entries[1].undoneAt = t0.addingTimeInterval(90)
        XCTAssertEqual(log.attributions(now: t0.addingTimeInterval(120))["a"]?.kind, .added)
        XCTAssertEqual(log.addedBy(taskID: "a")?.time, t0)
        XCTAssertNil(log.addedBy(taskID: "zzz"))
        XCTAssertNotNil(log.addedBy(taskID: "a"))   // permanent: no window
    }
}
