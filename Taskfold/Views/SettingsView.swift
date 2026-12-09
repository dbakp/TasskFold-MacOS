import SwiftUI
import UniformTypeIdentifiers
import AppKit
#if DEBUG
import UserNotifications
#endif

/// Preferences window (⌘,). Account, start view, appearance, reminders, data, and account-only tools.
struct SettingsView: View {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    /// One size for every tab, like System Settings. The window used to fit each tab's measured height and animate between
    /// heights, so its bottom edge moved on every switch, the first visit to a tab resized it again once the tab had been
    /// measured, and a tab whose content arrived late (Agents, Account) resized it a third time. Now a taller tab scrolls
    /// inside the pane and a shorter one leaves room below; the strip, the pane's top and the window never move.
    static let width: CGFloat = 620, paneHeight: CGFloat = 600
    /// Import and Invitations live in Account; the older deep links (`.imports`, `.invitations`) land there.
    private var visibleTab: SettingsTab { workspace.settingsTab.visible }
    private var pendingInvitations: Int {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--settings-badge-demo") { return 2 }
        #endif
        return store.rows("project_collaborators").filter { $0.string("status") == "pending" && ($0.string("user_id") == store.userID || $0.string("invited_email").lowercased() == store.email.lowercased()) }.count
    }
    private func pane<Content: View>(_ tab: SettingsTab, @ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            content().scrollDisabled(true)
                .frame(width: Self.width)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: Self.width, height: Self.paneHeight)
        .accessibilityIdentifier("settingsPane")
    }
    var body: some View {
        @Bindable var workspace = workspace
        VStack(spacing: 0) {
            AccountRemovalRecoveryBanner()
            // The switch itself is never animated: the new pane replaces the old one in place, with no cross-fade.
            SettingsTabStrip(selection: Binding(get: { visibleTab }, set: { tab in
                var instant = Transaction(); instant.disablesAnimations = true
                withTransaction(instant) { workspace.settingsTab = tab }
            }), badge: [.account: pendingInvitations])
            Group {
                switch visibleTab {
                case .general: pane(.general) { GeneralSettings() }
                case .reminders: pane(.reminders) { RemindersSettings() }
                case .appearance: pane(.appearance) { AppearanceSettings() }
                case .agents: pane(.agents) { AgentsSettings() }
                case .account, .imports, .invitations: pane(.account) { AccountSettings() }
                case .privacy: pane(.privacy) { PrivacySettings() }
                }
            }
            .frame(height: Self.paneHeight)
        }
        .background(SettingsWindowTitle(title: visibleTab.title))
        .frame(width: Self.width)
        // Settings follows the system accent, not the app's crimson; the accent picker's swatches keep their own fills.
        .tint(SystemAccent.color)
        #if DEBUG
        .task { await captureSettingsPane() }
        #endif
        .alert("Something needs attention", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}

/// Names the Settings window after the selected pane, centred in the title bar like the native toolbar-tab Settings window.
private struct SettingsWindowTitle: NSViewRepresentable {
    let title: String
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { view.window?.title = title }
    }
}

extension SettingsTab {
    static let toolbarTabs: [SettingsTab] = [.general, .reminders, .appearance, .agents, .account, .privacy]
    var title: String {
        switch self {
        case .general: "General"
        case .reminders: "Reminders"
        case .appearance: "Appearance"
        case .agents: "Agents"
        case .account, .imports, .invitations: "Account"
        case .privacy: "Privacy"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .reminders: "bell"
        case .appearance: "paintpalette"
        case .agents: "powerplug"
        case .account, .imports, .invitations: "person.crop.circle"
        case .privacy: "hand.raised"
        }
    }
}

/// The Settings tabs, drawn like the native Settings toolbar (icon over label, rounded highlight on the selected tab) but tinted
/// with the system accent. AppKit paints a real toolbar's selection with `NSColor.controlAccentColor`, which is the app's crimson here.
struct SettingsTabStrip: View {
    @Binding var selection: SettingsTab
    var badge: [SettingsTab: Int] = [:]
    var body: some View {
        HStack(spacing: 6) {
            ForEach(SettingsTab.toolbarTabs, id: \.self) { tab in
                let selected = tab == selection
                Button { selection = tab } label: {
                    VStack(spacing: 2) {
                        Image(systemName: tab.symbol).font(.system(size: 20, weight: .regular)).frame(height: 24)
                            .overlay(alignment: .topTrailing) {
                                if let count = badge[tab], count > 0 {
                                    Text("\(count)").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                                        .padding(.horizontal, 5).frame(minWidth: 16, minHeight: 16)
                                        .background(Color.red, in: Capsule()).offset(x: 10, y: -4)
                                }
                            }
                        Text(tab.title).font(.system(size: 12))
                    }
                    .foregroundStyle(selected ? SystemAccent.color : Color.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .frame(minWidth: 62)
                    .background { if selected { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(SystemAccent.color.opacity(0.14)) } }
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityValue(badge[tab].map { $0 > 0 ? "\($0) pending" : "" } ?? "")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("settingsTab-\(tab.rawValue)")
            }
        }
        .frame(maxWidth: .infinity).padding(.top, 6).padding(.bottom, 8)
    }
}

/// The accent the user chose in System Settings. `NSColor.controlAccentColor` answers with the app's own crimson (the asset
/// catalog sets one), so read the global preference instead: absent is Multicolor (blue), the rest are the fixed system colours.
enum SystemAccent {
    static var color: Color {
        let value = UserDefaults(suiteName: ".GlobalPreferences")?.object(forKey: "AppleAccentColor") as? Int
        switch value {
        case -1: return Color(nsColor: .systemGray)
        case 0: return Color(nsColor: .systemRed)
        case 1: return Color(nsColor: .systemOrange)
        case 2: return Color(nsColor: .systemYellow)
        case 3: return Color(nsColor: .systemGreen)
        case 5: return Color(nsColor: .systemPurple)
        case 6: return Color(nsColor: .systemPink)
        default: return Color(nsColor: .systemBlue)
        }
    }
}

#if DEBUG
extension SettingsView {
    /// `--open-settings=<tab> --capture-settings=general|reminders|appearance|account|privacy|import|invitations[:name.png]`: hosts that pane alone, offscreen,
    /// and writes a PNG to the temp directory (the Settings window itself cannot be captured).
    @MainActor fileprivate func captureSettingsPane() async {
        guard let spec = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--capture-settings=") }).map({ String($0.dropFirst(19)) }) else { return }
        let parts = spec.split(separator: ":").map(String.init)
        let pane: AnyView
        switch parts[0] {
        case "reminders": pane = AnyView(RemindersSettings())
        case "appearance": pane = AnyView(AppearanceSettings())
        case "agents": pane = AnyView(AgentsSettings())
        case "account": pane = AnyView(AccountSettings())
        case "privacy": pane = AnyView(PrivacySettings())
        case "import": pane = AnyView(ImportSettings())
        case "invitations": pane = AnyView(AccountToolsSettings())
        default: pane = AnyView(GeneralSettings())
        }
        try? await Task.sleep(for: .seconds(2))
        let size = NSSize(width: 620, height: 520)
        let host = NSHostingView(rootView: pane.environment(store).environment(workspace).environment(\.controlActiveState, .key).frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(origin: .zero, size: size)
        let panel = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.appearance = NSApp.appearance; panel.contentView = host; panel.orderBack(nil)
        try? await Task.sleep(for: .seconds(1.5))
        let name = parts.count > 1 ? parts[1] : "settings-\(parts[0]).png"
        if let png = DebugCapture.upright(host) { try? png.write(to: FileManager.default.temporaryDirectory.appending(path: name)) }
    }
}
#endif

struct GeneralSettings: View {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    @AppStorage("defaultView") private var defaultView = "today"
    @AppStorage(CompletionSound.defaultsKey) private var playCompletionSound = true
    var body: some View {
        Form {
            Picker("Start view", selection: $defaultView) {
                ForEach([TaskScope.today, .inbox, .upcoming, .all, .completed], id: \.self) { Text($0.title).tag($0.preferenceKey) }
                Text("Calendar").tag("calendar")
                if !store.projects.isEmpty { Divider(); ForEach(store.projects) { Text($0.name).tag(TaskScope.project($0.id).preferenceKey) } }
                if !store.labels.isEmpty { Divider(); ForEach(store.labels) { Text($0.name).tag(TaskScope.label($0.id).preferenceKey) } }
            }
            Toggle("Play sound on completion", isOn: $playCompletionSound).accessibilityIdentifier("playCompletionSound")
            GlobalQuickAddSettings()
            if store.signedIn {
                Section("Date words") { DatePhrasePreferencesView() }
            } else {
                Text("Open a workspace to change date preferences.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            MacSwipeSettings()
            Section {
                Button("Show Starter Project") { workspace.openStarterProject(); NSApp.windows.first { $0.identifier?.rawValue.contains("Taskfold") == true || $0.title == workspace.navigationTitle }?.makeKeyAndOrderFront(nil) }
                    .disabled(!store.signedIn)
            }
        }
        .formStyle(.grouped)
    }
}

/// Everything about reminders in one place: the master switch, automatic reminders, snooze, place and remote reminders.
struct RemindersSettings: View {
    @Environment(Store.self) private var store
    var body: some View {
        Form {
            Toggle("Task reminders", isOn: Binding(get: { store.remindersEnabled }, set: { enabled in if enabled { Task { await store.enableNotifications() } } else { store.disableNotifications() } }))
                .disabled(!store.signedIn || store.requestingNotifications || store.requestingFocusAlerts)
            if store.requestingNotifications {
                ProgressView("Requesting permission…")
                    .accessibilityIdentifier("taskReminderPermissionProgress")
            }
            Text(store.reminderStatus).font(.caption).foregroundStyle(.secondary)
            ReminderSystemSettingsButton()
            #if DEBUG
            MacNotificationInspectionView()
            #endif
            if store.signedIn {
                Section("Automatic reminders") { ReminderAutomaticPreferencesView() }
                Section("Snooze") { ReminderSnoozePreferencesView() }
                Section("Place reminders") {
                    Label("Places live on your iPhone", systemImage: "mappin.and.ellipse")
                    Text("Type “at Home” in Quick Add; your iPhone reminds you at its place with that name.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Section("Remote reminders") { RemoteReminderRegistrationView() }
            } else {
                Text("Open a workspace to change reminder preferences.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

#if DEBUG
/// Read-only system evidence, available only in the independently isolated notification app.
/// No launch flag is required: a real notification cold launch must retain normal app behavior.
private struct MacNotificationInspectionView: View {
    @Environment(Store.self) private var store
    @State private var report = "Not inspected"
    @State private var inspecting = false
    private var enabled: Bool {
        Bundle.main.bundleIdentifier == "com.dbakp.taskfold.mac.p0notificationtests"
    }
    var body: some View {
        if enabled {
            Section("Isolated notification inspection") {
                Button(inspecting ? "Inspecting…" : "Inspect system alerts") {
                    Task { await inspect() }
                }
                .disabled(inspecting)
                .accessibilityIdentifier("inspectSystemReminders")
                Text(report)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("systemReminderInspection")
                    .accessibilityValue(report)
                if MacNotificationResponseHoldFixture.enabled {
                    let fixture = MacNotificationResponseHoldFixture.shared
                    Button("Hold next response") { fixture.arm() }
                        .accessibilityIdentifier("holdNotificationCallback")
                    Button("Release held response") { fixture.release() }
                        .accessibilityIdentifier("releaseNotificationCallback")
                    Text(fixture.status).font(.caption.monospaced())
                        .accessibilityIdentifier("notificationCallbackPhase")
                        .accessibilityValue(fixture.status)
                }
            }
            .onChange(of: store.workspaceGeneration) { _, _ in report = "Workspace changed; inspect again" }
        }
    }
    @MainActor private func inspect() async {
        guard enabled, !inspecting else { return }
        inspecting = true
        defer { inspecting = false }
        let account = store.userID, generation = store.workspaceGeneration
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        let categories = await center.notificationCategories()
        guard enabled, account == store.userID, generation == store.workspaceGeneration else { return }
        func request(_ value: UNNotificationRequest) -> [String: Any] {
            var row: [String: Any] = ["id": value.identifier, "category": value.content.categoryIdentifier]
            for key in ["accountID", "taskID", "specID", "signature", "originalAt", "fireAt", "snoozed"] {
                row[key] = value.content.userInfo[key]
            }
            let date = (value.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() ??
                (value.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate()
            if let date { row["triggerAt"] = date.timeIntervalSince1970 }
            return row
        }
        let payload: [String: Any] = [
            "observedAt": Date().timeIntervalSince1970,
            "accountID": account,
            "processID": ProcessInfo.processInfo.processIdentifier,
            "pending": pending.sorted { $0.identifier < $1.identifier }.map(request),
            "delivered": delivered.sorted { $0.request.identifier < $1.request.identifier }.map { request($0.request) },
            "actions": categories.first { $0.identifier == ReminderCategory.identifier }?.actions.map {
                ["id": $0.identifier, "title": $0.title]
            } ?? []
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let value = String(data: data, encoding: .utf8) else { return }
        report = value
    }
}
#endif

struct AccountSettings: View {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    @State private var profileDraft = ProfileNameDraft()
    @State private var confirmSignOut = false
    @State private var importingAvatar = false
    @State private var uploading = false
    @State private var avatarWorkspace: WorkspaceBinding?
    @State private var avatarUploadID = UUID()
    @State private var emailCapture = false
    @State private var webhookAccess = false
    @State private var automationAccess = false
    @State private var teamsPresented = false
    @State private var changingEmail = false
    @State private var changingPassword = false
    @State private var deletingAccount = false
    @State private var deletionWorkspace: WorkspaceBinding?
    @State private var resetMessage: String?
    @State private var sendingReset = false
    @State private var importingTodoist = false
    @State private var invitationsPresented = false
    private var pendingInvitations: Int {
        store.rows("project_collaborators").filter { $0.string("status") == "pending" && ($0.string("user_id") == store.userID || $0.string("invited_email").lowercased() == store.email.lowercased()) }.count
    }
    var body: some View {
        Form {
            Section {
                if store.localMode || !store.signedIn {
                    // One row, with the buttons beside it; the section carries no "Account" header over an "Account" row.
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) { Text("Not signed in"); Text("Tasks are saved only on this Mac").font(.caption).foregroundStyle(.secondary) }
                        Spacer(minLength: 8)
                        Button("Create Account…") { requestSignIn() }.accessibilityIdentifier("accountCreate")
                        Button("Sign In…") { requestSignIn() }.buttonStyle(.borderedProminent).accessibilityIdentifier("accountSignIn")
                    }
                } else { LabeledContent("Signed in as", value: store.email) }
                if store.signedIn && !store.localMode {
                    HStack(spacing: 14) {
                        PersonAvatar(person: store.accountIdentity, size: 48)
                        Button(uploading ? "Uploading…" : "Change Photo…") { avatarWorkspace = WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration); importingAvatar = true }.disabled(uploading)
                        if !store.profile.string("avatar_url").isEmpty { Button("Remove Photo") { var profile = store.profile; profile["avatar_url"] = .null; store.save("profiles", profile) } }
                    }
                    TextField("Display name", text: $profileDraft.text).onSubmit(saveProfile)
                    Button("Save Profile", action: saveProfile)
                }
            }
            if (store.signedIn && !store.localMode) || workspace.previewsAccount {
                Section {
                    Button("Change Email…") { changingEmail = true }.accessibilityIdentifier("changeEmail")
                    Button("Change Password…") { changingPassword = true }.accessibilityIdentifier("changePassword")
                    Button(sendingReset ? "Sending…" : "Send Password Reset Email") { sendReset() }.disabled(sendingReset).accessibilityIdentifier("sendPasswordReset")
                    if let resetMessage { Text(resetMessage).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    Button("Delete Account…", role: .destructive) { deletionWorkspace = WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration); deletingAccount = true }.disabled(store.accountRemovalBusy || store.accountRemovalBlocked).accessibilityIdentifier("deleteAccount")
                } header: { Text("Security") } footer: {
                    if workspace.previewsAccount { Text("Preview: these actions need a signed-in account.").font(.caption).foregroundStyle(.secondary) }
                }
            }
            Section("Import") {
                // Things, TickTick and Reminders need no account; Todoist asks for one inside the sheet.
                Button("Import…", systemImage: "square.and.arrow.down") { importingTodoist = true }.accessibilityIdentifier("todoistImportRow")
            }
            if store.signedIn && !store.localMode {
                Section("Invitations") {
                    Button { invitationsPresented = true } label: {
                        HStack {
                            Label("Project invitations…", systemImage: "person.2")
                            Spacer()
                            if pendingInvitations > 0 { Text("\(pendingInvitations) pending").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 2).background(.quaternary, in: Capsule()) }
                        }
                    }.accessibilityIdentifier("projectInvitations")
                }
            }
            if EmailCaptureAvailability.enabled && store.signedIn && !store.localMode {
                Section("Email capture") { Button("Email to Taskfold…", systemImage: "envelope") { emailCapture = true }.accessibilityIdentifier("emailCapture") }
            }
            if WebhookAccessAvailability.enabled && store.signedIn && !store.localMode {
                Section("Task connections") { Button("Task connections…", systemImage: "arrow.triangle.branch") { webhookAccess = true }.accessibilityIdentifier("webhookAccess") }
            }
            SavedProjectTransferLink()
            SavedTeamTemplateRequestLink()
            SavedTeamWorkflowRequestLink()
            if TeamOrganizationAvailability.enabled && store.signedIn && !store.localMode {
                Section("Teams") { Button("Your teams…", systemImage: "person.3") { teamsPresented = true } }
            }
            if AutomationAccessAvailability.enabled && store.signedIn && !store.localMode {
                Section("Connected tools") {
                    Button("Automation access…", systemImage: "key.horizontal") { automationAccess = true }.accessibilityIdentifier("automationAccess")
                }
            }
            Section("Data") {
                LabeledContent("Storage", value: !store.signedIn ? "No workspace open" : store.localMode ? "This Mac" : "Synced account and this Mac")
                if store.signedIn && !store.localMode {
                    LabeledContent("Pending changes", value: "\(store.pendingCount)")
                    if let date = store.lastSync { LabeledContent("Last sync", value: date.formatted(date: .abbreviated, time: .shortened)) }
                    Button(store.syncing ? "Syncing…" : "Sync Now") { Task { await store.sync() } }.disabled(store.syncing)
                    if let notice = store.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
                }
            }
            BackupTools()
            if store.signedIn {
                Section {
                    Button(store.localMode ? "Close Local Workspace…" : "Sign Out…", role: store.localMode ? nil : .destructive) { confirmSignOut = true }
                }
            }
        }
        .modifier(BackupPresentation())
        .formStyle(.grouped)
        .onAppear { refreshProfileDraft() }
        .onChange(of: store.workspaceGeneration) { _, _ in refreshProfileDraft(); avatarWorkspace = nil; avatarUploadID = UUID(); uploading = false; importingAvatar = false }
        .onChange(of: store.accountName) { _, _ in refreshProfileDraft() }
        .task(id: workspace.settingsTab) {
            // Older deep links (Account menu, File ▸ Import, invitation routes) land on Account and open the matching sheet.
            switch workspace.settingsTab {
            case .imports: workspace.settingsTab = .account; importingTodoist = true
            case .invitations: workspace.settingsTab = .account; invitationsPresented = true
            default:
                #if DEBUG
                // `--open-import` opens the import sheet for captures and UI tests.
                if ProcessInfo.processInfo.arguments.contains("--open-import") { try? await Task.sleep(for: .milliseconds(400)); importingTodoist = true }
                #endif
            }
        }
        .sheet(isPresented: $importingTodoist) { ImportSettings() }
        .sheet(isPresented: $invitationsPresented) { AccountToolsSettings() }
        .sheet(isPresented: $emailCapture) { NavigationStack { EmailCaptureView() } }
        .sheet(isPresented: $webhookAccess) { NavigationStack { WebhookAccessView() } }
        .sheet(isPresented: $teamsPresented) { NavigationStack { TeamOrganizationView() } }
        .sheet(isPresented: $automationAccess) { NavigationStack { AutomationAccessView() } }
        .sheet(isPresented: $changingEmail) { ChangeEmailSheet() }
        .sheet(isPresented: $changingPassword) { ChangePasswordSheet() }
        .sheet(isPresented: $deletingAccount) { if let request = deletionWorkspace { DeleteAccountSheet(workspace: request) } }
        .fileImporter(isPresented: $importingAvatar, allowedContentTypes: [.image]) { result in
            guard let owner = avatarWorkspace, store.signedIn, !store.localMode, owner.matches(account: store.userID, generation: store.workspaceGeneration) else { return }
            let operation = UUID(); avatarUploadID = operation
            uploading = true
            Task {
                defer { if avatarUploadID == operation { uploading = false } }
                do {
                    let url = try result.get(); let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
                    guard let image = NSImage(contentsOf: url) else { throw AppFailure(message: "Could not read this photo.") }
                    let side = min(image.size.width, image.size.height)
                    let rendered = NSImage(size: NSSize(width: 512, height: 512), flipped: false) { rect in
                        let scale = 512 / side
                        image.draw(in: NSRect(x: (512 - image.size.width * scale) / 2, y: (512 - image.size.height * scale) / 2, width: image.size.width * scale, height: image.size.height * scale))
                        return true
                    }
                    guard let tiff = rendered.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { throw AppFailure(message: "Could not prepare this photo.") }
                    guard owner.matches(account: store.userID, generation: store.workspaceGeneration) else { return }
                    let avatarURL = try await store.backend.uploadAvatar(jpeg, expectedAccount: owner.account)
                    guard owner.matches(account: store.userID, generation: store.workspaceGeneration) else { return }
                    var profile = store.profile; profile["avatar_url"] = .string(avatarURL)
                    if profile.id.isEmpty { profile["id"] = .string(store.userID); profile["user_id"] = .string(store.userID) }
                    store.save("profiles", profile)
                } catch is CancellationError {
                    // Account changes discard this workspace-owned operation.
                } catch {
                    if owner.matches(account: store.userID, generation: store.workspaceGeneration) { store.error = error.localizedDescription }
                }
            }
        }
        .disabled(store.signingOut)
        .overlay {
            if store.signingOut {
                ProgressView("Signing out…").padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .confirmationDialog(store.localMode ? "Close this workspace?" : "Sign out?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button(store.localMode ? "Close" : "Sign Out", role: store.localMode ? nil : .destructive) { Task { await store.signOut() } }
        } message: { Text(store.localMode ? "Your tasks stay on this Mac. You can open them again from the sign-in screen." : "Saved tasks and pending changes stay on this Mac for your next sign-in.") }
    }
    private func sendReset() {
        sendingReset = true; resetMessage = nil
        Task {
            defer { sendingReset = false }
            do { try await store.backend.sendPasswordReset(email: store.email); resetMessage = "A reset link was sent to \(store.email)." }
            catch { resetMessage = error.localizedDescription }
        }
    }
    private func requestSignIn() { workspace.presentSignIn() }
    private func refreshProfileDraft() {
        profileDraft.refresh(account: store.userID, generation: store.workspaceGeneration, name: store.accountName)
    }
    private func saveProfile() {
        guard store.signedIn, !store.localMode, profileDraft.matches(account: store.userID, generation: store.workspaceGeneration) else {
            refreshProfileDraft()
            return
        }
        var profile = store.profile
        if profile.id.isEmpty { profile["id"] = .string(store.userID); profile["user_id"] = .string(store.userID) }
        profile["display_name"] = .string(profileDraft.text); profile["updated_at"] = .string(Dates.timestamp())
        store.save("profiles", profile)
    }
}

/// The invitations sheet opened from Account.
struct AccountToolsSettings: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            if store.localMode || !store.signedIn {
                AccountRequiredView(title: "Project invitations", detail: "Sign in to accept invitations and collaborate on projects.")
            } else { InvitationsView().padding() }
            Divider()
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }.padding(12)
        }.frame(width: 520, height: 420)
    }
}

/// The import sheet opened from Account ▸ Import… and File ▸ Import…: Todoist, Things, TickTick and Reminders.
struct ImportSettings: View {
    var body: some View { ImportSheet() }
}

struct AccountRequiredView: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    let title: String
    let detail: String
    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "person.crop.circle")
        } description: { Text(detail) } actions: {
            Button("Sign In…") { dismiss(); workspace.presentSignIn() }
                .buttonStyle(.borderedProminent)
        }
    }
}

/// Always-visible access to account and application tools, including in local mode. A dot on the avatar flags a sync
/// problem (and only a problem); the menu explains it.
struct AccountMenu: View {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    @Environment(\.openSettings) private var openSettings
    @State private var reauthenticate = false
    @State private var photoLoaded = false
    /// Compact shows the round avatar alone; otherwise the full row (avatar, name, email).
    var compact = false
    var body: some View {
        let issue = store.syncIssue
        let name = workspace.previewProfile?.name ?? store.accountName
        let email = workspace.previewProfile?.email ?? store.email
        Menu {
            if let issue {
                Button(issue.detail, systemImage: issue == .offline ? "wifi.slash" : "exclamationmark.circle") {}.disabled(true)
                if issue == .signInAgain { Button("Sign in again…", systemImage: "person.crop.circle.badge.exclamationmark") { reauthenticate = true } }
                if issue == .cantSync { Button("Try Again", systemImage: "arrow.clockwise") { Task { await store.sync() } } }
                Divider()
            }
            if store.localMode || !store.signedIn {
                Button("Sign In…", systemImage: "person.crop.circle") { workspace.presentSignIn() }
            }
            Button("Account…", systemImage: "person.crop.circle") { show(.account) }
            Button("Import…", systemImage: "square.and.arrow.down") { show(.imports) }
            Button("Invitations…", systemImage: "person.2") { show(.invitations) }
            Divider()
            Button("Settings…", systemImage: "gearshape") { show(.general) }
        } label: {
            if compact {
                PersonAvatar(person: store.accountIdentity, size: 22).accessibilityHidden(true)
                    .overlay(alignment: .topTrailing) { if issue != nil { SyncIssueDot().offset(x: 3, y: -3) } }
            } else {
                let preview = workspace.previewProfile
                let identity = preview.map { Record(["user_id": .string("preview"), "display_name": .string($0.name), "avatar_url": .string($0.photoURL)]) } ?? store.accountIdentity
                ProfileRow(person: identity, email: email, preloaded: preview?.photo, hasIssue: issue != nil, didLoad: { photoLoaded = $0 })
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore).accessibilityLabel(spokenLabel(name: name, email: email, issue: issue)) // one control with one spoken label, not one menu button per text line
            }
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize(horizontal: compact, vertical: false)
        .frame(maxWidth: compact ? nil : .infinity, alignment: .leading)
        .help(issue?.detail ?? name)
        .accessibilityIdentifier("accountMenu")
        .accessibilityLabel(spokenLabel(name: name, email: email, issue: issue))
        .accessibilityValue(photoLoaded || workspace.previewProfile?.photo != nil ? "Photo" : "Initials " + ProfileInitials.make(name: name, email: email))
        .background { SyncSignInButton(trigger: $reauthenticate).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true) }
    }
    private func show(_ tab: SettingsTab) { workspace.settingsTab = tab; openSettings() }
    private func spokenLabel(name: String, email: String, issue: SyncIssue?) -> String {
        var label = name
        if !email.isEmpty && email != name { label += ", " + email }
        label += ", Account"
        if let issue { label += ". " + issue.detail }
        return label
    }
}

/// The small badge that marks an account button when sync needs a word.
struct SyncIssueDot: View {
    var body: some View {
        Circle().fill(Color.orange).frame(width: 8, height: 8)
            .overlay(Circle().strokeBorder(DS.Palette.surface, lineWidth: 1.5)).accessibilityIdentifier("syncIssueDot")
    }
}

private struct AccountRemovalRecoveryRequestDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(_ request: AccountRemovalRecoveryRequest) throws { data = try request.encoded() }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, data.count <= AccountRemovalRecoveryFile.maximumBytes else { throw AccountRemovalRecoveryRequest.invalid }; self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct AccountRemovalRecoveryOptionsView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var scope: AccountRemovalRecoveryScope?
    @State private var requests: [AccountRemovalRecoveryRequest] = []
    @State private var selected: UUID?
    @State private var document: AccountRemovalRecoveryRequestDocument?
    @State private var exporting = false
    @State private var importing = false
    @State private var importFor: AccountRemovalRecoveryRequest?
    @State private var reviewed: AccountRemovalRecoveryFile?
    @State private var message: String?
    @State private var work: Task<Void, Never>?
    @State private var applying = false
    @State private var loading = true
    private var choice: AccountRemovalRecoveryRequest? { requests.first { $0.id == selected } }
    var body: some View {
        WorkflowShell(title: "Recover account removal") {
            Group {
                if applying {
                    ProgressView("Checking removal with the original server…").padding().accessibilityIdentifier("accountRecoveryChecking")
                } else if let scope, scope != store.accountRemovalRecoveryScope {
                    ContentUnavailableView("Workspace changed", systemImage: "person.crop.circle", description: Text("Reopen recovery options to continue. Your saved work has been kept."))
                } else {
                    Form {
                        Section {
                            Text("If signing in or retrying cannot finish an older removal, you can request a recovery file.")
                            Text("Your saved work stays on this device until the original server confirms removal.").foregroundStyle(.secondary)
                        }
                        if requests.count > 1 {
                            Picker("Saved removal", selection: $selected) {
                                ForEach(requests) { request in Text("Account ••••" + request.account.suffix(4)).tag(Optional(request.id)) }
                            }.disabled(work != nil || importing).onChange(of: selected) { _, _ in reviewed = nil; message = nil }
                        }
                        if let choice {
                            Section("Request help") {
                                LabeledContent("Original server", value: URL(string: choice.origin)?.host ?? choice.origin)
                                Button("Save recovery request…") {
                                    do { document = try AccountRemovalRecoveryRequestDocument(choice); exporting = true; message = nil }
                                    catch { message = error.localizedDescription }
                                }.accessibilityIdentifier("saveRemovalRecoveryRequest").disabled(work != nil)
                                Text("Send this request to your Taskfold administrator through your usual support channel. It contains no passwords or task content.").font(.footnote).foregroundStyle(.secondary)
                            }
                            Section("Use a recovery file") {
                                Button("Import recovery file…") { importFor = choice; importing = true; message = nil }.accessibilityIdentifier("importRemovalRecoveryFile").disabled(work != nil)
                                if let reviewed {
                                    Label("Recovery file matches this saved request", systemImage: "checkmark.shield").accessibilityIdentifier("removalRecoveryReviewed")
                                    Text("Taskfold will verify the file and check removal again with the original server before clearing this account’s remaining copies on this device.").font(.callout).foregroundStyle(.secondary)
                                    Button("Verify and finish", role: .destructive) { finish(reviewed) }.accessibilityIdentifier("verifyRemovalRecovery").disabled(work != nil)
                                }
                                if work != nil { ProgressView("Opening recovery file…") }
                            }
                        } else if loading { ProgressView("Loading saved requests…") }
                        else if scope != nil {
                            ContentUnavailableView("No saved removal to recover", systemImage: "checkmark.shield", description: Text("Retry may already have finished it. You can close this window."))
                        }
                        if let message { Text(message).foregroundStyle(.red).accessibilityIdentifier("removalRecoveryMessage") }
                    }.formStyle(.grouped)
                }
            }
        }
        .task {
            let captured = store.accountRemovalRecoveryScope; scope = captured
            defer { loading = false }
            do {
                let loaded = try await store.accountRemovalRecoveryRequests(scope: captured)
                guard !Task.isCancelled, captured == store.accountRemovalRecoveryScope else { return }
                requests = loaded; selected = loaded.first?.id
            } catch is CancellationError { }
            catch { message = error.localizedDescription }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "Taskfold recovery request") { result in
            if case .failure(let error) = result, (error as NSError).code != CocoaError.userCancelled.rawValue { message = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls): if let url = urls.first, let expected = importFor { read(url, expected: expected) }
            case .failure(let error): if (error as NSError).code != CocoaError.userCancelled.rawValue { message = error.localizedDescription }
            }
        }
        .onChange(of: store.accountRemovalRecoveryScope) { _, _ in
            if !applying { work?.cancel() }
            reviewed = nil; importFor = nil; document = nil; requests = []; importing = false; exporting = false
        }
        .onDisappear {
            // A full-screen system picker can cover this view without closing recovery.
            // Keep its exact request until the picker returns; scope changes still invalidate it.
            if !importing && !exporting { work?.cancel(); reviewed = nil; document = nil; importFor = nil }
        }
    }
    private func read(_ url: URL, expected: AccountRemovalRecoveryRequest) {
        guard let scope, scope == store.accountRemovalRecoveryScope, work == nil else { return }
        let operation = AccountRemovalRecoveryReadOperation()
        let worker = Task.detached(priority: .userInitiated) { try operation.read(url) }
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let data = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { operation.cancel(); worker.cancel() })
                try Task.checkCancellation()
                guard scope == store.accountRemovalRecoveryScope, expected.id == selected else { return }
                reviewed = try AccountRemovalRecoveryFile(data: data, expected: expected)
            } catch is CancellationError { }
            catch { if (error as NSError).code != CocoaError.userCancelled.rawValue { message = error.localizedDescription }; reviewed = nil }
        }
    }
    private func finish(_ file: AccountRemovalRecoveryFile) {
        guard let scope, scope == store.accountRemovalRecoveryScope, work == nil else { return }
        applying = true; message = nil
        work = Task { @MainActor in
            defer { applying = false; work = nil }
            do { try await store.applyAccountRemovalRecovery(file, scope: scope); dismiss() }
            catch is CancellationError { }
            catch { message = error.localizedDescription }
        }
    }
}
