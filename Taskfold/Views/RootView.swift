import SwiftUI
import AppKit
import CoreSpotlight

struct RootView: View {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.undoManager) private var undoManager
    @Environment(\.scenePhase) private var phase
    @State private var realtimeGate = RealtimeIdleGate(grace: SyncTiming.realtimeInactiveGrace, held: true)
    @State private var pinnedNote: PinnedNoteRequest?
    @State private var pulseRequest: ProjectPulseRequest?
    @State private var mentionsRequest: MentionsRequest?
    @State private var insightsRequest:InsightsRequest?
    @State private var weeklyReviewRequest: WeeklyReviewRequest?
    @State private var focusRequest: FocusSessionRequest?
    @State private var inboxReview: InboxReviewRequest?
    /// Tools opened from menus (the sidebar foot and the menu bar): see `Workspace.Tool`.
    @State private var toolSheet: Workspace.Tool?
    @Environment(\.openSettings) private var openSettings
    @AppStorage("mac.pendingInvitations") private var pendingInvitations = false
    private var labelsInput: Binding<BulkTaskLabelsRequest?> { Binding(get: { workspace.bulkLabels }, set: { workspace.bulkLabels = $0 }) }
    private var assignmentInput: Binding<BulkTaskAssignmentRequest?> { Binding(get: { workspace.bulkAssignment }, set: { workspace.bulkAssignment = $0 }) }
    private var planningInput: Binding<BulkTaskPlanningRequest?> { Binding(get: { workspace.bulkPlanning }, set: { workspace.bulkPlanning = $0 }) }
    private var planningRequest: Binding<TeamTaskPlanningRequest?> { Binding(get: { workspace.teamTaskPlanning }, set: { workspace.teamTaskPlanning = $0 }) }
    var body: some View {
        @Bindable var store = store
        Group {
            if store.signedIn {
                VStack(spacing: 0) {
                    if store.accessRecoveryPending { AccessRecoveryBanner() }
                    FocusFilterBanner()
                    WorkspaceView()
                }.transition(.opacity)
            }
            else { AuthView().transition(.opacity) }
        }
        .disabled(store.signingOut)
        .overlay {
            if store.signingOut {
                ProgressView("Signing out…").padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .animation(Motion.respecting(reduceMotion, Motion.layout), value: store.signedIn)
        .sheet(isPresented: Binding(get: { workspace.signInRequested && store.localMode }, set: { workspace.signInRequested = $0 })) { SignInSheet() }
        .alert("Bring your tasks over?", isPresented: Binding(get: { store.localTransferOffer != nil }, set: { if !$0 { store.declineLocalTransfer() } })) {
            Button("Bring them over") { store.acceptLocalTransfer() }.keyboardShortcut(.defaultAction)
            Button("Keep them separate", role: .cancel) { store.declineLocalTransfer() }
        } message: { Text("Bring \(store.localTransferOffer?.summary ?? "your tasks") from this Mac into your account? Starter tasks are left out.") }
        .onAppear { workspace.reduceMotion = reduceMotion; workspace.undoManager = undoManager; workspace.workspaceChanged(account: store.userID, generation: store.workspaceGeneration); seed(); workspace.observeDayRing() }
        .onChange(of: store.userID) { _, _ in workspace.workspaceChanged(account: store.userID, generation: store.workspaceGeneration) }
        .onChange(of: store.signedIn) { _, signedIn in if !signedIn { workspace.clearNavigationMemory() } }
        .onChange(of: reduceMotion) { _, value in workspace.reduceMotion = value }
        #if DEBUG
        // Counters for the UI tests, present on every screen: how often the ring closed, how often its cue sounded, and how many of
        // today's tasks the store (not a lingering row) says are done.
        .overlay(alignment: .bottomTrailing) {
            let ring = DayPlan.todayRing(store.tasks, events: [], on: Date(), hours: store.workingHours, calendar: .current)
            Color.clear.frame(width: 1, height: 1).accessibilityElement()
                .accessibilityIdentifier("craftCounters")
                .accessibilityLabel("close=\(workspace.ringCloseCount) sound=\(CompletionSound.ringPlays) done=\(ring.doneCount) of=\(ring.taskCount)")
        }
        #endif
        // Phase 11.15: the ring closes from any way of completing a task. One observer, no per-path trigger.
        .onChange(of: store.taskRevision) { _, _ in workspace.observeDayRing() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in workspace.forgetObservedRing(); workspace.observeDayRing() }
        .onChange(of: undoManager) { _, value in workspace.undoManager = value }
        .environment(\.startInboxReview, startInboxReview)
        .environment(\.openPinnedNotes, { pinnedNote = PinnedNoteRequest(workspace: WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration)) })
        .environment(\.openFocusSession, { focusRequest = FocusSessionRequest(workspace: WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration)) })
        .environment(\.openInsights,{insightsRequest=InsightsRequest(workspace:WorkspaceBinding(account:store.userID,generation:store.workspaceGeneration))})
        .sheet(item:$insightsRequest) { InsightsView(request:$0) }
        .environment(\.openWeeklyReview, { weeklyReviewRequest = WeeklyReviewRequest(workspace: WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration)) })
        .sheet(item: $weeklyReviewRequest) { WeeklyReviewView(request: $0) }
        .environment(\.openMentions, { mentionsRequest = MentionsRequest(workspace: WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration)) })
        .sheet(item: $mentionsRequest) { request in MentionsInboxView(request: request) { task in
            guard request.workspace.matches(account: store.userID, generation: store.workspaceGeneration), let current = store.record("tasks", id: task.id), current.string("task_generation") == task.string("task_generation"), current.string("project_id") == task.string("project_id") else { return }
            mentionsRequest = nil; workspace.openExternalTask(current.id)
        } }
        .environment(\.openProjectPulse, { project in pulseRequest = ProjectPulseRequest(workspace: WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration), projectID: project) })
        .sheet(item: $pulseRequest) { request in ProjectPulseView(request: request) { task in
            guard request.workspace.matches(account: store.userID, generation: store.workspaceGeneration),
                  let current = try? store.selectionRecord(task.id), current == task else { return }
            pulseRequest = nil; workspace.openExternalTask(current.id)
        } }
        .sheet(item: $focusRequest) { FocusSessionView(request: $0) }
        .onChange(of: workspace.focusLaunch, initial: true) { _, launch in
            guard let launch else { return }
            workspace.focusLaunch = nil
            guard store.signedIn || store.localMode, store.focusAvailable else { return }
            focusRequest = FocusSessionRequest(workspace: WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration), taskID: launch.taskID)
        }
        .sheet(item: $pinnedNote) { PinnedNotesView(request: $0) }
        .sheet(item: $toolSheet) { tool in
            switch tool {
            case .templates: TemplateLibraryView()
            case .sharedDrafts: SharedDraftsView()
            case .archivedProjects: ArchivedProjectsView()
            default: MultiLineCaptureView()
            }
        }
        .onChange(of: workspace.toolRequest) { _, tool in
            guard let tool else { return }
            workspace.toolRequest = nil
            openTool(tool)
        }
        .sheet(item: $inboxReview) { InboxReviewView(request: $0) }
        .onChange(of: store.workspaceGeneration) { _, _ in
            workspace.workspaceChanged(account: store.userID, generation: store.workspaceGeneration)
            inboxReview = nil; pinnedNote = nil; focusRequest = nil; pulseRequest = nil; insightsRequest = nil; weeklyReviewRequest = nil; mentionsRequest = nil; toolSheet = nil
        }
        .sheet(item: Binding(get: { workspace.teamTaskCreation }, set: { workspace.teamTaskCreation = $0 })) { opening in
            TaskInspectorForm(taskID: opening.task.id, admission: opening.admission)
                .frame(minWidth: 620, idealWidth: 680, minHeight: 620, idealHeight: 760)
        }
        .sheet(item: Binding(get: { workspace.teamTaskMove }, set: { workspace.teamTaskMove = $0 })) { TeamTaskMoveView(request: $0) }
        .sheet(item: Binding(get: { workspace.teamTaskDeletion }, set: { workspace.teamTaskDeletion = $0 })) { TeamTaskDeletionReview(request: $0) }
        .modifier(TeamTaskPlanningSheet(request: planningRequest, input: planningInput, assignment: assignmentInput, labels: labelsInput, completion: Binding(get: { workspace.teamTaskCompletion }, set: { workspace.teamTaskCompletion = $0 })))
        .sheet(item: Binding(get: { workspace.deadlineSelection }, set: { workspace.deadlineSelection = $0 })) { request in
            BulkDeadlineEditor(request: request, records: request.account == store.userID ? request.records : []) { day in
                try workspace.setDeadlines(request, day: day)
            }
        }
        .alert("Something needs attention", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) { Button("OK") { store.error = nil } } message: { Text(store.error ?? "") }
        .task(id: "refresh-\(store.signedIn)") {
            guard store.signedIn else { return }
            await store.reschedule()
            await store.sync()
            while !Task.isCancelled {
                do { try await store.waitForNextPoll() } catch { return }
                await store.reschedule()
                await store.syncAutomatically()
            }
        }
        // The server polls the write-ahead log for every joined socket. Keep it while the app is in use and for a few
        // minutes after, then close it until the app is frontmost again; polling relaxes meanwhile and the socket's
        // join catches up with one sync.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in realtimeGate.setActive(true) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in realtimeGate.setActive(false) }
        .onAppear { realtimeGate.setActive(NSApp.isActive) }
        .onChange(of: realtimeGate.held) { _, held in store.realtimeSuspended = !held }
        .task(id: "realtime-\(store.signedIn)-\(store.localMode)-\(realtimeGate.held)") {
            guard store.signedIn, !store.localMode, realtimeGate.held else { return }
            await store.runRealtime()
        }
        .task(id: "focus-finished-\(NotificationRoute.shared.focusReceipt?.signature ?? "")-\(store.workspaceGeneration)-\(store.widgetPublicationRevision)") {
            guard let receipt = NotificationRoute.shared.focusReceipt, store.signedIn || store.localMode else { return }
            await Task.yield()
            guard !Task.isCancelled, NotificationRoute.shared.focusReceipt == receipt else { return }
            NotificationRoute.shared.focusReceipt = nil
            guard store.validFocusFinish(receipt) else { return }
            focusRequest = FocusSessionRequest(workspace: WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration))
        }
        .task(id: "reminder-\(NotificationRoute.shared.taskRequest?.signature ?? "")-\(store.workspaceGeneration)-\(store.taskRevision)") {
            guard let route = NotificationRoute.shared.taskRequest else { return }
            await Task.yield()
            guard !Task.isCancelled, NotificationRoute.shared.taskRequest == route else { return }
            NotificationRoute.shared.taskRequest = nil
            guard let task = store.reminderTask(for: route) else { return }
            workspace.openExternalTask(task.id)
        }
        .task(id: "invitation-route-\(pendingInvitations)-\(store.signedIn)-\(store.localMode)") {
            guard pendingInvitations else { return }
            workspace.settingsTab = .invitations
            openSettings()
            if store.signedIn && !store.localMode {
                await store.sync()
                await workspace.refreshMemberDirectory(force: Set(store.projects.map(\.id)))
                pendingInvitations = false
            }
        }
        .onOpenURL(perform: handleExternalURL)
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let url = store.spotlightURL(for: activity) { handleExternalURL(url) }
        }
        .onContinueUserActivity(HandoffActivity.activityType) { continueHandoff($0) }
        .legacySubtaskEditsReview()
        .modifier(HandoffAdvertising())
        .task(id: "members-\(store.userID)-\(store.lastSync?.timeIntervalSince1970 ?? 0)") { await workspace.loadProjectMembers() }
        #if DEBUG
        .safeAreaInset(edge: .top) { if ProcessInfo.processInfo.arguments.contains("--widget-action-testing") { WidgetActionTestPanel().environment(\.openURL, OpenURLAction { handleExternalURL($0); return .handled }) } }  // the fixture's links stay in this process; the isolated test host registers no taskfold:// scheme, so the system would hand them to an installed Taskfold
        #endif
        .modifier(CivilDayRefresh())
        #if DEBUG
        .modifier(CalendarContextFixtureControls())
        #endif
        .modifier(WidgetCapacityRefresh())
        .modifier(CalendarBlocksSync())
        .modifier(CalendarLinkBridge())
        .onChange(of: phase) { _, value in if value == .active { store.reloadFocusFilter(); Task { await store.reschedule(); await store.sync() } } }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: DispatchQueue.main)) { _ in Task { await store.reschedule() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in Task { await store.reschedule() } }
    }

    /// Continues what the person was viewing on another device. The payload is ids only; they are looked up in this
    /// workspace, and anything missing or from another account becomes a message rather than a navigation.
    private func continueHandoff(_ activity: NSUserActivity) {
        switch HandoffActivity.resolve(activity.userInfo, account: store.userID, signedIn: store.signedIn,
                                       hasTask: { store.record("tasks", id: $0) != nil }, hasProject: { store.record("projects", id: $0) != nil }) {
        case .failure(let failure): store.error = failure.message
        case .success(let destination):
            switch destination {
            case .today: workspace.section = .today
            case .calendar: workspace.section = .calendar
            case .project(let id): workspace.section = .project(id)
            case .task(let id): if let url = SpotlightRoute.task(id).url(account: store.userID) { handleExternalURL(url) }
            }
        }
    }

    private func handleExternalURL(_ incoming: URL) {
        // Links saved before subtasks became rows (widgets, Spotlight) open the converted row.
        let url = LegacyTaskReference.remap(incoming)
        guard store.allowsWidgetRecordLink(url) else {
            store.error = "This widget belongs to another workspace or is unavailable. Open a task or list in your current workspace."
            return
        }
        if url.scheme == "taskfold", url.host == "pulse" {
            guard let link = ProjectPulseLink.parse(url), store.focusAvailable, link.account == store.userID else { store.error = "This project widget belongs to another workspace or is unavailable. Open Project pulse in your current workspace."; return }
            pulseRequest = ProjectPulseRequest(workspace: WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration), projectID: link.project)
            return
        }
        if url.scheme == "taskfold", url.host == "focus" {
            guard let link = FocusSessionLink.parse(url), store.focusAvailable, link.account == store.userID else { store.error = "This Focus widget belongs to another workspace or is unavailable. Open Focus session in your current workspace."; return }
            focusRequest = FocusSessionRequest(workspace: WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration))
            return
        }
        if url.scheme == "taskfold", url.host == "note" || url.host == "notes" {
            guard let note = PinnedNoteLink.parse(url), store.signedIn, note.account == store.userID else { store.error = "This note link belongs to another workspace or is unavailable. Open Pinned notes in your current workspace."; return }
            pinnedNote = PinnedNoteRequest(workspace: WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration), taskID: note.taskID)
            return
        }
        if let review = InboxReviewLink.parse(url) {
            guard store.signedIn, review.account == store.userID else { store.error = "This widget belongs to another workspace. Open Inbox to review your current tasks."; return }
            workspace.section = .inbox; startInboxReview(review.batch)
            return
        }
        if let day = PlannerWidgetRoute.day(url) { workspace.calendarDay = day; workspace.calendarMode = .day; workspace.section = .calendar }
        if url.scheme == "taskfold" && url.host == "view" && !url.lastPathComponent.isEmpty { workspace.section = .saved(url.lastPathComponent) }
        if url.scheme == "taskfold", url.host == "project", store.record("projects", id: url.lastPathComponent) != nil { workspace.section = .project(url.lastPathComponent) }
        if url.scheme == "taskfold", url.host == "label", store.record("labels", id: url.lastPathComponent) != nil { workspace.section = .label(url.lastPathComponent) }
        if url.scheme == "taskfold" && url.host == "today" { workspace.section = .today }
        if url.scheme == "taskfold" && url.host == "inbox" { workspace.section = .inbox }
        if url.scheme == "taskfold" && url.host == "all" { workspace.section = .all }
        if url.scheme == "taskfold" && url.host == "upcoming" { workspace.section = .upcoming }
        if url.scheme == "taskfold", url.host == "add", store.signedIn { workspace.section = .inbox; workspace.quickAddFocusRequest += 1 }
        if url.scheme == "taskfold", url.host == "invitations" {
            pendingInvitations = true; workspace.settingsTab = .invitations; openSettings()
        }
        if url.scheme == "taskfold" && url.host == "task" {
            do { workspace.openExternalTask(try store.widgetLinkedTask(url).id) }
            catch { store.error = error.localizedDescription }
        }
    }

    private func openTool(_ tool: Workspace.Tool) {
        guard store.signedIn else { return }
        let binding = WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration)
        switch tool {
        case .mentions: mentionsRequest = MentionsRequest(workspace: binding)
        case .weeklyReview: weeklyReviewRequest = WeeklyReviewRequest(workspace: binding)
        case .insights: insightsRequest = InsightsRequest(workspace: binding)
        case .pinnedNotes: pinnedNote = PinnedNoteRequest(workspace: binding)
        case .focus: focusRequest = FocusSessionRequest(workspace: binding)
        case .projectPulse:
            var project: String?
            if case .project(let id) = workspace.section { project = id }
            pulseRequest = ProjectPulseRequest(workspace: binding, projectID: project)
        case .templates, .sharedDrafts, .archivedProjects, .multipleTasks: toolSheet = tool
        }
    }

    private func startInboxReview(_ batch: InboxReviewBatch) {
        guard inboxReview == nil else { return }
        inboxReview = store.makeInboxReview(batch: batch)
    }

    /// Debug-only fixtures shared with the UI tests. Release builds ignore these arguments.
    private func seed() {
        #if DEBUG
        // Every window shares this workspace; a new window must not reset active routes or data.
        guard !workspace.fixturePrepared else { return }; workspace.fixturePrepared = true
        let arguments = ProcessInfo.processInfo.arguments
        // Debug options use --key=value so AppKit never mistakes a bare value for a document to open.
        func option(_ key: String) -> String? { arguments.first { $0.hasPrefix("--\(key)=") }.map { String($0.dropFirst(key.count + 3)) } }
        // --section= is applied last (the fixtures below reset navigation to Today while they seed); see the end of this function.
        // The accent for preview launches is set in TaskfoldMacApp.init, before any view reads it.
        if arguments.contains("--preview-account") { workspace.previewsAccount = true }
        // Sidebar profile row fixture: --preview-profile-name=, --preview-profile-email=, --preview-profile-photo=/local/file.png, --preview-profile-photo-url=https://127.0.0.1:9/x (a URL that fails).
        if let name = option("preview-profile-name") {
            workspace.previewProfile = ProfilePreview(name: name, email: option("preview-profile-email") ?? "",
                photo: option("preview-profile-photo").flatMap { NSImage(contentsOfFile: $0) }, photoURL: option("preview-profile-photo-url") ?? "")
        }
        if let tab = option("open-settings").flatMap(SettingsTab.init(rawValue:)) {
            workspace.settingsTab = tab
            Task {
                try? await Task.sleep(for: .milliseconds(800))
                openSettings()  // the legacy showSettingsWindow: action no longer opens Settings on macOS 27
            }
        }
        // UI tests size the window at launch (dragging a corner no longer resizes it under macOS 27 automation). macOS restores the last
        // window size, so every UI-test launch states one: --window-width=N, or the default 1380.
        if arguments.contains("--uitesting") {
            let width = option("window-width").flatMap(Double.init) ?? 1380
            Task { try? await Task.sleep(for: .milliseconds(400)); NSApp.windows.first { $0.isVisible }?.setContentSize(NSSize(width: width, height: 840)) }
        }
        if arguments.contains("--preview") {
            let width = option("window-width").flatMap(Double.init) ?? 1380
            Task { try? await Task.sleep(for: .milliseconds(400)); NSApp.windows.first { $0.isVisible }?.setContentSize(NSSize(width: width, height: 840)) }
        }
        if arguments.contains("--remote-highlight-preview") {
            // Screenshot fixture: tint the first two visible tasks as if another device had just changed them.
            Task { try? await Task.sleep(for: .seconds(1.5)); store.previewRemoteHighlight(Set(store.tasks.prefix(2).map(\.id))) }
        }
        if let value = option("calendar-mode"), let mode = CalendarMode(rawValue: value) { workspace.calendarMode = mode }
        if let value = option("appearance") { NSApp.appearance = NSAppearance(named: value == "dark" ? .darkAqua : .aqua) }
        if let title = option("select-title") {
            Task { try? await Task.sleep(for: .seconds(1)); if let task = store.tasks.first(where: { $0.title == title }) { workspace.selection = [task.id]} }
        }
        if let path = option("capture") {
            Task {
                try? await Task.sleep(for: .seconds(3))
                if let mode = option("capture-details") {
                    // Frames D1–D5 of the Mac task design review, as the real windows: the main window with the details popover
                    // (or the batch editor) over it. --capture-details=empty|selected|popover|batch with --select-title=A or
                    // --select-titles=A|B, --window-width=N (D5 is 640); the PNG is the composite of the app's own windows.
                    guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 400 }) else { NSApp.terminate(nil); return }
                    window.setContentSize(NSSize(width: option("window-width").flatMap(Double.init) ?? 1280, height: option("window-height").flatMap(Double.init) ?? 800))
                    window.center(); NSApp.activate(); window.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(for: .seconds(1.2))
                    let titles = (option("select-titles") ?? option("select-title") ?? "").split(separator: "|").map(String.init)
                    let ids = titles.compactMap { title in store.tasks.first(where: { $0.title == title })?.id }
                    if let table = DebugCapture.taskTable(in: window) { window.makeFirstResponder(table) }
                    if mode != "empty" { workspace.selection = Set(ids) }
                    try? await Task.sleep(for: .seconds(0.6))
                    if mode == "popover", let id = ids.first { workspace.open(id) }
                    if mode == "batch" { workspace.details.showBatch() }
                    try? await Task.sleep(for: .seconds(Double(option("details-wait") ?? "1.5") ?? 1.5))
                    if let key = option("details-keys") { DebugCapture.sendKey(key) ; try? await Task.sleep(for: .seconds(0.8)) }
                    let shown = NSApp.windows.filter { $0.isVisible && $0.contentView != nil && $0 !== window && $0.frame.width > 200 }
                    if let png = DebugCapture.screenComposite([window] + shown) {
                        try? png.write(to: path.hasPrefix("/") ? URL(fileURLWithPath: path) : FileManager.default.temporaryDirectory.appending(path: path))
                    }
                    // The composite above is a per-window image: a popover's vibrancy material has no backdrop in it, so light
                    // mode comes out as a grey panel that the screen does not show. --capture-hold keeps the app up so
                    // Scripts/capture_onscreen.sh can take the real screen pixels of this app's own window area.
                    if let hold = option("capture-hold").flatMap(Double.init) { try? await Task.sleep(for: .seconds(hold)) }
                } else if arguments.contains("--capture-inspector") {
                    // The task's details hosted alone: the popover's content.
                    let host = NSHostingView(rootView: TaskInspectorForm(taskID: workspace.selection.first ?? store.tasks.first?.id ?? "").environment(\.taskDetailPresentation, .popover).environment(store).environment(workspace).frame(width: 440, height: 760).background(Color(nsColor: .windowBackgroundColor)))
                    let panel = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 440, height: 760), styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.appearance = NSApp.appearance; panel.contentView = host; panel.orderBack(nil)
                    try? await Task.sleep(for: .seconds(1.5))
                    if let png = DebugCapture.image(of: host).tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]) {
                        try? png.write(to: FileManager.default.temporaryDirectory.appending(path: path))
                    }
                } else if arguments.contains("--capture-momentum") {
                    // Insights hosted alone (a sheet cannot be captured with the window): add --momentum-fixture=streak|vacation.
                    let request = InsightsRequest(workspace: WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration))
                    let size = NSSize(width: 700, height: 1400)
                    let host = NSHostingView(rootView: InsightsView(request: request).environment(store).environment(workspace).frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
                    let panel = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.appearance = NSApp.appearance; panel.contentView = host; panel.orderBack(nil)
                    try? await Task.sleep(for: .seconds(4))
                    if let png = DebugCapture.image(of: host).tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]) {
                        try? png.write(to: FileManager.default.temporaryDirectory.appending(path: path))
                    }
                } else if let name = option("capture-dayplan") {
                    // The planning flow hosted alone: --capture-dayplan=estimate|timeblock|done|shutdown with --dayplan-fixture
                    // (a sheet cannot be captured with the window). Shutdown also reads --momentum-fixture=streak.
                    let size = NSSize(width: name == "timeblock" ? 820 : 560, height: name == "timeblock" ? 780 : name == "done" ? 580 : name == "shutdown" ? 620 : 640)
                    let root: AnyView = name == "shutdown" ? AnyView(DayPlanShutdownView())
                        : AnyView(PlanDayView(kind: .day, queue: [], start: name == "timeblock" ? .timeBlock : name == "done" ? .done : .estimate))
                    let host = NSHostingView(rootView: root.environment(store).environment(workspace).frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
                    let panel = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.appearance = NSApp.appearance; panel.contentView = host; panel.orderBack(nil)
                    try? await Task.sleep(for: .seconds(2.5))
                    if let png = DebugCapture.image(of: host).tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]) {
                        try? png.write(to: path.hasPrefix("/") ? URL(fileURLWithPath: path) : FileManager.default.temporaryDirectory.appending(path: path))
                    }
                } else if let name = option("capture-ai") {
                    // Brain dump or Smart reschedule hosted alone (a sheet cannot be captured with the window):
                    // --capture-ai=braindump|reschedule with --ai-fixture; --braindump-review opens the review, --ai-fixture-notes adds day notes.
                    let binding = WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration)
                    let root: AnyView = name == "braindump"
                        ? AnyView(BrainDumpView(request: (try? BrainDumpRequest(workspace: binding, session: store.backend.reminderSessionIncarnation))!))
                        : AnyView(SmartRescheduleView(request: SmartRescheduleRequest(workspace: binding)))
                    let size = NSSize(width: 560, height: name == "braindump" ? 780 : 1280)
                    let host = NSHostingView(rootView: root.environment(store).environment(workspace).frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
                    let panel = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.appearance = NSApp.appearance; panel.contentView = host; panel.orderBack(nil)
                    try? await Task.sleep(for: .seconds(3))
                    if let png = DebugCapture.image(of: host).tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]) {
                        try? png.write(to: path.hasPrefix("/") ? URL(fileURLWithPath: path) : FileManager.default.temporaryDirectory.appending(path: path))
                    }
                } else if arguments.contains("--capture-habits") {
                    // Habits hosted alone, like the other captures: add --habits-fixture and optionally --habit-detail.
                    workspace.section = .habits
                    let size = NSSize(width: 760, height: arguments.contains("--habit-detail") ? 1040 : 760)
                    let host = NSHostingView(rootView: HabitsView().environment(store).environment(workspace).frame(width: size.width, height: size.height).background(Color(nsColor: .textBackgroundColor)))
                    let panel = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.appearance = NSApp.appearance; panel.contentView = host; panel.orderBack(nil)
                    try? await Task.sleep(for: .seconds(2.5))
                    if let png = DebugCapture.image(of: host).tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]) {
                        try? png.write(to: path.hasPrefix("/") ? URL(fileURLWithPath: path) : FileManager.default.temporaryDirectory.appending(path: path))
                    }
                } else if arguments.contains("--capture-focus") {
                    // The Focus sheet hosted alone (a sheet cannot be captured with the window): add --pomodoro-fixture=work|break|ready.
                    let request = FocusSessionRequest(workspace: WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration))
                    let size = NSSize(width: 580, height: arguments.contains("--pomodoro-fixture=work") ? 760 : 640)
                    let host = NSHostingView(rootView: FocusSessionView(request: request).environment(store).environment(workspace).frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
                    let panel = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.appearance = NSApp.appearance; panel.contentView = host; panel.orderBack(nil)
                    try? await Task.sleep(for: .seconds(3))
                    if let png = DebugCapture.image(of: host).tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]) {
                        try? png.write(to: path.hasPrefix("/") ? URL(fileURLWithPath: path) : FileManager.default.temporaryDirectory.appending(path: path))
                    }
                } else if let which = option("capture-starter") {
                    // The first-run sheets hosted alone (a sheet cannot be captured with the window): =setup or =welcome.
                    let size = NSSize(width: which == "setup" ? 520 : 480, height: which == "setup" ? 330 : 560)
                    let content: AnyView = which == "setup" ? AnyView(SetUpYourDaySheet().environment(store)) : AnyView(OnboardingView().environment(store).environment(workspace))
                    let host = NSHostingView(rootView: content.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
                    let panel = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.appearance = NSApp.appearance; panel.contentView = host; panel.orderBack(nil)
                    try? await Task.sleep(for: .seconds(1.5))
                    if let png = DebugCapture.image(of: host).tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]) {
                        try? png.write(to: path.hasPrefix("/") ? URL(fileURLWithPath: path) : FileManager.default.temporaryDirectory.appending(path: path))
                    }
                } else if option("capture-toast") != nil {
                    // The bottom bar hosted alone: --capture-toast=goal shows the daily-goal celebration.
                    // =streak shows a milestone alone, =combined a goal that lands with one, =level a level-up.
                    let kind = option("capture-toast") ?? "goal"
                    let toast = kind == "streak" ? Confirmation(message: MomentumMilestone.streak(7).title, celebration: MomentumMilestone.streak(7).detail)
                        : kind == "level" ? Confirmation(message: MomentumMilestone.level(name: "Focused").title, celebration: MomentumMilestone.level(name: "Focused").detail)
                        : kind == "combined" ? Confirmation(message: "Daily goal reached", celebration: "3 of 3 today · " + MomentumMilestone.streak(7).short)
                        : Confirmation(message: "Daily goal reached", celebration: "5 of 5 today")
                    let host = NSHostingView(rootView: ConfirmationBar(confirmation: toast).environment(store).environment(workspace).frame(width: 640, height: 56).background(Color(nsColor: .windowBackgroundColor)))
                    let panel = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 640, height: 56), styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.appearance = NSApp.appearance; panel.contentView = host; panel.orderBack(nil)
                    try? await Task.sleep(for: .seconds(1.5))
                    if let png = DebugCapture.image(of: host).tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]) {
                        try? png.write(to: FileManager.default.temporaryDirectory.appending(path: path))
                    }
                } else if let state = option("capture-signin") {
                    // The sign-in screen hosted alone: --capture-signin=signin|error|create|create-met|reset|confirm, or =sheet / =sheet-confirm (the 440 pt sheet).
                    let sheet = state.hasPrefix("sheet")
                    let size = sheet ? NSSize(width: 440, height: 430) : NSSize(width: 760, height: 560)
                    let view = sheet ? AnyView(SignInSheet(preview: state == "sheet-confirm" ? "confirm" : "signin")) : AnyView(AuthView(preview: state))
                    let host = NSHostingView(rootView: view.environment(store).environment(workspace).environment(\.controlActiveState, .key).frame(width: size.width, height: sheet ? nil : size.height).background(Color(nsColor: .windowBackgroundColor)))
                    let fitted = sheet ? NSSize(width: size.width, height: ceil(host.fittingSize.height)) : size
                    host.frame = NSRect(origin: .zero, size: fitted)
                    let panel = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: fitted.width, height: fitted.height), styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.appearance = NSApp.appearance; panel.contentView = host; panel.orderBack(nil)
                    try? await Task.sleep(for: .seconds(1.5))
                    if let png = DebugCapture.upright(host) {
                        try? png.write(to: path.hasPrefix("/") ? URL(fileURLWithPath: path) : FileManager.default.temporaryDirectory.appending(path: path))
                    }
                } else if let state = option("capture-sidebar-foot") {
                    // The sidebar foot hosted alone: --capture-sidebar-foot=local.
                    let host = NSHostingView(rootView: SyncFooter(preview: state).environment(store).environment(workspace).environment(\.controlActiveState, .key).frame(width: option("capture-width").flatMap(Double.init).map { CGFloat($0) } ?? 260).background(Color(nsColor: .windowBackgroundColor)))
                    let size = NSSize(width: option("capture-width").flatMap(Double.init).map { CGFloat($0) } ?? 260, height: ceil(host.fittingSize.height))
                    host.frame = NSRect(origin: .zero, size: size)
                    let panel = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.appearance = NSApp.appearance; panel.contentView = host; panel.orderBack(nil)
                    try? await Task.sleep(for: .seconds(1.5))
                    if let png = DebugCapture.upright(host) {
                        try? png.write(to: path.hasPrefix("/") ? URL(fileURLWithPath: path) : FileManager.default.temporaryDirectory.appending(path: path))
                    }
                } else if let spec = option("capture-layout"), spec.hasPrefix("picker:") {
                    // The View Options menu cannot be captured offscreen, so host its Layout control alone for the scope after "picker:".
                    let scope = TaskScope(preferenceKey: String(spec.dropFirst("picker:".count))) ?? .upcoming
                    let host = NSHostingView(rootView: LayoutPickerCaptureCard(layouts: TaskLayout.available(for: scope), selected: workspace.currentLayout).environment(store).environment(workspace).padding(DS.Space.xxl).background(Color(nsColor: .windowBackgroundColor)))
                    host.safeAreaRegions = []
                    let size = NSSize(width: 420, height: ceil(host.fittingSize.height))
                    host.frame = NSRect(origin: .zero, size: size)
                    let panel = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.appearance = NSApp.appearance; panel.contentView = host; panel.orderBack(nil)
                    try? await Task.sleep(for: .seconds(1.5))
                    if let png = DebugCapture.image(of: host).tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]) {
                        try? png.write(to: path.hasPrefix("/") ? URL(fileURLWithPath: path) : FileManager.default.temporaryDirectory.appending(path: path))
                    }
                } else if arguments.contains("--capture-global-quick-add") || arguments.contains("--capture-menu-bar") {
                    // The floating panel and the menu bar window are separate NSWindows, so host their content alone.
                    // --capture-global-quick-add shows the composer (add --global-confirm for the "Added to Inbox" moment);
                    // --capture-menu-bar shows today's list (--menu-bar-text=... pre-fills its Add field).
                    let menuBar = arguments.contains("--capture-menu-bar")
                    let width: CGFloat = menuBar ? 320 : 540
                    let frame: Color = Color(nsColor: .windowBackgroundColor)
                    let content: AnyView = menuBar
                        ? AnyView(MenuBarContent(initialText: option("menu-bar-text") ?? "", staticHint: true))
                        : AnyView(GlobalQuickAddCaptureHost(text: option("quick-add-text") ?? "Call Anna tomorrow at 4pm #Work p1", confirm: arguments.contains("--global-confirm")))
                    let host = NSHostingView(rootView: content.environment(store).environment(workspace)
                        .clipShape(.rect(cornerRadius: DS.Radius.l, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous).strokeBorder(DS.Palette.separator, lineWidth: 0.5))
                        .padding(DS.Space.xxl).background(frame))
                    host.safeAreaRegions = []
                    let size = NSSize(width: width + 2 * DS.Space.xxl, height: ceil(host.fittingSize.height))
                    host.frame = NSRect(origin: .zero, size: size)
                    let panel = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.appearance = NSApp.appearance; panel.contentView = host; panel.orderBack(nil)
                    try? await Task.sleep(for: .seconds(1.5))
                    let fitted = NSSize(width: size.width, height: ceil(host.fittingSize.height))
                    if fitted.height != size.height { panel.setContentSize(fitted); host.frame = NSRect(origin: .zero, size: fitted); try? await Task.sleep(for: .seconds(0.5)) }
                    if let png = DebugCapture.image(of: host).tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]) {
                        try? png.write(to: FileManager.default.temporaryDirectory.appending(path: path))
                    }
                } else if arguments.contains("--capture-quick-add") {
                    // The sheet cannot be captured with the window, so host the composer alone, pre-filled with --quick-add-text.
                    let sample = option("quick-add-text") ?? "Call Anna tomorrow at 4pm #Work @calls p1 !30m"
                    let host = NSHostingView(rootView: QuickAddCaptureHost(text: sample).environment(store).environment(workspace).frame(width: 560).background(Color(nsColor: .windowBackgroundColor)))
                    let fitted = NSSize(width: 560, height: max(120, host.fittingSize.height))
                    host.frame = NSRect(origin: .zero, size: fitted)
                    let panel = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: fitted.width, height: fitted.height), styleMask: [.borderless], backing: .buffered, defer: false)
                    panel.appearance = NSApp.appearance; panel.contentView = host; panel.orderBack(nil)
                    try? await Task.sleep(for: .seconds(1.5))
                    if let png = DebugCapture.image(of: host).tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]) {
                        try? png.write(to: FileManager.default.temporaryDirectory.appending(path: path))
                    }
                } else if let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) {
                    window.setContentSize(NSSize(width: 1280, height: 800))
                    window.center(); window.orderBack(nil)
                    window.layoutIfNeeded(); window.displayIfNeeded()
                    try? await Task.sleep(for: .seconds(1.5))
                    // Report capture without screen-recording permission: cache-display the window, then repaint every
                    // visual-effect region (whose backdrop cannot be rendered offscreen) with a solid background and its
                    // own subviews. Sandboxed, so the PNG lands in the container's temporary directory.
                    if let frame = window.contentView?.superview, let png = DebugCapture.image(of: frame).tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]) {
                        try? png.write(to: path.hasPrefix("/") ? URL(fileURLWithPath: path) : FileManager.default.temporaryDirectory.appending(path: path))
                    }
                }
                NSApp.terminate(nil)
            }
        }
        if arguments.contains("--uitesting") {
            if !arguments.contains("--invitation-link-fixture") && !arguments.contains("--keep-invitation-route") { pendingInvitations = false }
            store.startLocal(persist: false)
            workspace.section = .today
            if arguments.contains("--day-drag-fixture") {
                store.snapshot = Snapshot()
                for scope in ["today", "inbox", "upcoming", "all"] {
                    FixtureDefaults.set(false, forKey: "mac.view.\(scope).overdueCollapsed")
                    FixtureDefaults.set("manual", forKey: "mac.view.\(scope).sortBy")
                }
                store.snapshot.tables["tasks"] = [(-1, "Overdue sample"), (0, "Today first"), (0, "Today last"), (1, "Tomorrow sample")].enumerated().map { index, sample in
                    var task = Record.task(user: store.userID, date: Calendar.current.date(byAdding: .day, value: sample.0, to: Date())!)
                    task["id"] = .string("drag-fixture-\(index)")
                    task["title"] = .string(sample.1)
                    return task
                }
                if arguments.contains("--extra-overdue") {
                    var task = Record.task(user: store.userID, date: Calendar.current.date(byAdding: .day, value: -2, to: Date())!)
                    task["id"] = .string("overdue-extra"); task["title"] = .string("Second overdue")
                    store.snapshot.tables["tasks", default: []].append(task)
                }
                try? store.persist()
            }
        }
        // Section drag fixture: one project with three sections (two with tasks, one empty) and a loose task, local only.
        if arguments.contains("--uitesting") && arguments.contains("--section-drag-fixture") {
            store.startLocal(persist: false)
            var snapshot = Snapshot()
            snapshot.tables["projects"] = [Record(["id": .string("sd-project"), "name": .string("Section Drag"), "user_id": .string(store.userID)])]
            snapshot.tables["sections"] = [("sd-a", "Alpha", 0), ("sd-b", "Beta", 1), ("sd-empty", "Empty", 2)].map { Record(["id": .string($0.0), "name": .string($0.1), "project_id": .string("sd-project"), "user_id": .string(store.userID), "order_index": .number(Double($0.2))]) }
            snapshot.tables["tasks"] = [("sd-loose", "Loose task", ""), ("sd-a1", "Alpha one", "sd-a"), ("sd-a2", "Alpha two", "sd-a"), ("sd-b1", "Beta one", "sd-b")].map { id, title, section in
                var task = Record.task(user: store.userID, project: "sd-project", date: nil)
                task["id"] = .string(id); task["title"] = .string(title); task["section_id"] = section.isEmpty ? .null : .string(section)
                return task
            }
            store.snapshot = snapshot
            workspace.section = .project("sd-project")
            try? store.persist()
        }
        if ConversationFixture.enabled { store.startLocal(persist: false); store.seedConversationFixture(); workspace.section = .inbox }
        if arguments.contains("--uitesting") && arguments.contains("--workflow-fixture") { store.startLocal(persist: false); store.seedWorkflowFixture(); workspace.section = .inbox }
        // The sandboxed UI runner cannot write this app's protected cache.
        // Seed only inside the reserved synthetic host, never a normal app build.
        if arguments.contains("--uitesting"), arguments.contains("--assignment-tree-fixture"),
           Bundle.main.bundleIdentifier == "com.dbakp.taskfold.mac.workflowteststeameditbridge",
           store.userID == "ui-testing", store.localMode {
            do {
                store.dailyBackupsEnabled = false; store.disableNotifications()
                let origin = "a5110000-0000-4000-8000-000000000002", destination = "a5110000-0000-4000-8000-000000000003"
                var task = Record.task(user: store.userID, project: origin, date: Date())
                task["id"] = .string("a5110000-0000-4000-8000-000000000001"); task["title"] = .string("Project change preservation proof")
                task["assigned_to"] = .string("ui-testing"); task["section_id"] = .null
                let raw = arguments.contains("--assignment-tree-unsupported") ? #"{"future_container":"Keep this unsupported source"}"# : #"[{"id":"a5110000-0000-4000-8000-000000000004","title":"Preserve every detail","assigned_to":"alex","é":9007199254740993,"e\u0301":17,"future":{"keep":"exact"},"subtasks":[{"id":"a5110000-0000-4000-8000-000000000005","title":"Nested proof","assigned_to":"alex","subtasks":null}]},"Legacy text"]"#
                task["subtasks"] = try TaskfoldJSONDecoder().decode(JSON.self, from: Data(raw.utf8))
                store.snapshot = Snapshot(tables: ["tasks": [task], "projects": [(origin, "Assignment origin"), (destination, "Assignment destination")].map { Record(["id": .string($0.0), "name": .string($0.1), "user_id": .string(store.userID)]) }, "sections": []])
                try store.persist(); workspace.section = .today
            } catch { store.error = error.localizedDescription }
        }
        if arguments.contains("--uitesting") && DayRingFixture.frame != nil { store.startLocal(persist: false); DayRingFixture.apply(store: store, workspace: workspace) }
        if arguments.contains("--uitesting") && BriefingFixture.enabled { store.startLocal(persist: false); BriefingFixture.apply(store: store, workspace: workspace) }
        #if DEBUG
        if arguments.contains("--uitesting") && CraftFixture.enabled { store.startLocal(persist: false); CraftFixture.apply(store: store, workspace: workspace) }
        #endif
        if arguments.contains("--uitesting") && arguments.contains("--workflow-diagnostics") { try? store.persist() }
        if arguments.contains("--uitesting") && arguments.contains("--quick-entry-fixture") {
            store.startLocal(persist: false); store.snapshot = Snapshot.quickEntryFixture(user: store.userID); workspace.section = .inbox
            workspace.projectMembers["qe-work"] = store.rows("project_members:qe-work")
            try? store.persist()
        }
        if arguments.contains("--uitesting") && arguments.contains("--planner-fixture") {
            store.startLocal(persist: false); store.snapshot = Snapshot(); workspace.section = .calendar; workspace.calendarMode = .day
            workspace.calendarDay = Calendar.current.startOfDay(for: Date())
            store.snapshot.tables["tasks"] = [("planner-design", "Design session", "09:00", 60), ("planner-review", "Review layout", "09:30", 30), ("planner-anchor", "Call Alex", "11:00", 0), ("planner-report", "Prepare report", "", 25)].map { id, title, time, estimate in
                var task = Record.task(user: store.userID, date: Date())
                task["id"] = .string(id); task["title"] = .string(title); task["due_time"] = time.isEmpty ? .null : .string(time)
                if estimate > 0 { task["duration_minutes"] = .number(Double(estimate)) }
                task["deadline_date"] = .string(Dates.day(Calendar.current.date(byAdding: .day, value: 2, to: Date())!))
                return task
            }
            try? store.persist()
        }
        if arguments.contains("--uitesting") && ScheduleFixture.enabled {
            store.startLocal(persist: false); ScheduleFixture.apply(store: store, workspace: workspace); try? store.persist()
        }
        if arguments.contains("--uitesting") && arguments.contains("--assignee-pattern-testing") { store.startLocal(persist: false); store.startAssigneePatternFixture(); workspace.section = .inbox }
        if arguments.contains("--uitesting") && arguments.contains("--date-phrase-testing") { store.startLocal(persist: false); store.startDatePhraseFixture(); workspace.section = .inbox }
        if arguments.contains("--uitesting") && arguments.contains("--clock-window-testing") {
            store.startLocal(persist: false); store.startClockWindowFixture(); workspace.section = .inbox
        }
        if arguments.contains("--uitesting") && arguments.contains("--calendar-context-testing") {
            store.startLocal(persist: false); store.startCalendarContextFixture(); workspace.section = .saved("live-calendar")
        }
        if arguments.contains("--uitesting") && arguments.contains("--filter-creation-fixture") {
            store.startLocal(persist: false); store.dailyBackupsEnabled = false; store.disableNotifications()
            store.snapshot = Snapshot.filterCreationFixture(user: store.userID); workspace.section = .inbox; try? store.persist()
        }
        if arguments.contains("--uitesting") && arguments.contains("--filter-times-fixture") {
            store.startLocal(persist: false); store.dailyBackupsEnabled = false; store.disableNotifications()
            store.snapshot = Snapshot.filterTimeFixture(user: store.userID); workspace.section = .inbox; try? store.persist()
        }
        if arguments.contains("--uitesting") && arguments.contains("--filter-dates-fixture") {
            store.startLocal(persist: false); store.dailyBackupsEnabled = false; store.disableNotifications()
            store.snapshot = Snapshot.filterDateFixture(user: store.userID); workspace.section = .inbox; try? store.persist()
        }
        if arguments.contains("--uitesting") && arguments.contains("--filter-primitives-fixture") {
            store.startLocal(persist: false); store.dailyBackupsEnabled = false; store.disableNotifications()
            store.snapshot = Snapshot.filterPrimitiveFixture(user: store.userID, unknownSettings: ProcessInfo.processInfo.arguments.contains("--filter-unknown-settings-fixture")); workspace.section = .inbox; try? store.persist()
        }
        if arguments.contains("--parity-fixture") {
            store.startLocal(persist: false); store.snapshot = Snapshot()
            FixtureDefaults.set("roomy", forKey: "mac.taskDensity")
            FixtureDefaults.set("", forKey: "mac.collapsedProjectSections")
            FixtureDefaults.set("list", forKey: "mac.view.project:parity-project.layout")
            FixtureDefaults.set("manual", forKey: "mac.view.project:parity-project.sortBy")
            FixtureDefaults.set(false, forKey: "mac.view.project:parity-project.showCompleted")
            let project = Record(["id": .string("parity-project"), "user_id": .string(store.userID), "name": .string("Release workshop")])
            store.snapshot.tables["projects"] = [project]
            store.snapshot.tables["sections"] = [Record(["id": .string("planning"), "project_id": .string(project.id), "name": .string("Planning")]), Record(["id": .string("ready"), "project_id": .string(project.id), "name": .string("Ready")])]
            store.snapshot.tables["tasks"] = (0..<45).map { i in
                var task = Record.task(user: store.userID, project: project.id)
                task["id"] = .string("parity-\(i)"); task["title"] = .string(i == 0 ? "Review the release with the whole team" : "Workshop task \(i)")
                task["section_id"] = .string("planning")
                if i == 0 { task["description"] = .string("Keep the title aligned while notes grow below it."); task["assigned_to"] = .string("morgan") }
                return task
            }
            workspace.rosterAccount = store.userID
            workspace.projectMembers[project.id] = [Record(["user_id": .string(store.userID), "display_name": .string("Local Workspace")]), Record(["user_id": .string("morgan"), "display_name": .string("Morgan Lee"), "avatar_url": .string("https://www.gravatar.com/avatar/00000000000000000000000000000000?d=identicon&s=64")])]
            workspace.persistMemberCache()
            workspace.section = .project(project.id)
            try? store.persist()
        }
        if arguments.contains("--invitation-link-fixture") { pendingInvitations = true }
        if arguments.contains("--uitesting") && arguments.contains("--insights-fixture") { store.startLocal(persist: false);store.seedInsightsFixture();workspace.section = .inbox }
        if arguments.contains("--uitesting") && arguments.contains("--widget-list-fixture") {
            store.startLocal(persist: false); store.dailyBackupsEnabled = false; store.disableNotifications()
            store.snapshot = arguments.contains("--widget-ordering-fixture") ? Snapshot.widgetOrderingFixture(user:store.userID) : Snapshot.widgetListFixture(user: store.userID); workspace.section = .inbox; try? store.persist()
        }
        if arguments.contains("--uitesting") && arguments.contains("--deadline-fixture") {
            store.startLocal(persist: false); store.dailyBackupsEnabled = false; store.disableNotifications()
            store.snapshot = Snapshot.deadlineFixture(user: store.userID); workspace.section = .inbox; try? store.persist()
        }
        if arguments.contains("--uitesting") && arguments.contains("--reminder-route-testing") {
            store.startLocal(persist: false); store.seedReminderRouteFixture(); workspace.section = .today
        }
        if arguments.contains("--uitesting") && arguments.contains("--reminder-fixture") {
            store.startLocal(persist: false); store.dailyBackupsEnabled = false; store.disableNotifications()
            var task = Record.task(user: store.userID, date: Date())
            task["id"] = .string("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"); task["title"] = .string("Reminder review")
            task["due_time"] = .string("23:55"); task["reminder_specs"] = .array([])
            store.snapshot = Snapshot(); store.snapshot.tables["tasks"] = [task]; workspace.section = .inbox; try? store.persist()
        }
        if arguments.contains("--conflict-fixture") {
            store.startLocal(persist: false); store.dailyBackupsEnabled = false; store.snapshot = Snapshot()
            var local = Record.task(user: store.userID, date: Date())
            local["id"] = .string("conflict-task"); local["title"] = .string("Review launch copy")
            let legacyEmpty = ProcessInfo.processInfo.arguments.contains("--legacy-null-collection-fixture")
            let before: JSON = legacyEmpty ? .null : .array([.object(["id": .string("a"), "text": .string("Original comment")])])
            local["comments"] = .array([.object(["id": .string("a"), "text": .string("My revised comment")])])
            var remote = local
            remote["comments"] = .array([.object(["id": .string(legacyEmpty ? "remote" : "a"), "text": .string("Shared revised comment")]), .object(["id": .string("b"), "text": .string("Independent teammate comment")])])
            let change = TaskCompletionRevision.capturing(Mutation(table: "tasks", recordID: local.id, method: "PATCH", fields: ["comments": local["comments"]], baseline: ["comments": before]), existing: local)
            let later = TaskCompletionRevision.capturing(Mutation(table: "tasks", recordID: local.id, method: "PATCH", fields: ["duration_minutes": .number(45)], baseline: ["duration_minutes": .null]), existing: local)
            store.snapshot.tables["tasks"] = [local]; store.snapshot.pending = [change, later]; store.snapshot.apply(later)
            store.syncConflict = SyncConflict(mutation: change, remote: remote)
            workspace.section = .today
            try? store.persist()
        }
                if ProcessInfo.processInfo.arguments.contains("--deletion-conflict-fixture") {
                    store.startLocal(persist: false); store.dailyBackupsEnabled = false
                    var before = Record.task(user: store.userID, date: Date())
                    before["id"] = .string("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"); before["title"] = .string("Next occurrence")
                    var remote = before; remote["title"] = .string("Updated next occurrence")
                    remote["duration_minutes"] = .number(25)
                    remote["comments"] = .array([.object(["id": .string("c"), "text": .string("New work from another device")])])
                    let deletion = Mutation(table: "tasks", recordID: before.id, method: "DELETE", fields: [:], baseline: before.fields)
                    store.snapshot = Snapshot(tables: ["tasks": []], pending: [deletion])
                    store.syncConflict = SyncConflict(mutation: deletion, remote: remote)
                    try? store.persist()
                    workspace.section = .today
                }
        if arguments.contains("--child-rows-fixture"), arguments.contains("--uitesting") || arguments.contains("--preview") {
            store.startLocal(persist: false); store.seedChildRowsFixture()
            FixtureDefaults.set("list", forKey: "mac.view.project:\(ChildRowsFixture.project).layout")
            FixtureDefaults.set("manual", forKey: "mac.view.project:\(ChildRowsFixture.project).sortBy")
            workspace.section = .project(ChildRowsFixture.project)
        }
        if arguments.contains("--pinned-notes-seed") { store.startLocal(persist: false); store.seedPinnedNotesFixture(); workspace.section = .inbox }
        if arguments.contains("--project-pulse-seed") { store.startLocal(persist: false); store.seedProjectPulseFixture(); workspace.section = .inbox }
        if arguments.contains("--focus-session-seed") {
            store.startLocal(persist: false); store.seedFocusSessionFixture(); workspace.section = .inbox
        }
        if arguments.contains("--inbox-review-seed") { store.startLocal(persist: false); store.seedInboxReviewFixture(); workspace.section = .inbox }
        if arguments.contains("--capacity-widget-seed") { store.startLocal(persist: false); store.seedCapacityWidgetFixture(); workspace.section = .today }
        if arguments.contains("--completion-cycle-fixture") { store.startLocal(persist: false); store.seedCompletionCycleFixture(); workspace.section = .today }
        if arguments.contains("--widget-action-seed") { store.startLocal(persist: false); store.seedWidgetActionFixture(); workspace.section = .today }
        if arguments.contains("--sticky-fixture") {
            store.startLocal(persist: false); store.snapshot = Snapshot()
            store.snapshot.tables["tasks"] = (0..<100).map { index in
                let offset = index < 60 ? 0 : 1
                var task = Record.task(user: store.userID, date: Calendar.current.date(byAdding: .day, value: offset, to: Date()))
                task["id"] = .string("sticky-\(index)"); task["title"] = .string(String(format: "Date scrolling task %03d", index)); return task
            }
            workspace.section = .upcoming
            try? store.persist()
        }
        if arguments.contains("--link-fixture") {
            store.startLocal(persist: false); store.snapshot = Snapshot()
            var linked = Record.task(user: store.userID, date: Date())
            linked["id"] = .string("link-0"); linked["title"] = .string("Read https://example.com/guides/focus before Friday")
            var plain = Record.task(user: store.userID, date: Date())
            plain["id"] = .string("link-1"); plain["title"] = .string("A plain task")
            store.snapshot.tables["tasks"] = [linked, plain]
            try? store.persist()
        }
        if arguments.contains("--priority-fixture") {
            store.startLocal(persist: false); store.snapshot = Snapshot()
            FixtureDefaults.set("manual", forKey: "mac.view.today.sortBy")
            store.snapshot.tables["tasks"] = [("P1 alpha", 1), ("P1 beta", 1), ("P3 gamma", 3), ("P3 delta", 3)].enumerated().map { index, sample in
                var task = Record.task(user: store.userID, date: Date())
                task["id"] = .string("band-\(index)"); task["title"] = .string(sample.0); task["priority"] = .number(Double(sample.1))
                return task
            }
            try? store.persist()
        }
        if arguments.contains("--navigation-fixture") {
            store.startLocal(persist: false); store.snapshot = Snapshot()
            for scope in ["today", "inbox", "all", "completed"] {
                FixtureDefaults.set(false, forKey: "mac.view.\(scope).showCompleted")
                FixtureDefaults.set(0, forKey: "mac.view.\(scope).priorityFilter")
                FixtureDefaults.set("title", forKey: "mac.view.\(scope).sortBy")
            }
            store.snapshot.tables["projects"] = [Record(["id": .string("nav-project"), "name": .string("Navigation Studio"), "user_id": .string(store.userID)])]
            store.snapshot.tables["tasks"] = (0..<160).map { index in
                var task = Record.task(user: store.userID, date: Date())
                task["id"] = .string("nav-\(index)")
                task["title"] = .string(String(format: "Navigation task %03d", index))
                task["priority"] = .number(index % 2 == 0 ? 1 : 4)
                return task
            }
            var archived = Record.task(user: store.userID, project: "nav-project", date: Date())
            archived["id"] = .string("nav-archived")
            archived["title"] = .string("Archived navigation target")
            archived["completed"] = .bool(true)
            store.snapshot.tables["tasks", default: []].append(archived)
            try? store.persist()
        }
        if arguments.contains("--preview") {
            store.startLocal(persist: false); store.snapshot = Snapshot()
            let focus = Record(["id": .string("preview-project"), "name": .string("A little more focus"), "user_id": .string("preview"), "color": .string("#e31e4b"), "order_index": .number(0)])
            let home = Record(["id": .string("preview-home"), "name": .string("Home"), "user_id": .string("preview"), "color": .string("#3b82f6"), "order_index": .number(1)])
            store.snapshot.tables["projects"] = [focus, home]
            store.snapshot.tables["labels"] = [Record(["id": .string("preview-label"), "user_id": .string("preview"), "name": .string("deep work"), "color": .string("#8b5cf6")])]
            var samples: [Record] = []
            let calendar = Calendar.current
            let plan: [(Int, String, Int, String, String)] = [
                (-1, "Send the revised proposal", 1, focus.id, ""),
                (0, "Make time for the big idea", 1, focus.id, "10:00"),
                (0, "Sketch the next chapter", 2, focus.id, ""),
                (0, "A walk, without the phone", 3, "", ""),
                (0, "Plan something worth looking forward to", 4, home.id, ""),
                (1, "Review the onboarding flow", 2, focus.id, "14:00"),
                (1, "Book the dentist", 4, home.id, ""),
                (2, "Write the release notes", 2, focus.id, ""),
                (3, "Water the plants", 4, home.id, ""),
                (4, "Quarterly reflection", 3, focus.id, "09:00"),
                (6, "Call Grandma", 2, home.id, ""),
                (9, "Draft the talk outline", 2, focus.id, ""),
            ]
            var children: [Record] = []
            for (i, entry) in plan.enumerated() {
                var task = Record.task(user: "preview", project: entry.3, date: calendar.date(byAdding: .day, value: entry.0, to: Date()))
                task["title"] = .string(entry.1); task["priority"] = .number(Double(entry.2))
                if !entry.4.isEmpty { task["due_time"] = .string(entry.4) }
                if i == 1 { task["description"] = .string("An hour of focus. A little room to think."); task["labels"] = .array([.string("deep work")]); children = [("Clear the desk", true), ("Open the notebook", false)].enumerated().map { order, child in
                    // Subtasks are child rows (`parent_id`, `child_order`). The JSON `subtasks` field this fixture used to write is
                    // retired: real workspaces convert it once on load, but a fixture replaces the snapshot after that pass.
                    var row = Record.task(user: "preview", project: entry.3)
                    row["title"] = .string(child.0); row["parent_id"] = .string(task.id); row["child_order"] = .number(Double(order + 1))
                    if child.1 { row["completed"] = .bool(true); row["completed_at"] = .string(Dates.timestamp()) }
                    return row
                } }
                if i == 8 { task["is_recurring"] = .bool(true); task["recurrence_pattern"] = .object(["type": .string("weekly"), "interval": .number(1), "daysOfWeek": .array([.number(6)])]) }
                samples.append(task)
            }
            samples += children
            var inbox = Record.task(user: "preview"); inbox["title"] = .string("Read that article about slow productivity"); samples.append(inbox)
            store.snapshot.tables["tasks"] = samples
            // Plan captures: --plan-fixture adds three tasks held for This Evening and six undated Someday tasks (three older than a month).
            if arguments.contains("--plan-fixture") {
                var added: [Record] = []
                func make(_ title: String, due: Bool, daysOld: Int) -> Record {
                    var task = Record.task(user: store.userID, date: due ? Date() : nil, createdAt: ISO8601DateFormatter().string(from: Calendar.current.date(byAdding: .day, value: -daysOld, to: Date()) ?? Date()))
                    task["title"] = .string(title); return task
                }
                let evening = [make("Cook dinner for the neighbours", due: true, daysOld: 1), make("Evening run along the harbour", due: true, daysOld: 1), make("Read a chapter before bed", due: true, daysOld: 2)]
                let someday = [make("Learn to play the cello", due: false, daysOld: 92), make("Build a bookshelf for the hallway", due: false, daysOld: 61), make("See the northern lights", due: false, daysOld: 47),
                               make("Plan a small herb garden", due: false, daysOld: 9), make("Try a pottery class", due: false, daysOld: 4), make("Write down family recipes", due: false, daysOld: 2)]
                added = evening + someday
                store.snapshot.tables["tasks"] = (store.snapshot.tables["tasks"] ?? []) + added
                let today = store.calendarContext.today
                store.snapshot.tables["view_orders"] = [
                    Record(["id": .string(Planning.eveningKey(today)), "user_id": .string(store.userID), "ids": .array(evening.map { .string($0.id) })]),
                    Record(["id": .string(Planning.somedayKey), "user_id": .string(store.userID), "ids": .array(someday.map { .string($0.id) })])
                ]
            }
            // Debug only: `--focus-filter-fixture` seeds five projects and turns on a Focus filter for three, in memory.
            store.installFocusFilterFixture()
            // Layout captures: --capture-layout=<today|inbox|upcoming|project|label>:<list|board|calendar>, or picker:<scope>.
            if let spec = option("capture-layout") {
                let parts = spec.split(separator: ":").map(String.init)
                let scope: TaskScope
                switch parts.first == "picker" ? (parts.dropFirst().first ?? "upcoming") : (parts.first ?? "today") {
                case "upcoming": scope = .upcoming
                case "inbox": scope = .inbox
                case "project": scope = .project("preview-project")
                case "label": scope = .label("preview-label")
                default: scope = .today
                }
                workspace.section = SidebarItem(key: scope.preferenceKey)
                if parts.count > 1, parts.first != "picker" { store.setViewValue(scope, field: "layout", value: .string(parts[1])) }
            }
            // Daily planning captures: --dayplan-fixture replaces the samples with nine tasks due today (six estimated, over the free time).
            if DayPlanFixture.enabled {
                store.snapshot.tables["tasks"] = DayPlanFixture.tasks(user: store.userID, shutdown: DayPlanFixture.step == "shutdown")
                store.snapshot.tables["projects"] = (store.snapshot.tables["projects"] ?? []).filter { !$0.id.hasPrefix("dayplan-") } + DayPlanFixture.projects(user: store.userID)
            }
            // Schedule my day captures: --schedule-fixture (see ScheduleFixture) puts three meetings and six estimated tasks on today's Day view.
            if ScheduleFixture.enabled { ScheduleFixture.apply(store: store, workspace: workspace) }
            // Day-ring captures: --day-ring-fixture=a|c|d|e|f replaces the samples with the approved mockup's day (see DayRingFixture).
            DayRingFixture.apply(store: store, workspace: workspace)
            // Day-at-a-glance captures: --briefing-fixture=morning|amber|noestimates|nocalendar|dismissed|planned|quiet|wrapup (see BriefingFixture).
            BriefingFixture.apply(store: store, workspace: workspace)
            // Craft-moment captures: --craft-fixture=last|done|fold|open (see CraftFixture).
            CraftFixture.apply(store: store, workspace: workspace)
            // On-device AI captures: --ai-fixture seeds seven overdue tasks and two for today, keyed to today's date.
            if AIFixture.enabled { store.snapshot.tables["tasks"] = AIFixture.tasks(user: store.userID, today: store.calendarContext.today) }
            // Momentum captures: --momentum-fixture=streak|vacation|milestone adds a recorded history and goals.
            if let value = MomentumFixture.variant(arguments) { MomentumFixture.apply(to: &store.snapshot, account: store.userID, variant: value) }
            // Habit captures: --habits-fixture adds four tracked habits with a history (add --section=habits, and --habit-detail for the detail).
            if HabitFixture.enabled { HabitFixture.apply(to: &store.snapshot, account: store.userID, today: store.calendarContext.today, calendar: store.habitCalendar) }
            // Pomodoro captures: --pomodoro-fixture=work|break|ready with --capture-focus. Device-local state only.
            if let value = PomodoroFixture.variant(arguments) {
                let fixture = PomodoroFixture.apply(to: &store.snapshot, account: store.userID, today: store.calendarContext.today, calendar: store.habitCalendar, variant: value)
                PomodoroSettings.saveMode(.pomodoro); fixture.settings.save()
                PomodoroStorage.saveCycle(fixture.cycle, account: store.userID); PomodoroStorage.saveTally(fixture.tally, account: store.userID)
            }
            // Empty-state captures: --empty-fixture removes every task; =done leaves only one finished today.
            if let value = option("empty-fixture") ?? (arguments.contains("--empty-fixture") ? "" : nil) {
                store.snapshot.tables["tasks"] = []
                // =inbox leaves two undated tasks in the Inbox, =inbox,someday adds two on the Someday shelf: the empty Today's lines.
                if value.contains("inbox") {
                    store.snapshot.tables["tasks"] = ["Read that article about slow productivity", "Reply to Maya about the weekend"].map { title in
                        var task = Record.task(user: "preview"); task["title"] = .string(title); return task
                    }
                }
                if value.contains("someday") {
                    let shelf = ["Learn to play the cello", "Build a bookshelf for the hallway"].map { title -> Record in
                        var task = Record.task(user: store.userID); task["title"] = .string(title); return task
                    }
                    store.snapshot.tables["tasks"] = (store.snapshot.tables["tasks"] ?? []) + shelf
                    store.snapshot.tables["view_orders"] = [Record(["id": .string(Planning.somedayKey), "user_id": .string(store.userID), "ids": .array(shelf.map { .string($0.id) })])]
                }
                if value == "done" {
                    var task = Record.task(user: "preview", date: Date()); task["title"] = .string("Finished today"); task["completed"] = .bool(true); task["completed_at"] = .string(Dates.timestamp())
                    store.snapshot.tables["tasks"] = [task]
                }
            }
        }
        // Starter-onboarding captures: an empty workspace that the real first-run check seeds. --starter-setup-saved starts
        // with working hours already set (the welcome card then shows 1 of 6), --starter-open shows the project without
        // the sheets, and --starter-demo=quickadd ticks a task through the real Quick Add rule.
        if arguments.contains("--preview"), arguments.contains("--starter-onboarding") {
            store.snapshot = Snapshot()
            if arguments.contains("--starter-setup-saved") {
                store.snapshot.tables["view_preferences"] = [Record(["id": .string("planner"), "user_id": .string(store.userID), "working_hours": WorkingHours().document])]
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1200))
                if arguments.contains("--starter-open") { workspace.section = .project(Onboarding.projectID(account: store.userID)) }
                if option("starter-demo") == "quickadd" { store.observeOnboardingQuickAdd(taskID: "demo", groups: ["due_date", "priority"]) }
            }
        }
        // Applied after every fixture: they call startLocal() and reset navigation to Today while they seed.
        if let value = option("section") { workspace.section = SidebarItem(key: value) }
        // Agents captures and tests (Phase 11.7): demo connections and an activity log, after the demo tasks exist.
        if AgentRuntime.isFixture {
            if arguments.contains("--agents-demo") { AgentRuntime.shared.seedDemo(store: store, workspace: workspace) }
            Task { await AgentRuntime.shared.openDebugSurfaces() }
        }
        #endif
    }
}

/// Sidebar ▸ content list ▸ inspector. The inspector is a real trailing column, not a sheet.
/// One search in the toolbar: "This list" filters the current list as you type; "Everywhere" opens the Finder on Return
/// (⌘F opens it directly, ⇧⌘F focuses this field). Applied by each destination so it sits with that destination's toolbar items.
struct ToolbarSearch: ViewModifier {
    @Environment(Workspace.self) private var workspace
    func body(content: Content) -> some View {
        @Bindable var workspace = workspace
        content
            .searchable(text: Binding(get: { workspace.searchScope == .list ? workspace.search : workspace.everywhereQuery },
                                      set: { if workspace.searchScope == .list { workspace.search = $0 } else { workspace.everywhereQuery = $0 } }),
                        isPresented: $workspace.searchPresented, placement: .toolbar, prompt: Text("Search"))
            .searchScopes($workspace.searchScope) {
                Text("This list").tag(Workspace.SearchScope.list)
                Text("Everywhere").tag(Workspace.SearchScope.everywhere)
            }
            .onSubmit(of: .search) {
                guard workspace.searchScope == .everywhere else { return }
                workspace.finderInitialQuery = workspace.everywhereQuery; workspace.finderPresented = true
            }
            .onChange(of: workspace.searchScope) { _, scope in
                if scope == .everywhere { workspace.everywhereQuery = workspace.search; workspace.search = "" }
                else { workspace.search = workspace.everywhereQuery; workspace.everywhereQuery = "" }
            }
    }
}

struct WorkspaceView: View {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var printCommand = TaskPrintCommand()
    @State private var listCommands = ListToolbarCommands()
    var body: some View {
        @Bindable var workspace = workspace
        GeometryReader { window in
            NavigationSplitView(columnVisibility: $columns) {
                SidebarView()
                    .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
            } detail: {
                VStack(spacing: 0) {
                SharedStorageSetupBanner()
                Group {
                    if workspace.section == .someday { SomedayView() }
                    else if workspace.section == .habits { HabitsView() }
                    else if workspace.section == .calendar {
                        // Use the window budget, including space for the expanded sidebar, so
                        // toggling it cannot trigger a second calendar layout mid-transition.
                        // The day panel is hidden by default: the week already shows the day (owner decision 6).
                        CalendarView(showsDayPanel: workspace.calendarDayPanel && window.size.width >= 1240, windowWidth: window.size.width)
                    }
                    else { TaskListView(scope: workspace.scope, preferenceKey: workspace.section.key) }
                }
                .id(workspace.section)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                // Outside the per-section identity: switching lists updates these items instead of recreating them.
                .modifier(ListToolbar(windowWidth: window.size.width))
            }
            .navigationSplitViewStyle(.prominentDetail)
            .navigationTitle(workspace.navigationTitle)
            .navigationSubtitle(workspace.sheetTitle == nil ? workspace.navigationSubtitle : "")
            .modifier(ToolbarSearch())
        }
        .sheet(isPresented: $workspace.finderPresented, onDismiss: { workspace.finishFinderDismissal() }) { FinderView() }
        .sheet(item: $workspace.planning, onDismiss: { workspace.planningStart = nil }) { kind in PlanDayView(kind: kind, queue: workspace.planQueue(kind), start: workspace.planningStart) }
        .sheet(isPresented: $workspace.shuttingDown) { DayPlanShutdownView() }
        .sheet(item: $workspace.brainDump) { BrainDumpView(request: $0) }
        .sheet(item: $workspace.liveCapture) { LiveCaptureSheet(request: $0) }
        .sheet(item: $workspace.smartReschedule) { SmartRescheduleView(request: $0) }
        .sheet(isPresented: $workspace.setupDay) { SetUpYourDaySheet { store.onboardingStage = .welcome } }
        .sheet(isPresented: $workspace.onboarding) { OnboardingView() }
        .onAppear {
            // Fixtures opt in with --onboarding (the welcome card) or --onboarding-setup, so tests stay deterministic.
            #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("--onboarding-setup") { workspace.setupDay = true }
            else if arguments.contains("--onboarding") { Task { try? await Task.sleep(for: .milliseconds(600)); workspace.onboarding = true } }
            // `--live-capture-open` opens the listening sheet at launch (with `--live-capture-fixture`), for captures.
            if arguments.contains("--live-capture-open") { Task { try? await Task.sleep(for: .milliseconds(900)); workspace.openLiveCapture() } }
            #endif
            store.starterOnboardingCheck()
        }
        // First run: a new account (or the local workspace) is given its starter project once, after its first read.
        .onChange(of: store.lastSync) { _, _ in store.starterOnboardingCheck() }
        .onChange(of: store.signedIn) { _, _ in store.starterOnboardingCheck() }
        .onChange(of: store.onboardingStage) { _, stage in
            guard let stage else { return }
            store.onboardingStage = nil
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--starter-open") { return }
            #endif
            Task { @MainActor in
                // The sheet that just closed needs a beat before the next one can open.
                switch stage {
                case .setup: workspace.setupDay = true
                case .welcome: try? await Task.sleep(for: .milliseconds(450)); workspace.onboarding = true
                case .openProject: workspace.openStarterProject()
                }
            }
        }
        .onChange(of: store.onboardingAnnouncement) { _, announcement in
            guard let announcement else { return }
            store.onboardingAnnouncement = nil
            workspace.confirm(announcement.message, undoable: true, celebration: announcement.detail, tint: StarterStyle.tint)
        }
        .onChange(of: CalendarBusyStore.shared.revision) { _, _ in
            if CalendarBusyStore.shared.onboardingConnected { store.observeOnboarding(.calendarConnected) }
        }
        .modifier(KeyRouter())
        .environment(printCommand)
        .environment(listCommands)
        .focusedSceneValue(\.taskfoldPrint, printCommand)
        .accessibilityIdentifier("nativeWorkspace")
        #if DEBUG
        .overlay(alignment: .topLeading) {
            // Fixture UI tests read the real number of task rows to prove an Add and its undo.
            if LiveSpeechFactory.fixtureName != nil {
                Color.clear.frame(width: 4, height: 4).allowsHitTesting(false).accessibilityElement(children: .ignore)
                    .accessibilityLabel("Task rows: \(store.rows("tasks").count)").accessibilityIdentifier("liveStoreTaskCount")
            }
        }
        #endif
    }
}

#if DEBUG
/// Settings written by Debug fixture and preview launches. In the real app's bundle they go to the volatile
/// argument domain, so a fixture run never changes what the next normal launch reads (mac-r2 OA-1). Isolated
/// test bundles keep their own defaults domain, so tests there may still change these settings through the UI.
enum FixtureDefaults {
    static let productionBundle = "com.dbakp.taskfold.mac"
    static var isFixtureRun: Bool {
        ProcessInfo.processInfo.arguments.dropFirst().contains { $0 == "--uitesting" || $0 == "--preview" || $0.hasPrefix("--capture") || $0.hasSuffix("-fixture") || $0.hasSuffix("-seed") }
    }
    static func set(_ value: Any, forKey key: String, defaults: UserDefaults = .standard, bundle: String? = Bundle.main.bundleIdentifier) {
        guard bundle == productionBundle else { defaults.set(value, forKey: key); return }
        var domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        domain[key] = value
        defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
    }
}

enum DebugCapture {
    /// The task table in a window, for fixtures that need the list to be first responder.
    @MainActor static func taskTable(in window: NSWindow) -> NSTableView? {
        func tables(_ view: NSView) -> [NSTableView] { (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables) }
        return window.contentView.flatMap { tables($0).first { $0.accessibilityIdentifier() == "taskList" } }
    }
    /// Sends a key to the app's key window from inside the app, for fixtures: "cmd-down", "cmd-up", "esc".
    @MainActor static func sendKey(_ key: String) {
        let codes: [String: (UInt16, NSEvent.ModifierFlags)] = ["cmd-down": (125, .command), "cmd-up": (126, .command), "esc": (53, [])]
        guard let (code, flags) = codes[key], let window = NSApp.keyWindow,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
        NSApp.sendEvent(event)
    }
    /// The app's own windows as the screen shows them (popovers, toolbar glass and materials included), composited in place.
    /// `CGWindowListCreateImage` is hidden from the SDK but still answers for an app's own windows.
    @MainActor static func screenComposite(_ windows: [NSWindow]) -> Data? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let capture = unsafeBitCast(symbol, to: Capture.self)
        var union = NSRect.null
        for window in windows { union = union.union(window.frame) }
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(union.width * scale), pixelsHigh: Int(union.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
        for window in windows {
            // kCGWindowListOptionIncludingWindow (8); kCGWindowImageBoundsIgnoreFraming (1) | kCGWindowImageBestResolution (8).
            guard let image = capture(.null, 8, UInt32(window.windowNumber), 9)?.takeRetainedValue() else { continue }
            let target = NSRect(x: (window.frame.minX - union.minX) * scale, y: (window.frame.minY - union.minY) * scale, width: window.frame.width * scale, height: window.frame.height * scale)
            context.cgContext.draw(image, in: target)
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
    /// A view hosted alone in an offscreen window renders upside down through `layer.render`; this returns it upright as PNG data.
    @MainActor static func upright(_ root: NSView) -> Data? {
        guard let tiff = image(of: root).tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let cg = rep.cgImage,
              let context = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(cg.height)); context.scaleBy(x: 1, y: -1)
        context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
    /// Cache-displays the window frame, then repaints each visual-effect region with a solid background and
    /// its own subviews, because material backdrops cannot be rendered offscreen.
    @MainActor static func image(of root: NSView) -> NSImage {
        let image = NSImage(size: root.bounds.size)
        guard let layer = root.layer else { return image }
        // Material backdrop layers sample what is behind the window, which does not exist offscreen and renders as
        // noise; hide them and render the Core Animation tree, which includes vibrant content that view caching skips.
        for effect in allEffects(under: root) { effect.material = .windowBackground; effect.state = .inactive; effect.blendingMode = .withinWindow }
        hideBackdrops(layer)
        root.layoutSubtreeIfNeeded(); root.displayIfNeeded()
        let scale = root.window?.backingScaleFactor ?? 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(root.bounds.width * scale), pixelsHigh: Int(root.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return image }
        rep.size = root.bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: scale, y: scale)
        NSColor.windowBackgroundColor.setFill(); root.bounds.fill()
        layer.render(in: context.cgContext)
        NSGraphicsContext.restoreGraphicsState()
        image.addRepresentation(rep)
        return image
    }
    private static func allEffects(under view: NSView) -> [NSVisualEffectView] {
        view.subviews.flatMap { (($0 as? NSVisualEffectView).map { [$0] } ?? []) + allEffects(under: $0) }
    }
    private static func hideBackdrops(_ layer: CALayer) {
        if String(describing: type(of: layer)).contains("Backdrop") { layer.isHidden = true }
        layer.sublayers?.forEach(hideBackdrops)
    }
    /// Rect of `view` in the (unflipped) bitmap coordinate space of `root`.
    private static func rect(of view: NSView, in root: NSView) -> NSRect {
        var r = root.convert(view.bounds, from: view)
        if root.isFlipped { r.origin.y = root.bounds.height - r.origin.y - r.height }
        return r
    }
    @MainActor private static func paint(_ view: NSView, root: NSView) {
        guard !view.isHidden, view.alphaValue > 0 else { return }
        let target = rect(of: view, in: root)
        if view is NSVisualEffectView {
            NSColor.windowBackgroundColor.setFill(); target.fill()
            for sub in view.subviews { paint(sub, root: root) }
            return
        }
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            let image = NSImage(size: view.bounds.size); image.addRepresentation(rep)
            image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        for effect in topEffects(under: view) { paint(effect, root: root) }
    }
    private static func topEffects(under view: NSView) -> [NSView] {
        view.subviews.flatMap { $0 is NSVisualEffectView ? [$0] : topEffects(under: $0) }
    }
}
#endif

/// Advertises what the window shows (one selected task, otherwise Today, Calendar or a project) as the single
/// Handoff activity. Nothing is advertised while signed out or in a local-only account.
struct HandoffAdvertising: ViewModifier {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    private var destination: HandoffActivity.Destination? {
        if workspace.selection.count == 1, let id = workspace.selection.first, store.record("tasks", id: id) != nil { return .task(id) }
        switch workspace.section {
        case .today: return .today
        case .calendar: return .calendar
        case .project(let id): return .project(id)
        default: return nil
        }
    }
    func body(content: Content) -> some View {
        let activity = store.signedIn && !store.localMode ? destination.flatMap { HandoffActivity.make($0, account: store.userID) } : nil
        content.userActivity(HandoffActivity.activityType, isActive: activity != nil) { activity?.apply(to: $0) }
    }
}
