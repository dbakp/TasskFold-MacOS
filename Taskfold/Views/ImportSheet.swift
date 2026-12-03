import SwiftUI
import UniformTypeIdentifiers
import AppKit

// Phase 11.9, "Switch in one minute": one sheet for four sources. Todoist keeps its account-based flow; Things,
// TickTick and Reminders are read on this Mac, previewed, and written as one undo group. Nothing leaves the Mac for those
// three. Spec: design-review/phase-11/designer-review.md section 4, mockup frame "mac-import".

enum ImportChoice: String, CaseIterable, Identifiable {
    case todoist, things, ticktick, reminders
    var id: String { rawValue }
    var title: String {
        switch self { case .todoist: "Todoist"; case .things: "Things"; case .ticktick: "TickTick"; case .reminders: "Reminders" }
    }
    var help: String {
        switch self {
        case .todoist: "Signed in, via API token"
        case .things: "Read from Things on this Mac"
        case .ticktick: "Choose its backup (.csv)"
        case .reminders: "Lists on this Mac"
        }
    }
    var source: ImportSource? {
        switch self { case .todoist: nil; case .things: .things; case .ticktick: .ticktick; case .reminders: .reminders }
    }
}

struct ImportReceipt: Equatable {
    var tasks: Int
    var subtasks = 0
    var projects: Int
    var source: ImportSource
    var markedDone = 0
}

@MainActor @Observable
final class ImportModel {
    enum Phase: Equatable {
        case idle, reading
        case problem(ImportProblem)
        case ready
        case preparing(String)
        case done(ImportReceipt)
    }

    var choice: ImportChoice?
    var phase = Phase.idle
    var preview: ImportPreview?
    var addLabel = true
    var includeLogbook = false
    var markRemindersDone = false
    var lists: [RemindersListValue] = []
    var selectedLists = Set<String>()
    var message: String?
    var tickTickName: String?

    private var plan: ImportPlan?
    private var remindersSnapshot: RemindersSnapshot?
    private var thingsSnapshot: ThingsSnapshot?
    private var tickTickText: String?
    private var undoEntry: UUID?
    private var work: Task<Void, Never>?
    private let remindersReader = ImportReaders.reminders
    private let thingsReader = ImportReaders.things
    private let tickTickReader = ImportReaders.tickTick

    // MARK: Choosing a source

    func select(_ next: ImportChoice, store: Store) {
        guard next != choice else { return }
        work?.cancel()
        choice = next; phase = .idle; preview = nil; plan = nil; message = nil
        remindersSnapshot = nil; thingsSnapshot = nil; tickTickText = nil; tickTickName = nil
        addLabel = true; includeLogbook = false; markRemindersDone = false; lists = []; selectedLists = []
        switch next {
        case .todoist: break
        case .things: loadThings(store: store)
        case .reminders: loadReminders(store: store, ask: false)
        case .ticktick: if ImportReaders.tickTickFromFixture { loadTickTick(url: nil, store: store) }
        }
    }

    func loadThings(store: Store) {
        phase = .reading; preview = nil
        let reader = thingsReader, logbook = includeLogbook
        work?.cancel()
        work = Task { [weak self] in
            do {
                let snapshot = try await reader.read(includeLogbook: logbook, logbookDays: 30)
                guard !Task.isCancelled, let self, self.choice == .things else { return }
                self.thingsSnapshot = snapshot; self.rebuild(store: store)
            } catch { self?.fail(error) }
        }
    }

    func loadReminders(store: Store, ask: Bool) {
        let reader = remindersReader
        work?.cancel()
        switch reader.access() {
        case .notDetermined where !ask: phase = .problem(.remindersNotAllowed(canAsk: true)); return
        case .denied: phase = .problem(.remindersNotAllowed(canAsk: false)); return
        default: break
        }
        phase = .reading
        work = Task { [weak self] in
            if ask, reader.access() == .notDetermined { _ = await reader.requestAccess() }
            do {
                let snapshot = try await reader.read()
                guard !Task.isCancelled, let self, self.choice == .reminders else { return }
                self.remindersSnapshot = snapshot
                self.lists = snapshot.lists
                self.selectedLists = Set(snapshot.lists.map(\.id))
                self.rebuild(store: store)
            } catch { self?.fail(error) }
        }
    }

    func loadTickTick(url: URL?, store: Store) {
        do {
            tickTickText = try tickTickReader.text(at: url)
            tickTickName = url?.lastPathComponent ?? "taskfold-demo-backup.csv"
            rebuild(store: store)
        } catch { fail(error) }
    }

    func allowReminders(store: Store) {
        if case .problem(.remindersNotAllowed(canAsk: true)) = phase { loadReminders(store: store, ask: true) }
        else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") { NSWorkspace.shared.open(url) }
    }

    private func fail(_ error: Error) {
        if let known = error as? ImportProblemError { phase = .problem(known.problem) }
        else { phase = .problem(.unavailable(error.localizedDescription)) }
        preview = nil; plan = nil
    }

    // MARK: Plan and preview

    func existing(_ store: Store) -> ImportWriter.Existing {
        ImportWriter.Existing(projects: store.rows("projects"), sections: store.rows("sections"), labels: store.rows("labels"), tasks: store.rows("tasks"), viewOrders: store.rows("view_orders"))
    }

    func rebuild(store: Store) {
        guard let choice, let source = choice.source else { return }
        var built: ImportPlan?
        switch source {
        case .things:
            guard let snapshot = thingsSnapshot else { return }
            var options = ThingsImport.Options(today: Dates.day(Date()))
            options.sourceLabel = addLabel ? ImportSource.things.sourceLabel : nil
            options.includeLogbook = includeLogbook
            built = ThingsImport.plan(areas: snapshot.areas, projects: snapshot.projects, todos: snapshot.todos, options: options)
        case .reminders:
            guard let snapshot = remindersSnapshot else { return }
            var options = RemindersImport.Options()
            options.sourceLabel = addLabel ? ImportSource.reminders.sourceLabel : nil
            built = RemindersImport.plan(lists: snapshot.lists.filter { selectedLists.contains($0.id) }, reminders: snapshot.reminders.filter { selectedLists.contains($0.listID) }, options: options)
        case .ticktick:
            guard let text = tickTickText else { return }
            var options = TickTickImport.Options()
            options.sourceLabel = addLabel ? ImportSource.ticktick.sourceLabel : nil
            do { built = try TickTickImport.plan(csv: text, options: options) }
            catch let error as TickTickBackupError { phase = .problem(.notATickTickBackup(line: error.line, detail: error.message)); preview = nil; plan = nil; return }
            catch { phase = .problem(.unreadableFile); return }
        }
        guard let built else { return }
        plan = built
        preview = built.preview(alreadyImported: ImportWriter.alreadyImported(built, existing: existing(store)))
        phase = .ready
    }

    func toggle(list id: String, store: Store) {
        if selectedLists.contains(id) { selectedLists.remove(id) } else { selectedLists.insert(id) }
        rebuild(store: store)
    }

    // MARK: Import and Undo

    func runImport(store: Store, workspace: Workspace) {
        guard let plan, let preview, preview.canImport, let source = choice?.source else { return }
        phase = .preparing(ImportWording.items(tasks: preview.counts.tasks, subtasks: preview.counts.subtasks))
        let existing = existing(store), account = store.userID, today = Dates.day(Date())
        let freshIDs = plan.removingImported(ImportWriter.alreadyImported(plan, existing: existing)).tasks.map(\.key.id)
        let markDone = markRemindersDone && source == .reminders
        let reader = remindersReader
        work?.cancel()
        work = Task { [weak self] in
            // The write is prepared off the main thread and stays cancellable until the commit below.
            let write = await Task.detached(priority: .userInitiated) { ImportWriter.write(plan, account: account, existing: existing, today: today) }.value
            guard !Task.isCancelled, let self else { return }
            var committed = false
            let before = store.undoStack.last?.id
            workspace.run("Import from \(source.title)") { committed = store.commit(write.mutations) }
            guard committed, store.undoStack.last?.id != before else {
                self.phase = .problem(.unavailable(store.error ?? "The import couldn’t be saved. Nothing was added.")); return
            }
            self.undoEntry = store.undoStack.last?.id
            var receipt = ImportReceipt(tasks: write.tasksAdded, subtasks: write.subtasksAdded, projects: write.projectsAdded, source: source)
            if markDone, !freshIDs.isEmpty {
                do { try await reader.markDone(ids: freshIDs); receipt.markedDone = freshIDs.count }
                catch { self.message = "The tasks were imported, but the reminders couldn’t be marked done." }
            }
            self.phase = .done(receipt)
        }
    }

    func cancelPreparing() {
        work?.cancel()
        if case .preparing = phase { phase = .ready }
    }

    func undo(store: Store, workspace: Workspace) {
        guard let entry = undoEntry, store.undoStack.last?.id == entry else {
            message = "Something changed since the import. Use Edit ▸ Undo to step back."; return
        }
        if let manager = workspace.undoManager, manager.canUndo { manager.undo() } else { store.undo() }
        guard store.undoStack.last?.id != entry else { message = "The import couldn’t be undone."; return }
        undoEntry = nil
        message = "Import undone. Nothing from it is left."
        rebuild(store: store)
    }
}

// MARK: - The sheet

struct ImportSheet: View {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @State private var model = ImportModel()
    @State private var choosingFile = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Bring your tasks").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader).accessibilityIdentifier("importSheetTitle")
                Text("Pick where they live now. Nothing changes there, and nothing is added here until you press Import.")
                    .font(.system(size: 13)).foregroundStyle(DS.Palette.textSecondary).padding(.top, 2)
                HStack(alignment: .top, spacing: 8) {
                    ForEach(ImportChoice.allCases) { choice in card(choice) }
                }.padding(.top, 14)
            }
            .padding(.horizontal, 24).padding(.top, 20)
            ScrollView {
                content.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.vertical, 14)
            }.accessibilityIdentifier("importContent")
            footer
        }
        .frame(width: 720, height: 680)
        .background(DS.Palette.surface)
        .tint(DS.Palette.accentFill)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.commaSeparatedText, .plainText, .data], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { model.loadTickTick(url: url, store: store) }
        }
        .onChange(of: store.workspaceGeneration) { _, _ in dismiss() }
        #if DEBUG
        .overlay(alignment: .topLeading) {
            // Tests read the real number of task rows to prove an import, its Undo and a re-import.
            Text("tasks").frame(width: 1, height: 1).opacity(0.01).accessibilityValue("\(store.rows("tasks").count)").accessibilityIdentifier("importStoreTaskCount")
        }
        #endif
        .onAppear {
            #if DEBUG
            // `--import-fixture=things|ticktick|reminders` opens the sheet on that source with its demo data.
            if let name = ImportReaders.fixture, let choice = ImportChoice(rawValue: name) { model.select(choice, store: store) }
            #endif
        }
    }

    // MARK: Cards

    private func card(_ choice: ImportChoice) -> some View {
        let selected = model.choice == choice
        return Button { model.select(choice, store: store) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(choice.title).font(.system(size: 13, weight: selected ? .semibold : .medium)).foregroundStyle(selected ? DS.Palette.accentFill : DS.Palette.textPrimary)
                Text(choice.help).font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary).lineLimit(2).multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading).padding(.horizontal, 12).padding(.vertical, 10)
            .background(selected ? DS.Palette.accentFill.opacity(0.10) : DS.Palette.surfaceSunken, in: RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).strokeBorder(selected ? DS.Palette.accentFill : .clear, lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore).accessibilityLabel(choice.title).accessibilityValue(choice.help)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("importSource-" + choice.rawValue)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch model.choice {
        case nil:
            Text("Choose a source above to see what would come across.").foregroundStyle(DS.Palette.textSecondary).accessibilityIdentifier("importChoose")
        case .todoist:
            Group {
                if (store.localMode || !store.signedIn) && !store.todoistImportFixture {
                    AccountRequiredView(title: "Bring your tasks to Taskfold", detail: "Sign in to preview and import your Todoist projects, sections, labels, tasks, subtasks, and comments.")
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else { TodoistImportView().frame(minHeight: 380) }
            }.accessibilityElement(children: .contain).accessibilityIdentifier("todoistImportSettings")
        default:
            switch model.phase {
            case .idle: idle
            case .reading: HStack(spacing: 8) { ProgressView().controlSize(.small); Text(model.choice == .things ? "Reading Things…" : "Reading…").foregroundStyle(DS.Palette.textSecondary) }.accessibilityIdentifier("importReading")
            case .problem(let problem): problemView(problem)
            case .ready, .preparing: previewView
            case .done(let receipt): doneView(receipt)
            }
        }
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("In TickTick: Settings ▸ Backup ▸ Generate backup. Then choose the file here.").foregroundStyle(DS.Palette.textSecondary).accessibilityIdentifier("importTickTickHint")
            Button("Choose Backup…") { choosingFile = true }.accessibilityIdentifier("importChooseFile")
        }
    }

    private func problemView(_ problem: ImportProblem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(DS.Palette.textSecondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(problem.title).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    if let detail = problem.detail { Text(detail).foregroundStyle(DS.Palette.textSecondary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("importProblemDetail") }
                }
            }
            .accessibilityElement(children: .contain).accessibilityIdentifier(problem.identifier)
            HStack(spacing: 8) {
                switch problem {
                case .remindersNotAllowed(let canAsk): Button(canAsk ? "Allow…" : "Open System Settings") { model.allowReminders(store: store) }.accessibilityIdentifier("importAllow")
                case .thingsNotAllowed:
                    Button("Open System Settings") { if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(url) } }.accessibilityIdentifier("importOpenSettings")
                    Button("Try Again") { model.loadThings(store: store) }.accessibilityIdentifier("importTryAgain")
                case .thingsNotRunning, .thingsNotInstalled: Button("Try Again") { model.loadThings(store: store) }.accessibilityIdentifier("importTryAgain")
                case .notATickTickBackup, .unreadableFile: Button("Choose Another File…") { choosingFile = true }.accessibilityIdentifier("importChooseFile")
                case .unavailable: EmptyView()
                }
            }
        }
    }

    private var previewView: some View {
        let preview = model.preview
        let from = (model.choice?.source ?? .things).title
        return VStack(alignment: .leading, spacing: 0) {
            if model.choice == .reminders { listPicker.padding(.bottom, 14) }
            if model.choice == .ticktick, let name = model.tickTickName {
                HStack(spacing: 8) {
                    Text(name).foregroundStyle(DS.Palette.textSecondary).lineLimit(1).accessibilityIdentifier("importFileName")
                    Spacer()
                    if !ImportReaders.tickTickFromFixture { Button("Choose Another…") { choosingFile = true }.controlSize(.small).accessibilityIdentifier("importChooseFile") }
                }.padding(.bottom, 10)
            }
            if let preview {
                summary(preview).accessibilityElement(children: .combine).accessibilityIdentifier("importSummary")
                table(preview, from: from).padding(.top, 10)
                if let line = preview.alreadyImportedLine {
                    Text(line).font(.system(size: 13, weight: .medium)).padding(.top, 10).accessibilityIdentifier("importAlready")
                }
                if !preview.warnings.isEmpty { warnings(preview).padding(.top, 14) }
                if !preview.notes.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(preview.notes.enumerated()), id: \.offset) { index, note in
                            Text(note).font(.system(size: 12)).foregroundStyle(DS.Palette.textSecondary).accessibilityIdentifier("importNote-\(index)")
                        }
                    }.padding(.top, 10)
                }
            }
            options.padding(.top, 14)
            if let message = model.message { Text(message).foregroundStyle(DS.Palette.textSecondary).padding(.top, 8).accessibilityIdentifier("importMessage") }
        }
    }

    private func summary(_ preview: ImportPreview) -> some View {
        let parts = preview.summary.components(separatedBy: " \u{00B7} ")
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(parts.first ?? "").font(.system(size: 15, weight: .semibold).monospacedDigit())
            if parts.count > 1 { Text("\u{00B7} " + parts.dropFirst().joined(separator: " \u{00B7} ")).foregroundStyle(DS.Palette.textSecondary) }
        }
    }

    private func table(_ preview: ImportPreview, from: String) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("In \(from)").frame(width: 200, alignment: .leading)
                Text("In Taskfold").frame(maxWidth: .infinity, alignment: .leading)
                Text("Count").frame(width: 60, alignment: .trailing)
            }
            .font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary).padding(.horizontal, 12).frame(minHeight: 28).background(DS.Palette.surfaceSunken)
            ForEach(Array(preview.rows.enumerated()), id: \.offset) { index, row in
                Divider()
                HStack(spacing: 0) {
                    Text(row.from).frame(width: 200, alignment: .leading).accessibilityIdentifier("importRowFrom-\(index)")
                    Text(row.to).foregroundStyle(DS.Palette.textSecondary).frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("importRowTo-\(index)")
                    Text("\(row.count)").monospacedDigit().frame(width: 60, alignment: .trailing).accessibilityIdentifier("importRowCount-\(index)")
                }
                .font(.system(size: 13)).padding(.horizontal, 12).frame(minHeight: 30)
            }
        }
        .background(DS.Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).strokeBorder(DS.Palette.separator, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
    }

    private func warnings(_ preview: ImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(DS.Palette.textSecondary).accessibilityHidden(true)
                Text("Needs a look \u{00B7} \(preview.needsALook)").font(.system(size: 13, weight: .semibold))
            }.accessibilityElement(children: .combine).accessibilityIdentifier("importNeedsALook")
            ForEach(Array(preview.warnings.prefix(8).enumerated()), id: \.offset) { index, warning in
                Text(warning.text).foregroundStyle(DS.Palette.textSecondary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("importWarning-\(index)")
            }
            if preview.warnings.count > 8 { Text("and \(preview.warnings.count - 8) more").foregroundStyle(DS.Palette.textSecondary) }
        }
    }

    private var listPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Lists to bring").font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.Palette.textSecondary)
            HStack(spacing: 16) {
                ForEach(model.lists, id: \.id) { list in
                    Toggle(list.title, isOn: Binding(get: { model.selectedLists.contains(list.id) }, set: { _ in model.toggle(list: list.id, store: store) }))
                        .toggleStyle(.checkbox).accessibilityIdentifier("importList-" + list.id)
                }
            }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 18) {
                if let source = model.choice?.source {
                    Toggle("Add the label “\(source.sourceLabel)”", isOn: Binding(get: { model.addLabel }, set: { model.addLabel = $0; model.rebuild(store: store) }))
                        .toggleStyle(.checkbox).accessibilityIdentifier("importOptionLabel")
                }
                if model.choice == .things {
                    Toggle("Bring the Logbook (last 30 days)", isOn: Binding(get: { model.includeLogbook }, set: { model.includeLogbook = $0; model.loadThings(store: store) }))
                        .toggleStyle(.checkbox).accessibilityIdentifier("importOptionLogbook")
                }
            }
            if model.choice == .reminders {
                HStack {
                    Toggle("Mark imported reminders done", isOn: Binding(get: { model.markRemindersDone }, set: { model.markRemindersDone = $0 }))
                        .toggleStyle(.checkbox).accessibilityIdentifier("importOptionMarkDone")
                }
            }
            if model.choice == .reminders {
                Text("Reminders are not changed unless you tick this. Undo doesn’t reopen them.").font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary)
            }
        }
    }

    private func doneView(_ receipt: ImportReceipt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.Palette.success).accessibilityHidden(true)
                Text("Added \(ImportWording.items(tasks: receipt.tasks, subtasks: receipt.subtasks))" + (receipt.projects > 0 ? " and \(receipt.projects) project\(receipt.projects == 1 ? "" : "s")" : "") + " from \(receipt.source.title).")
                    .font(.system(size: 15, weight: .semibold))
            }.accessibilityElement(children: .combine).accessibilityIdentifier("importDone")
            Text("It is one step: Undo, or ⌘Z in the task window, removes all of it. Importing the same \(receipt.source == .ticktick ? "file" : "list") again only adds what is new.").foregroundStyle(DS.Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            if receipt.markedDone > 0 { Text("\(receipt.markedDone) reminders were marked done in Reminders.").foregroundStyle(DS.Palette.textSecondary).accessibilityIdentifier("importMarkedDone") }
            if let message = model.message { Text(message).foregroundStyle(DS.Palette.textSecondary).accessibilityIdentifier("importMessage") }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            footerNote.font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary).accessibilityIdentifier("importFooterNote")
            Spacer(minLength: 8)
            switch model.phase {
            case .preparing(let count):
                ProgressView().controlSize(.small)
                Text("Adding \(count)…").foregroundStyle(DS.Palette.textSecondary).accessibilityIdentifier("importProgress")
                Button("Cancel") { model.cancelPreparing() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("importCancelWork")
            case .done:
                Button("Undo") { model.undo(store: store, workspace: workspace) }.accessibilityIdentifier("importUndo")
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).accessibilityIdentifier("importDoneButton")
            default:
                if model.choice == .todoist || model.choice == nil {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).accessibilityIdentifier("importClose")
                } else {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("importCancel")
                    Button(model.preview?.importTitle ?? "Import") { model.runImport(store: store, workspace: workspace) }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(!(model.phase == .ready && model.preview?.canImport == true)).accessibilityIdentifier("importButton")
                }
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 14)
        .background(DS.Palette.surface)
        .overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder private var footerNote: some View {
        switch model.phase {
        case .done: Text("Undo removes everything this import added.")
        default: if model.choice == .todoist || model.choice == nil { Text("") } else { Text("Import is one step: ⌘Z removes all of it.") }
        }
    }
}
