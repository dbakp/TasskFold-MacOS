import SwiftUI
import UserNotifications

@main
struct TaskfoldMacApp: App {
    @State private var store: Store
    @State private var workspace: Workspace
    @AppStorage("appearance") private var appearance = "system"
    /// Read here so a new accent re-renders the scene; `Color.taskfold` resolves it everywhere else.
    @AppStorage("accent") private var accent = "rose"
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage(GlobalQuickAddSettings.menuBarKey) private var showInMenuBar = true
    private var tint: Color { Color.adaptiveAccent(accent) }

    init() {
        DS.Font.registerBundledFonts()
        #if DEBUG
        // Fixture launches are force-quit by the test runner, which leaves window-restoration state that can
        // restore "no windows" on the next launch. Ignore it for fixtures so every test starts with a window.
        let arguments = ProcessInfo.processInfo.arguments
        ChildRowsFixture.enableFlagIfRequested()
        CalendarLinkFixture.install()
        // Preview launches state the accent explicitly so one capture cannot tint the next. Set before any view reads
        // it, and kept out of the real app's saved settings (FixtureDefaults).
        if let value = arguments.first(where: { $0.hasPrefix("--accent=") }) { FixtureDefaults.set(String(value.dropFirst("--accent=".count)), forKey: "accent") }
        else if arguments.contains("--preview") { FixtureDefaults.set("rose", forKey: "accent") }
        if arguments.contains("--uitesting") || arguments.contains("--preview") || TeamEditorNativeFixture.enabled || ProcessInfo.processInfo.environment["TASKFOLD_TRACE"] == "1" {
            UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        }
        #endif
        // One store per process: App Intents and notification actions act on the same data the window shows.
        let store = Store.shared
        NativeCalendarAuthorization.install()
        _store = State(initialValue: store)
        let workspace = Workspace(store: store)
        _workspace = State(initialValue: workspace)
        // The global Quick Add hot key works with every window closed, so it starts with the app rather than a view.
        var registersHotKey = true
        #if DEBUG
        let launch = ProcessInfo.processInfo.arguments
        registersHotKey = !launch.contains("--uitesting") && !launch.contains { $0.hasPrefix("--capture") }
        #endif
        GlobalQuickAddController.shared.start(store: store, workspace: workspace, registersHotKey: registersHotKey)
        MenuBarClock.shared.start()
        // The socket `taskfold-mcp` talks to (Phase 11.6). Every request is denied until the main switch is on.
        AgentRuntime.shared.start(store: store, workspace: workspace)
    }

    private var menuBarInserted: Binding<Bool> {
        #if DEBUG
        // UI-test hosts get no menu bar item, so a fixture run never leaves one behind.
        if ProcessInfo.processInfo.arguments.contains("--uitesting") { return .constant(false) }
        #endif
        // MenuBarExtra writes this back on scene updates (every click in the list), even unchanged. Each write posted a defaults
        // change that re-rendered every view holding a stored preference (every task row among them), so a
        // click in the list cost a full window re-render. Only an actual change is written.
        let stored = $showInMenuBar
        return Binding(get: { stored.wrappedValue }, set: { if stored.wrappedValue != $0 { stored.wrappedValue = $0 } })
    }

    @ViewBuilder private var mainContent: some View {
        #if DEBUG
        if AccountRemovalNativeFixture.recoveryTesting { AccountRemovalRecoveryFixtureView() }
        else if AudioCommentNativeFixture.ownerReviewTesting { AudioOwnerReviewNativeFixtureView() }
        else if AudioCommentNativeFixture.conversationTesting { AudioConversationNativeFixtureView() }
        else if AudioCommentNativeFixture.enabled { AudioCommentNativeFixtureView() }
        else if ProjectAdoptionNativeFixture.enabled { ProjectAdoptionNativeFixtureView() }
        else if WorkflowUndoNativePeer.enabled { WorkflowUndoNativeFixtureView() }
        else if TeamEditorNativeFixture.enabled { TeamEditorNativeFixtureView() }
        else if TeamOrganizationFixture.enabled { NavigationStack { TeamOrganizationView() } }
        else if WebhookManagementFixture.enabled { NavigationStack { WebhookAccessView(fixture: true) } }
        else if AutomationManagementFixture.enabled { NavigationStack { AutomationAccessView(fixture: true) } }
        else if AccountRemovalNativeFixture.enabled { AccountRemovalProofView() }
        else { RootView() }
        #else
        RootView()
        #endif
    }
    var body: some Scene {
        WindowGroup("Taskfold") {
            mainContent
                // The widget setup banner lives in the detail column (WorkspaceView), never above the split view.
                .safeAreaInset(edge: .top, spacing: 0) { AccountRemovalRecoveryBanner().environment(store) }
                .task {
                    #if DEBUG
                    if TeamEditorNativeFixture.enabled || TeamOrganizationFixture.enabled || AutomationManagementFixture.enabled || AccountRemovalNativeFixture.enabled { return }
                    #endif
                    await store.resumeAccountRemovals()
                }
                // A launch that could not read the removal vault retries when the app becomes active.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await store.resumeAccountRemovalsIfDeferred() }
                }
                .environment(store)
                .environment(workspace)
                .tint(tint)
                .preferredColorScheme(appearance == "system" ? nil : appearance == "dark" ? .dark : .light)
                .frame(minWidth: 820, minHeight: 520)
                // Widget and notification URLs should reuse an open workspace window.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
        .handlesExternalEvents(matching: ["*"])
        .defaultSize(width: 1380, height: 840)
        .windowToolbarStyle(.unified)
        .commands { TaskfoldCommands(workspace: workspace, store: store) }

        MenuBarExtra(isInserted: menuBarInserted) {
            MenuBarContent().environment(store).environment(workspace)
        } label: {
            MenuBarLabel().environment(store)
        }
        .menuBarExtraStyle(.window)

        Settings {
            #if DEBUG
            if WorkflowUndoNativePeer.enabled {
                Text("Account settings are outside this isolated workflow test.")
            } else {
                SettingsView().environment(store).environment(workspace)
                    .preferredColorScheme(appearance == "system" ? nil : appearance == "dark" ? .dark : .light)
            }
            #else
            SettingsView().environment(store).environment(workspace)
                .preferredColorScheme(appearance == "system" ? nil : appearance == "dark" ? .dark : .light)
            #endif
        }
    }
}

/// Shared synchronously with every open inspector before macOS may terminate.
@MainActor final class TerminationSaveRequest {
    static let notification = Notification.Name("Taskfold.savePendingInspectorEdits")
    var hasUnsavedEdits = false
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var preservingAudioBeforeQuit = false
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let request = TerminationSaveRequest()
        NotificationCenter.default.post(name: TerminationSaveRequest.notification, object: request)
        if !Store.shared.flushEditorSessions() { request.hasUnsavedEdits = true }
        guard !request.hasUnsavedEdits else { return .terminateCancel }
        guard AudioCommentCapture.hasUnpreservedWork else { return .terminateNow }
        guard !preservingAudioBeforeQuit else { return .terminateLater }
        preservingAudioBeforeQuit = true
        Task { @MainActor in
            let kept = await AudioCommentCapture.preserveForDeparture()
            preservingAudioBeforeQuit = false
            sender.reply(toApplicationShouldTerminate: kept)
            if !kept {
                let alert = NSAlert()
                alert.messageText = "Audio recovery needs attention"
                alert.informativeText = "Taskfold could not confirm every recording’s recovery copy. Keep the app open and retry recovery or Finish saving before quitting."
                alert.addButton(withTitle: "Keep Taskfold open")
                alert.runModal()
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { GlobalQuickAddController.shared.stop() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        ReminderCategory.register(minutes: Store.shared.reminderSnoozeMinutes)
        #if DEBUG
        if ProcessInfo.processInfo.environment["TASKFOLD_TRACE"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let text = NSApp.windows.map { "\($0.className) visible=\($0.isVisible) \($0.frame)" }.joined(separator: "\n")
                try? Data("windows: \(NSApp.windows.count)\n\(text)".utf8).write(to: FileManager.default.temporaryDirectory.appending(path: "trace-windows.txt"))
            }
        }
        #endif
    }
    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in await Store.shared.receivedRemoteReminderToken(deviceToken) }
    }
    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { @MainActor in Store.shared.failedRemoteReminderToken() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { sender.windows.first?.makeKeyAndOrderFront(nil) }
        return true
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        if notification.request.content.categoryIdentifier == FocusFinish.category || notification.request.identifier.hasPrefix(FocusFinish.prefix) {
            let receipt = FocusFinishReceipt(info: notification.request.content.userInfo)
            let valid = await MainActor.run { receipt.map { Store.shared.validFocusFinish($0) } ?? false }
            return valid ? [.banner, .sound] : []
        }
        guard notification.request.content.categoryIdentifier == ReminderCategory.identifier || notification.request.identifier.hasPrefix(ReminderRequest.prefix) else { return [.banner, .sound] }
        let valid = await MainActor.run { Store.shared.validReminder(notification.request.content.userInfo) != nil }
        return valid ? [.banner, .sound] : []
    }
    /// Reminder actions mirror iOS: complete, snooze for the displayed delay, or move to tomorrow.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.notification.request.content.categoryIdentifier == FocusFinish.category || response.notification.request.identifier.hasPrefix(FocusFinish.prefix) {
            guard response.actionIdentifier == UNNotificationDefaultActionIdentifier, let receipt = FocusFinishReceipt(info: response.notification.request.content.userInfo) else { return }
            // Retain a bounded receipt until Root has loaded the receiving workspace on a cold launch.
            await MainActor.run { NotificationRoute.shared.focusReceipt = receipt }
            return
        }
        #if DEBUG
        await MacNotificationResponseHoldFixture.shared.hold(account: response.notification.request.content.userInfo["accountID"] as? String ?? "", action: response.actionIdentifier)
        #endif
        if let route = await Store.shared.handleReminder(response.notification.request.content.userInfo, action: response.actionIdentifier) {
            await MainActor.run { NotificationRoute.shared.taskRequest = route }
        }
        #if DEBUG
        await MainActor.run { MacNotificationResponseHoldFixture.shared.finished(account: Store.shared.userID) }
        #endif
    }
}

@MainActor @Observable
final class NotificationRoute {
    static let shared = NotificationRoute()
    var taskRequest: ReminderTaskRoute?
    var focusReceipt: FocusFinishReceipt?
}

/// Menu bar commands mirror every keyboard shortcut in the window so they are discoverable and scriptable.
/// Native field editors own their text history. Refresh command validation when
/// that responder's history changes, even when no workspace model changed.
@MainActor @Observable private final class NativeHistoryCommandUpdates {
    var revision = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    init() {
        let names: [Notification.Name] = [NSControl.textDidBeginEditingNotification, NSControl.textDidChangeNotification,
            NSControl.textDidEndEditingNotification, NSText.didChangeNotification, .NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange,
            .NSUndoManagerDidRedoChange, NSWindow.didBecomeKeyNotification]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.revision &+= 1 }
            })
        }
    }
    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }
}

struct TaskfoldCommands: Commands {
    @State private var historyUpdates = NativeHistoryCommandUpdates()
    @FocusedValue(\.taskfoldPrint) private var printAction
    @FocusedValue(\.taskfoldNoteParagraphCommands) private var noteParagraphCommands
    @Environment(\.openSettings) private var openSettings
    let workspace: Workspace
    let store: Store
    var body: some Commands {
        let _ = historyUpdates.revision
        CommandGroup(replacing: .undoRedo) {
            // After a click on a plain control (Apply, a toolbar button) the first responder is SwiftUI's key-view proxy, which has no
            // undo manager, so fall back to the window's own: that is the one `Workspace.run` registers on.
            let responderManager = NSApp.keyWindow?.firstResponder?.undoManager
            let manager = responderManager ?? NSApp.keyWindow?.undoManager
            Button(manager?.undoMenuItemTitle ?? "Undo") {
                if responderManager != nil { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) } else { manager?.undo() }
            }.keyboardShortcut("z", modifiers: .command)
                .disabled(manager?.canUndo != true)
            Button(manager?.redoMenuItemTitle ?? "Redo") {
                if responderManager != nil { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) } else { manager?.redo() }
            }.keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(manager?.canRedo != true)
        }
        CommandGroup(replacing: .printItem) {
            // On Today, ⌘P is Plan (day-ring design); Print or Export stays in this menu and keeps ⌘P everywhere else.
            Button("Print or Export…") { printAction?.perform() }
                .keyboardShortcut(workspace.section == .today ? nil : KeyboardShortcut("p", modifiers: .command)).disabled(printAction?.isEnabled != true)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Task") { workspace.quickAddFocusRequest += 1 }.keyboardShortcut("n", modifiers: .command)
            Button("New Project…") { workspace.newProjectRequest += 1 }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Filter…") { workspace.newFilterRequest += 1 }.disabled(!store.signedIn)
            Button("New Label…") { workspace.newLabelRequest += 1 }.disabled(!store.signedIn)
            Button("New Section…") { workspace.newSectionRequest += 1 }.keyboardShortcut("n", modifiers: [.command, .option])
                .disabled({ if case .project = workspace.section { return false }; return true }())
            Divider()
            Button("Import…") { workspace.settingsTab = .imports; openSettings() }
            Button("Add Multiple Tasks…") { workspace.toolRequest = .multipleTasks }.disabled(!store.signedIn)
            Button("Brain Dump…") { workspace.openBrainDump() }.keyboardShortcut("b", modifiers: [.command, .option]).disabled(!store.signedIn)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Search Everywhere…") { workspace.finderPresented = true }.keyboardShortcut("f", modifiers: .command)
            Button("Find Commands…") { workspace.finderPresented = true }.keyboardShortcut("k", modifiers: .command)
            Button("Search This List") { workspace.searchScope = .list; workspace.searchPresented = true }.keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(workspace.section == .calendar)
        }
        // Tools that used to sit in the sidebar and toolbar. The sidebar foot's "⋯" menu opens the same ones.
        CommandGroup(before: .windowList) {
            Button("Pinned Notes") { workspace.toolRequest = .pinnedNotes }.disabled(!store.signedIn)
            Button("Mentions") { workspace.toolRequest = .mentions }.disabled(!store.signedIn)
            Button("Weekly Review") { workspace.toolRequest = .weeklyReview }.disabled(!store.signedIn)
            Button("Insights") { workspace.toolRequest = .insights }.disabled(!store.signedIn)
            Button("Project Pulse") { workspace.toolRequest = .projectPulse }.disabled(!store.signedIn)
            Button("Templates") { workspace.toolRequest = .templates }.disabled(!store.signedIn)
            Button("Shared Drafts") { workspace.toolRequest = .sharedDrafts }.disabled(!store.signedIn)
            Button("Archived Projects") { workspace.toolRequest = .archivedProjects }.disabled(!store.signedIn)
            Divider()
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--uitesting") {
            CommandMenu("Fixture") {
                Button("Report Native Layout") { DebugDiagnostics.report(workspace) }
                    .keyboardShortcut("d", modifiers: [.command, .option, .control])
            }
        }
        #endif
        #if DEBUG
        if CalendarLinkFixture.enabled {
            CommandMenu("Calendar Fixture") {
                Button("Move Earliest Event 60 Minutes Later") { CalendarLinkFixture.move(minutes: 60) }
                Button("Delete Earliest Event") { CalendarLinkFixture.deleteEvent() }
                Button("Add Vendor Call Over First Block") { CalendarLinkFixture.addMeeting(tasks: store.tasks) }
            }
        }
        #endif
        CommandMenu("Account") {
            Button("Manage Account…") { workspace.settingsTab = .account; openSettings() }
            if store.localMode {
                Button("Sign In…") { workspace.signInRequested = true }.keyboardShortcut("l", modifiers: [.command, .shift])
            }
            Button("Import…") { workspace.settingsTab = .imports; openSettings() }
            Button("Invitations…") { workspace.settingsTab = .invitations; openSettings() }
        }
        CommandMenu("Task") {
            // Space and Return are handled by the focused list itself so typing in text fields is never intercepted.
            Button(completeTitle) { workspace.toggle(workspace.actionSelection) }.keyboardShortcut("k", modifiers: [.command, .shift]).disabled(workspace.actionSelection.isEmpty)
            Button("Edit Task") { if let id = workspace.actionSelection.first, workspace.actionSelection.count == 1 { workspace.open(id) } }.keyboardShortcut("e", modifiers: .command).disabled(workspace.actionSelection.count != 1)
            // Child rows: ⌘] nests the task under the one above it, ⌘[ lifts it one level. ⌥⌘→ / ⌥⌘← do the same from the focused list
            // (AppKitTaskTableView.keyDown), for keyboards that cannot type the brackets; a menu item shows only one shortcut.
            Button("Indent Task") { if let id = workspace.actionSelection.first, workspace.actionSelection.count == 1 { workspace.indentTask(id) } }
                .keyboardShortcut("]", modifiers: .command).disabled(workspace.actionSelection.count != 1 || !workspace.canIndent(workspace.actionSelection.first ?? ""))
            Button("Outdent Task") { if let id = workspace.actionSelection.first, workspace.actionSelection.count == 1 { workspace.outdentTask(id) } }
                .keyboardShortcut("[", modifiers: .command).disabled(workspace.actionSelection.count != 1 || !workspace.canOutdent(workspace.actionSelection.first ?? ""))
            Button("Make it a Task") { if let id = workspace.actionSelection.first, workspace.actionSelection.count == 1 { workspace.makeTask(id) } }
                .disabled(workspace.actionSelection.count != 1 || !workspace.canOutdent(workspace.actionSelection.first ?? ""))
            Divider()
            Menu("Reschedule") {
                Button("Today") { workspace.reschedule(workspace.actionSelection, to: Dates.day(Date()), label: "today") }.keyboardShortcut("t", modifiers: [.command, .option])
                Button("Tomorrow") { workspace.reschedule(workspace.actionSelection, to: Dates.day(Calendar.current.date(byAdding: .day, value: 1, to: Date())!), label: "tomorrow") }.keyboardShortcut("t", modifiers: [.command, .option, .shift])
                Button("This Weekend") { if let day = store.datePhraseDay("this weekend") { workspace.reschedule(workspace.actionSelection, to: Dates.day(day), label: "the weekend") } }.disabled(store.datePhrasePreferences == nil)
                Button("Next Week") { if let day = store.datePhraseDay("next week") { workspace.reschedule(workspace.actionSelection, to: Dates.day(day), label: "next week") } }.disabled(store.datePhrasePreferences == nil)
                Divider()
                Button("Remove Date") { workspace.reschedule(workspace.actionSelection, to: nil, label: "") }
            }.disabled(workspace.actionSelection.isEmpty)
            Button("Edit Deadlines…") { workspace.editDeadlines(workspace.actionSelection) }.keyboardShortcut("d", modifiers: [.command, .option, .shift]).disabled(workspace.actionSelection.isEmpty)
            Button("Assign Shared Tasks…") { workspace.assignSharedSelection(workspace.actionSelection) }.disabled(!store.hasSharedTaskSelection(workspace.actionSelection))
            Button("Edit Shared Labels…") { workspace.editSharedLabels(workspace.actionSelection) }.disabled(!store.hasSharedTaskSelection(workspace.actionSelection))
            Button("Edit Estimates…") { workspace.editEstimates(workspace.actionSelection) }.disabled(workspace.actionSelection.isEmpty)
            Menu("Move to Project") {
                Button("Inbox") { workspace.move(workspace.actionSelection, toProject: "") }
                ForEach(store.projects) { project in Button(project.name) { workspace.move(workspace.actionSelection, toProject: project.id) } }
            }.disabled(workspace.actionSelection.isEmpty)
            if let noteParagraphCommands {
                Menu("Text style") {
                    ForEach(NoteFormatting.ParagraphStyle.allCases, id: \.self) { style in
                        Button(style.title) { noteParagraphCommands.apply(style) }
                            .keyboardShortcut(KeyEquivalent(Character(String(style.level ?? 0))), modifiers: [.command, .option])
                    }
                }.disabled(!noteParagraphCommands.enabled)
            } else {
            Menu("Priority") {
                ForEach(1...4, id: \.self) { n in
                    Button(n == 4 ? "None" : "Priority \(n)") { workspace.setPriority(workspace.actionSelection, n) }.keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: [.command, .option])
                }
            }.disabled(workspace.actionSelection.isEmpty)
            }
            Button("Duplicate") { workspace.duplicate(workspace.actionSelection) }.keyboardShortcut("d", modifiers: .command).disabled(workspace.actionSelection.isEmpty)
            Divider()
            Button("Start Focus Session…") { workspace.requestFocus(taskID: workspace.actionSelection.count == 1 ? workspace.actionSelection.first : nil) }
                .keyboardShortcut("f", modifiers: [.command, .option]).disabled(!store.signedIn)
            Divider()
            Button("Delete") { workspace.delete(workspace.actionSelection) }.keyboardShortcut(.delete, modifiers: .command).disabled(workspace.actionSelection.isEmpty)
        }
        CommandGroup(before: .sidebar) {
            Button("Today") { workspace.section = .today }.keyboardShortcut("1", modifiers: .command)
            Button("Inbox") { workspace.section = .inbox }.keyboardShortcut("2", modifiers: .command)
            Button("Upcoming") { workspace.section = .upcoming }.keyboardShortcut("3", modifiers: .command)
            Button("Calendar") { workspace.section = .calendar }.keyboardShortcut("4", modifiers: .command)
            Button("All Tasks") { workspace.section = .all }.keyboardShortcut("5", modifiers: .command)
            Divider()
            Button(workspace.details.isShown ? "Hide Details" : "Show Details") { workspace.details.toggleFromToolbar() }.keyboardShortcut("i", modifiers: [.command, .option]).disabled(workspace.actionSelection.isEmpty && !workspace.details.isShown)
            Button(workspace.calendarDayPanel ? "Hide Day Panel" : "Show Day Panel") { workspace.calendarDayPanel.toggle() }.disabled(workspace.section != .calendar)
            // The toolbar switcher is Day · Week · Month · Year; the rarer ranges live here.
            Menu("Days in Calendar") {
                ForEach([CalendarMode.threeDay, .fiveDay, .week], id: \.self) { mode in
                    Toggle(mode == .week ? "7 Days (Week)" : mode.title, isOn: Binding(get: { workspace.calendarMode == mode }, set: { if $0 { workspace.calendarMode = mode } }))
                }
            }.disabled(workspace.section != .calendar)
            Divider()
            // ⌃⌘ rather than ⌥⌘: ⌥⌘1 to ⌥⌘4 already set a task's priority.
            ForEach(Array(TaskLayout.allCases.enumerated()), id: \.element) { index, layout in
                Button("\(layout.title) Layout") { workspace.setLayout(layout) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.control, .command])
                    .disabled(!workspace.availableLayouts.contains(layout))
            }
            Divider()
            Button(workspace.planTrayShown ? "Done Planning" : "Plan Into the Ring") { workspace.planTrayShown.toggle() }
                .keyboardShortcut(workspace.section == .today ? KeyboardShortcut("p", modifiers: .command) : nil)
                .disabled(!store.signedIn || workspace.section != .today)
            Button("Plan Your Day…") { workspace.planning = .day }.keyboardShortcut("p", modifiers: [.command, .option]).disabled(!store.signedIn)
            Button("Schedule My Day") {
                workspace.section = .calendar; workspace.calendarMode = .day
                workspace.calendarDay = Calendar.current.startOfDay(for: Date()); workspace.scheduleMyDayPending = true
            }.keyboardShortcut("s", modifiers: [.command, .option]).disabled(!(store.signedIn || store.localMode))
            Button("Review This Week…") { workspace.planning = .week }.keyboardShortcut("w", modifiers: [.command, .option]).disabled(!store.signedIn)
            Button("Reschedule Overdue Smartly…") { workspace.openSmartReschedule() }.disabled(!store.signedIn)
            Button("Shut Down Day…") { workspace.shuttingDown = true }.keyboardShortcut("e", modifiers: [.command, .option]).disabled(!store.signedIn)
            Divider()
            Button("Sync Now") { Task { await store.sync() } }.keyboardShortcut("r", modifiers: .command).disabled(store.localMode || !store.signedIn)
            Divider()
        }
        CommandGroup(replacing: .help) {
            Button("Show Starter Project") { workspace.openStarterProject() }.disabled(!store.signedIn).accessibilityIdentifier("showStarterProject")
            Button("Taskfold Help") { NSWorkspace.shared.open(URL(string: "https://github.com/dbakp/TasskFold-MacOS")!) }
        }
    }
    private var completeTitle: String {
        let tasks = workspace.selectedTasks
        if tasks.count > 1 { return tasks.allSatisfy(\.completed) ? "Reopen Tasks" : "Complete Tasks" }
        return tasks.first?.completed == true ? "Reopen Task" : "Complete Task"
    }
}

#if DEBUG
/// Holds one real OS callback only in an explicitly opted-in isolated Mac test app.
@MainActor @Observable final class MacNotificationResponseHoldFixture {
    static let shared = MacNotificationResponseHoldFixture()
    static var enabled: Bool {
        Bundle.main.bundleIdentifier == "com.dbakp.taskfold.mac.p0notificationtests" &&
            ProcessInfo.processInfo.arguments.contains("--notification-callback-hold-testing")
    }
    private(set) var phase = "Idle"
    private(set) var account = ""
    private(set) var action = ""
    private(set) var receiver = ""
    private var armed = false
    @ObservationIgnored private var continuation: CheckedContinuation<Void, Never>?
    var status: String { [phase, account, action, receiver].joined(separator: "|") }
    func arm() {
        guard Self.enabled, continuation == nil else { return }
        account = ""; action = ""; receiver = ""; armed = true; phase = "Armed"
    }
    func hold(account: String, action: String) async {
        guard Self.enabled, armed else { return }
        armed = false; self.account = account; self.action = action
        await withCheckedContinuation { continuation in
            self.continuation = continuation; phase = "Held"
        }
        phase = "Resumed"
    }
    func release() {
        guard Self.enabled, let continuation else { return }
        self.continuation = nil; phase = "Released"; continuation.resume()
    }
    func finished(account: String) {
        guard Self.enabled, phase == "Resumed" else { return }
        receiver = account; phase = "Handled"
    }
}

#endif
