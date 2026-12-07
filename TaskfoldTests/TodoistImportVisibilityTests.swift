import XCTest
@testable import TaskfoldCore

/// A Todoist import must show up, and a refused queued change must never hold the read back.
final class TodoistImportVisibilityTests: XCTestCase {
    private func fixture() throws -> [String: JSON] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "todoist-import-rows-v1", withExtension: "json", subdirectory: "Fixtures"))
        return try TaskfoldJSONDecoder().decode([String: JSON].self, from: Data(contentsOf: url))
    }
    /// Rows and boundary captured from a local server after `taskfold_import_todoist` (24 imported + 7 own projects).
    func testImportedRowsSurviveTheWorkspaceReadAndShowInTheCatalog() throws {
        let f = try fixture()
        let raw = f["boundary"]!.object, account = raw["account"]!.text
        let boundary = try TeamWorkspaceBoundary(raw, account: account, origin: "https://backend.example")
        var tables: [String: [Record]] = [:]
        for t in ["projects", "sections", "tasks"] { tables[t] = f[t]!.list.map { Record($0.object) } }
        let cache = try TeamWorkspaceCache(boundary: boundary, previous: nil, pending: [], tasks: tables["tasks"]!)
        let scope = WorkspaceRefreshPreparation.Scope(workspace: .init(account: account, generation: UUID()), session: UUID(), source: UUID(), presentation: UUID(), access: UUID(), reviewing: false)
        let prepared = try WorkspaceRefreshPreparation.prepare(snapshot: Snapshot(), tables: tables, cache: cache, preserveDrafts: false, scope: scope)
        let visible = cache.presentation(prepared.encoding.snapshot)
        XCTAssertEqual(visible["projects"]?.count, 31)
        XCTAssertEqual(visible["sections"]?.count, 2)
        XCTAssertEqual(ProjectOrganization.Catalog(visible["projects"] ?? []).active.count, 31)
        let dated = try XCTUnwrap(visible["tasks"]?.first { $0.title == "Dated" })
        XCTAssertEqual(dated.string("due_date"), "2026-12-10")
        XCTAssertFalse(dated.string("project_id").isEmpty)
    }
    func testDeletingAProjectMovesParentsBeforeTheirSubtasks() {
        func task(_ id: String, parent: String = "") -> Record { Record(["id": .string(id), "parent_id": parent.isEmpty ? .null : .string(parent), "project_id": .string("p")]) }
        let rows = [task("grandchild", parent: "child"), task("loose"), task("child", parent: "root"), task("root")]
        XCTAssertEqual(ProjectOrganization.parentsFirst(rows).map(\.id), ["loose", "root", "child", "grandchild"])
        let cycle = [task("a", parent: "b"), task("b", parent: "a")]
        XCTAssertEqual(Set(ProjectOrganization.parentsFirst(cycle).map(\.id)), ["a", "b"])
    }
    func testOnlyPlainServerRefusalsParkAQueuedChange() {
        XCTAssertTrue(SendRefusal.isRefusal(AppFailure(message: "Sync paused: A subtask must stay in the same project as its parent")))
        XCTAssertFalse(SendRefusal.isRefusal(AppFailure(message: "TASKFOLD_CONFLICT: This older queued edit needs review before replacing synced values.")))
        XCTAssertFalse(SendRefusal.isRefusal(CancellationError()))
        XCTAssertFalse(SendRefusal.isRefusal(AccountSessionAuthorizationRequired()))
        XCTAssertFalse(SendRefusal.isRefusal(URLError(.notConnectedToInternet)))
    }
    func testRefusedHeadMovesBehindIndependentChangesButNeverPastItsOwnRecord() {
        func change(_ table: String, _ id: String, _ method: String = "PATCH") -> Mutation { Mutation(table: table, recordID: id, method: method, fields: [:]) }
        let head = change("tasks", "child"), root = change("tasks", "root"), section = change("sections", "s", "DELETE")
        XCTAssertEqual(SendRefusal.rotated([head, root, section], refused: [head.id])?.map(\.recordID), ["root", "s", "child"])
        XCTAssertNil(SendRefusal.rotated([head, change("tasks", "child", "DELETE")], refused: [head.id]), "Same record keeps its order")
        XCTAssertNil(SendRefusal.rotated([head, root], refused: [head.id, root.id]), "Everything refused: stop and read")
        XCTAssertNil(SendRefusal.rotated([head], refused: [head.id]))
        XCTAssertTrue(SendRefusal.notice(refused: 3, reason: "x").contains("3 saved changes"))
    }
}
