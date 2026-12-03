import SwiftUI
import AppKit

/// Live voice capture on the Mac (Phase 11.12): "Talk it out". The microphone in Quick Add opens this sheet when the
/// title is empty. Speech is recognised on this Mac (`LiveSpeech.swift`), `LiveCapture` (Core) splits the timed
/// transcript into proposals, and every proposal goes through the ordinary Quick Add parser. Nothing is saved until
/// "Add N Tasks", and that is one undo group. Spec: design-review/phase-11/designer-review.md section 3.

struct LiveCaptureRequest: Identifiable {
    let id = UUID()
    let workspace: WorkspaceBinding
    let project: String
}

/// One card: a proposed task as text, its parse and where the recognised words sit.
struct LiveCard: Identifiable {
    var id: Int
    var text: String
    var parsed: BrainDump.Parsed
    var spans: [LiveCapture.Span]
    var dropped = false
    var isIncluded: Bool { !dropped && parsed.isValid }
}

/// What VoiceOver hears as a card forms: "Task 2 added to the list, Book the dentist, Monday 7 December".
enum LiveCaptureAnnouncement {
    static func text(position: Int, title: String, due: Date?, time: String?, locale: Locale = .current) -> String {
        var parts = ["Task \(position) added to the list", title]
        if let due {
            var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale).weekday(.wide).day().month(.wide)
            style.calendar = Calendar.current
            parts.append(due.formatted(style))
        }
        if let time, let clock = ClockFormat.string(clock: time) { parts.append(clock) }
        return parts.joined(separator: ", ")
    }
}

@MainActor @Observable final class LiveCaptureModel {
    enum Phase: Equatable { case starting, listening, stopping, review, blocked }
    enum Block: Equatable { case assets(String), denied, failed(String) }
    enum Tidy: Equatable { case idle, running, applied, unavailable, failed }

    private(set) var phase: Phase = .starting
    private(set) var block: Block?
    private(set) var capture: LiveCapture
    /// Final words so far, and the words still being recognised.
    private(set) var finalText = ""
    private(set) var volatileText = ""
    private(set) var levels: [Float] = []
    /// After stop the cards live here (the tidy-up may have merged or split them).
    private(set) var cards: [LiveCard] = []
    private(set) var tidy: Tidy = .idle
    private(set) var silenceHint = false
    private(set) var downloading = false
    private(set) var lastAnnouncement = ""
    private(set) var announcementCount = 0
    private(set) var canUndoTidy = false
    var editingID: Int?

    @ObservationIgnored private var before: [LiveCard]?
    @ObservationIgnored private var touched = false
    @ObservationIgnored private let service: any LiveSpeechService
    @ObservationIgnored private let parse: (String) -> BrainDump.Parsed
    @ObservationIgnored private let locale: Locale
    @ObservationIgnored private var lastActivity = Date()
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var tidyTask: Task<Void, Never>?
    @ObservationIgnored private var stopTimeout: Task<Void, Never>?
    @ObservationIgnored private var announced = Set<Int>()
    @ObservationIgnored private var lastAnnounced = Date.distantPast
    @ObservationIgnored private var nextCardID = 1000
    @ObservationIgnored private var closed = false
    @ObservationIgnored let hintAfter: TimeInterval
    @ObservationIgnored let autoStopAfter: TimeInterval

    static let waveformBars = 74
    static let announcementGap: TimeInterval = 1.2
    static let tidyDeadline: TimeInterval = 2

    init(account: String, project: String, context: QuickEntryContext, service: (any LiveSpeechService)? = nil, locale: Locale = .current,
         now: @escaping () -> Date = { Date() }) {
        self.service = service ?? LiveSpeechFactory.make(); self.locale = locale
        capture = LiveCapture(account: account, project: project, context: context, now: now)
        parse = { BrainDump.parse($0, account: account, project: project, context: context, now: now()) }
        var hint: TimeInterval = 8, stop: TimeInterval = 60
        #if DEBUG
        hint = FixtureLiveSpeech.argument("--live-capture-hint-after") ?? hint
        stop = FixtureLiveSpeech.argument("--live-capture-autostop-after") ?? stop
        #endif
        hintAfter = hint; autoStopAfter = stop
    }

    // MARK: Derived

    /// Cards on screen: the live proposals while listening, the reviewed cards after stop.
    var displayCards: [LiveCard] {
        phase == .review || phase == .blocked ? cards : capture.proposals.map(Self.card(from:))
    }
    var includedCount: Int { displayCards.filter(\.isIncluded).count }
    /// The open phrase as a preview card (60% opacity, shimmering): not a proposal until its phrase closes.
    var formingCard: LiveCard? {
        guard phase == .listening || phase == .stopping else { return nil }
        let text = LiveCapture.clean([capture.pending, capture.forming].filter { !$0.isEmpty }.joined(separator: " "))
        guard !text.isEmpty else { return nil }
        let spoken = LiveCapture.spokenTimes(text)
        let parsed = parse(spoken)
        return LiveCard(id: -1, text: spoken, parsed: parsed, spans: Self.spans(spoken, parsed))
    }
    var transcript: String { [finalText, volatileText].filter { !$0.isEmpty }.joined(separator: " ") }
    var summary: String { capture.summary }
    /// The note that explains a missing tidy-up pass.
    var tidyNote: String? {
        switch tidy {
        case .unavailable: "Split by pauses. Apple Intelligence is off, so there was no tidy-up pass. You can edit any line."
        case .failed: "Split by pauses. The on-device model couldn’t tidy this up, so there was no tidy-up pass. You can edit any line."
        default: nil
        }
    }
    var tidyUnavailableReason: String? {
        #if DEBUG
        if LiveSpeechFactory.fixtureName != nil { return ProcessInfo.processInfo.arguments.contains("--brain-dump-no-model") ? "Apple Intelligence is turned off for this test." : nil }
        #endif
        return BrainDumpEngine.unavailableReason
    }

    // MARK: Lifecycle

    func begin() {
        guard phase == .starting else { return }
        lastActivity = Date()
        #if DEBUG
        // `--live-capture-stop-after=<seconds>` presses stop by itself, for captures of the review.
        if let after = FixtureLiveSpeech.argument("--live-capture-stop-after") {
            Task { [weak self] in try? await Task.sleep(for: .seconds(after)); self?.stop() }
        }
        #endif
        Task { [weak self] in
            guard let self else { return }
            await service.start(locale: locale) { [weak self] event in self?.handle(event) }
        }
    }

    func stop() {
        guard phase == .listening else { return }
        phase = .stopping; silenceHint = false
        let service = service
        Task { await service.finish() }
        // A recogniser that never says it is done must not hold the sheet.
        stopTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.completeStop()
        }
    }

    func cancel() {
        closed = true
        ticker?.cancel(); tidyTask?.cancel(); stopTimeout?.cancel()
        service.cancel()
    }

    func downloadAssets() {
        guard case .assets = block, !downloading else { return }
        downloading = true
        let service = service
        Task { [weak self] in
            let installed = await service.downloadAssets()
            guard let self, !self.closed else { return }
            downloading = false
            if installed { block = nil; phase = .starting; begin() }
            else { block = .failed("The speech files couldn’t be downloaded. You can type instead.") }
        }
    }

    // MARK: Events

    private func handle(_ event: LiveSpeechEvent) {
        guard !closed else { return }
        switch event {
        case .listening:
            guard phase == .starting else { return }
            phase = .listening; lastActivity = Date(); startTicker()
        case .level(let level):
            guard phase == .listening || phase == .stopping else { return }
            levels.append(level)
            if levels.count > Self.waveformBars { levels.removeFirst(levels.count - Self.waveformBars) }
        case .update(let update):
            guard phase == .listening || phase == .stopping else { return }
            switch update {
            case .volatile(let text): volatileText = text
            case .final(let text, _, _):
                volatileText = ""
                finalText = finalText.isEmpty ? text : finalText + " " + text
            }
            if case .volatile(let text) = update, text.isEmpty { /* a cleared tail is not speech */ } else { lastActivity = Date(); silenceHint = false }
            capture.receive(update)
            announceNew()
        case .needsAssets(let language): phase = .blocked; block = .assets(language); ticker?.cancel()
        case .permissionDenied: phase = .blocked; block = .denied; ticker?.cancel()
        case .failed(let message):
            ticker?.cancel()
            if phase == .listening || phase == .stopping, !(capture.proposals.isEmpty && capture.pending.isEmpty && capture.forming.isEmpty) { completeStop() }
            else { phase = .blocked; block = .failed(message) }
        case .ended:
            if phase == .stopping { completeStop() }
        }
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                tick()
            }
        }
    }

    private func tick(now: Date = Date()) {
        guard phase == .listening else { return }
        let idle = now.timeIntervalSince(lastActivity)
        if idle >= autoStopAfter { stop(); return }
        silenceHint = idle >= hintAfter
        announceNew(now: now)
    }

    /// Finishing: the trailing phrase closes, the cards are fixed, and the tidy-up pass (when the model is there) runs.
    private func completeStop() {
        guard phase == .stopping || phase == .listening else { return }
        stopTimeout?.cancel(); ticker?.cancel()
        capture.finish()
        volatileText = ""
        cards = capture.proposals.map(Self.card(from:))
        silenceHint = false
        announceNew(now: .distantFuture)
        startTidy()
    }

    // MARK: Tidy-up

    private func startTidy() {
        let source = finalText
        guard !cards.isEmpty, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { phase = .review; tidy = .idle; return }
        if tidyUnavailableReason != nil { phase = .review; tidy = .unavailable; return }
        tidy = .running
        let fixture = LiveSpeechFactory.fixtureName != nil
        #if DEBUG
        let slow = ProcessInfo.processInfo.arguments.contains("--live-capture-tidy-slow")
        #endif
        let started = Date()
        // Within 2 s the cards appear once, already tidied. After 2 s they appear as they are and the result merges in
        // with "Undo tidy-up".
        let deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.tidyDeadline))
            guard !Task.isCancelled else { return }
            self?.showReviewWhileTidying()
        }
        tidyTask = Task { [weak self] in
            var phrases: [String]?
            do {
                if fixture {
                    #if DEBUG
                    if slow { try await Task.sleep(for: .seconds(Self.tidyDeadline + 1.5)) }
                    phrases = FixtureLiveSpeech.tidied
                    #endif
                } else {
                    phrases = try await BrainDumpEngine.generate(source)
                }
            } catch { phrases = nil }
            deadline.cancel()
            guard !Task.isCancelled, let self, !closed else { return }
            applyTidy(phrases, late: Date().timeIntervalSince(started) >= Self.tidyDeadline || phase == .review)
        }
        phase = .stopping
    }

    private func showReviewWhileTidying() {
        guard phase == .stopping else { return }
        phase = .review
    }

    private func applyTidy(_ phrases: [String]?, late: Bool) {
        guard let phrases else { tidy = .failed; phase = .review; return }
        let clean = BrainDump.sanitize(phrases).phrases
        guard !clean.isEmpty else { tidy = .failed; phase = .review; return }
        // Edits or drops made while the model ran are the person's: the result is not allowed to overwrite them.
        guard !touched else { tidy = .idle; phase = .review; return }
        if late { before = cards; canUndoTidy = true }
        cards = clean.map { newCard($0) }
        tidy = .applied
        phase = .review
        if late { AccessibilityNotification.Announcement("Tidied up. \(cards.count) tasks. Undo tidy-up is available.").post() }
    }

    func undoTidy() {
        guard canUndoTidy, let before else { return }
        cards = before; self.before = nil; canUndoTidy = false; tidy = .idle
    }

    // MARK: Editing

    func edit(_ id: Int, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if phase == .review || phase == .blocked {
            guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
            touched = true; canUndoTidy = false; before = nil
            cards[index].text = trimmed
            cards[index].parsed = parse(trimmed)
            cards[index].spans = Self.spans(trimmed, cards[index].parsed)
        } else {
            capture.edit(id, text: trimmed)
        }
    }
    func toggleDropped(_ id: Int) {
        if phase == .review || phase == .blocked {
            guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
            touched = true; canUndoTidy = false; before = nil
            cards[index].dropped.toggle()
        } else if let proposal = capture.proposals.first(where: { $0.id == id }) {
            if proposal.dropped { capture.restore(id) } else { capture.drop(id) }
        }
    }

    /// The cards to save: not dropped, with a title, parsed again so dates match the moment of saving.
    func committable() -> [(line: MultiLineCapture.Line, planning: PlanningSlot?)] {
        var result: [(line: MultiLineCapture.Line, planning: PlanningSlot?)] = []
        for card in displayCards where card.isIncluded {
            let item = parse(card.text)
            if item.isValid { result.append((line: MultiLineCapture.Line(number: result.count + 1, task: item.task, warnings: item.warnings), planning: item.planning)) }
        }
        return result
    }

    // MARK: Helpers

    private func newCard(_ text: String) -> LiveCard {
        nextCardID += 1
        let parsed = parse(text)
        return LiveCard(id: nextCardID, text: text, parsed: parsed, spans: Self.spans(text, parsed))
    }
    private static func card(from proposal: LiveCapture.Proposal) -> LiveCard {
        LiveCard(id: proposal.id, text: proposal.rawText, parsed: proposal.parsed, spans: proposal.spans, dropped: proposal.dropped)
    }
    /// Where each recognised token sits in the text (same rule as `LiveCapture.Proposal.spans`).
    static func spans(_ text: String, _ parsed: BrainDump.Parsed) -> [LiveCapture.Span] {
        var result: [LiveCapture.Span] = [], from = text.startIndex
        for token in parsed.tokens {
            guard let found = text.range(of: token.text, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex)
                    ?? text.range(of: token.text, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            result.append(LiveCapture.Span(group: token.group, label: token.label, range: found))
            if found.lowerBound >= from { from = found.upperBound }
        }
        return result.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// One announcement per card, at most one every 1.2 s.
    private func announceNew(now: Date = Date()) {
        guard phase == .listening || phase == .stopping || phase == .review else { return }
        let proposals = capture.proposals
        for (index, proposal) in proposals.enumerated() where !announced.contains(proposal.id) {
            guard now.timeIntervalSince(lastAnnounced) >= Self.announcementGap else { return }
            announced.insert(proposal.id); lastAnnounced = now == .distantFuture ? Date() : now
            let task = proposal.parsed.task
            let text = LiveCaptureAnnouncement.text(position: index + 1, title: task.title, due: task.due, time: task.string("due_time").isEmpty ? nil : task.string("due_time"))
            lastAnnouncement = text; announcementCount += 1
            AccessibilityNotification.Announcement(text).post()
            return
        }
    }
}

// MARK: - Sheet

struct LiveCaptureSheet: View {
    let request: LiveCaptureRequest
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: LiveCaptureModel?
    @State private var error: String?
    @State private var applied = false

    private var layout: Animation? { Motion.respecting(reduceMotion, Motion.layout) }

    var body: some View {
        Group {
            if let model { content(model) } else { Color.clear }
        }
        .frame(width: 520, height: 640)
        .background(Color(brand: Brand.ground))
        .onAppear {
            guard model == nil else { return }
            let made = LiveCaptureModel(account: store.userID, project: request.project, context: store.quickEntryContext(project: request.project))
            model = made
            made.begin()
        }
        .onChange(of: store.workspaceGeneration) { _, _ in model?.cancel(); dismiss() }
        .onDisappear { model?.cancel() }
        #if DEBUG
        .overlay(alignment: .topLeading) {
            if LiveSpeechFactory.fixtureName != nil, let model {
                Text("announcement").frame(width: 1, height: 1).opacity(0.01)
                    .accessibilityValue(model.lastAnnouncement).accessibilityIdentifier("liveAnnouncement")
            }
        }
        #endif
    }

    private func content(_ model: LiveCaptureModel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(model).padding(.horizontal, 24).padding(.top, 22)
            if model.phase == .blocked {
                blocked(model).padding(.horizontal, 24).padding(.top, 16)
                Spacer(minLength: 0)
            } else {
                if model.phase == .review { reviewNotes(model).padding(.horizontal, 24).padding(.top, 6) }
                else { listening(model).padding(.horizontal, 24).padding(.top, 10) }
                cardList(model).padding(.top, model.phase == .review ? 14 : 4)
            }
            controls(model).padding(.horizontal, 24).padding(.vertical, 18)
        }
    }

    // MARK: Header

    private func header(_ model: LiveCaptureModel) -> some View {
        HStack(spacing: 8) {
            switch model.phase {
            case .review:
                let total = model.displayCards.count
                Text(total == 0 ? "Nothing heard" : "\(model.includedCount) of \(total) \(total == 1 ? "task" : "tasks")")
                    .font(.system(size: 17, weight: .semibold)).accessibilityIdentifier("liveTitle")
            case .blocked:
                Text("Talk it out").font(.system(size: 17, weight: .semibold)).accessibilityIdentifier("liveTitle")
            default:
                ListeningDot(active: model.phase == .listening && !reduceMotion)
                Text(model.phase == .starting ? "Starting…" : model.phase == .stopping ? (model.tidy == .running ? "Tidying up…" : "Finishing…") : "Listening").font(.system(size: 17, weight: .semibold)).accessibilityIdentifier("liveTitle")
            }
            Spacer()
            OnDeviceBadge()
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: Listening

    private func listening(_ model: LiveCaptureModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Waveform(levels: model.levels, bars: LiveCaptureModel.waveformBars).frame(height: 36).accessibilityHidden(true)
            transcript(model)
            if model.silenceHint {
                Text("Still listening… tap stop when you’re done.").font(.system(size: 13)).foregroundStyle(DS.Palette.textSecondary)
                    .accessibilityIdentifier("liveSilenceHint")
            }
            Text(model.summary.uppercased()).font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.Palette.textSecondary)
                .padding(.top, 8).accessibilityIdentifier("liveTaskCount")
        }
    }

    private func transcript(_ model: LiveCaptureModel) -> some View {
        ScrollView {
            transcriptText(model).frame(maxWidth: .infinity, alignment: .leading).textSelection(.disabled)
        }
        .defaultScrollAnchor(.bottom)
        .frame(height: 60)
        .accessibilityElement(children: .ignore).accessibilityLabel("Transcript").accessibilityValue(model.transcript.isEmpty ? "Nothing yet" : model.transcript)
        .accessibilityIdentifier("liveTranscript")
    }
    private func transcriptText(_ model: LiveCaptureModel) -> Text {
        if model.transcript.isEmpty { return Text("Say what you need to do. Pause, or say “and also”, to start the next task.").foregroundStyle(DS.Palette.textSecondary).font(.system(size: 17)) }
        let final = Text(model.finalText).foregroundStyle(DS.Palette.textPrimary)
        let separator = model.finalText.isEmpty || model.volatileText.isEmpty ? "" : " "
        return (final + Text(separator + model.volatileText).foregroundStyle(DS.Palette.textSecondary)).font(.system(size: 17))
    }

    // MARK: Review

    @ViewBuilder private func reviewNotes(_ model: LiveCaptureModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let note = model.tidyNote {
                Text(note).font(.system(size: 13)).foregroundStyle(DS.Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("liveTidyNote")
            } else if model.tidy == .applied {
                HStack(spacing: 8) {
                    Text("Tidied up on this Mac. Dates and priorities are read from each line.").font(.system(size: 13)).foregroundStyle(DS.Palette.textSecondary)
                        .accessibilityIdentifier("liveTidyDone")
                    if model.canUndoTidy {
                        Button("Undo tidy-up") { withAnimation(layout) { model.undoTidy() } }
                            .buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(Color(brand: Brand.crimson)).pointerStyle(.link)
                            .accessibilityIdentifier("liveUndoTidy")
                    }
                }
            } else if model.tidy == .running {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Tidying up on this Mac…").font(.system(size: 13)).foregroundStyle(DS.Palette.textSecondary)
                }.accessibilityIdentifier("liveTidyRunning")
            } else if model.displayCards.isEmpty {
                Text("Nothing was heard. Try again, or type instead.").font(.system(size: 13)).foregroundStyle(DS.Palette.textSecondary)
            } else {
                Text("Edit any line, or tap a circle to leave it out.").font(.system(size: 13)).foregroundStyle(DS.Palette.textSecondary)
            }
        }
    }

    // MARK: Cards

    private var destination: (name: String, dot: Color?) {
        guard !request.project.isEmpty, let project = store.record("projects", id: request.project) else { return ("Inbox", nil) }
        return (project.name, DS.Palette.project(project).color)
    }

    private func cardList(_ model: LiveCaptureModel) -> some View {
        let cards = model.displayCards
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                        LiveCardView(card: card, position: index + 1, destination: destination, editing: Binding(get: { model.editingID == card.id }, set: { model.editingID = $0 ? card.id : nil }),
                                     toggle: { withAnimation(layout) { model.toggleDropped(card.id) } }, commit: { model.edit(card.id, text: $0) })
                            .id(card.id).transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                    if let forming = model.formingCard {
                        LiveCardView(card: forming, position: cards.count + 1, destination: destination, forming: true).id("forming").transition(.opacity)
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 4)
                .animation(layout, value: cards.map(\.id))
            }
            .onChange(of: cards.count) { _, _ in
                let target: AnyHashable? = model.formingCard != nil ? AnyHashable("forming") : cards.last.map { AnyHashable($0.id) }
                if let target { withAnimation(layout) { proxy.scrollTo(target, anchor: .bottom) } }
            }
        }
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("liveCards")
    }

    // MARK: Blocked

    @ViewBuilder private func blocked(_ model: LiveCaptureModel) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.block {
            case .assets(let language):
                Text("Speech for \(language) isn’t on this Mac yet.").font(.system(size: 15)).accessibilityIdentifier("liveAssetsMissing")
                Text("macOS downloads it from Apple and keeps it here. Nothing you say leaves this Mac.").font(.system(size: 13)).foregroundStyle(DS.Palette.textSecondary)
                HStack(spacing: 10) {
                    Button { model.downloadAssets() } label: {
                        if model.downloading { HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Downloading…") } } else { Text("Download") }
                    }
                    .buttonStyle(.borderedProminent).tint(Color(brand: Brand.crimsonFill)).disabled(model.downloading).accessibilityIdentifier("liveDownload")
                    Button("Type instead") { typeInstead(model) }.foregroundStyle(DS.Palette.textPrimary).accessibilityIdentifier("liveTypeInstead")
                }
            case .denied:
                Text("Microphone or speech access is off for Taskfold.").font(.system(size: 15)).accessibilityIdentifier("livePermissionDenied")
                HStack(spacing: 10) {
                    Button("Open Settings") { Self.openPrivacySettings() }
                        .buttonStyle(.borderedProminent).tint(Color(brand: Brand.crimsonFill)).accessibilityIdentifier("liveOpenSettings")
                    Button("Type instead") { typeInstead(model) }.foregroundStyle(DS.Palette.textPrimary).accessibilityIdentifier("liveTypeInstead")
                }
            case .failed(let message):
                Text(message).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("liveFailure")
                Button("Type instead") { typeInstead(model) }.foregroundStyle(DS.Palette.textPrimary).accessibilityIdentifier("liveTypeInstead")
            case nil: EmptyView()
            }
        }
    }

    private static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
    }

    // MARK: Controls

    private func controls(_ model: LiveCaptureModel) -> some View {
        VStack(spacing: 8) {
            if let error { Text(error).font(.system(size: 13)).foregroundStyle(DS.Palette.danger).accessibilityIdentifier("liveError") }
            HStack(spacing: 12) {
                Button("Cancel") { model.cancel(); dismiss() }
                    .buttonStyle(.plain).font(.system(size: 15)).frame(maxWidth: .infinity).frame(height: 44).contentShape(.rect)
                    .sheetShortcut(.cancelAction, when: model.editingID == nil).accessibilityIdentifier("liveCancel")
                primary(model)
                Button("Type") { typeInstead(model) }
                    .opacity(model.phase == .blocked ? 0 : 1).disabled(model.phase == .blocked)
                    .buttonStyle(.plain).font(.system(size: 15)).foregroundStyle(DS.Palette.textSecondary).frame(maxWidth: .infinity).frame(height: 44).contentShape(.rect)
                    .help("Type instead: the transcript moves to the Brain dump text box").accessibilityIdentifier("liveType")
            }
        }
    }

    @ViewBuilder private func primary(_ model: LiveCaptureModel) -> some View {
        switch model.phase {
        case .starting, .listening, .stopping:
            Button { model.stop() } label: {
                ZStack {
                    Circle().fill(Color(brand: Brand.crimsonFill))
                    if model.phase == .stopping { ProgressView().controlSize(.small).tint(.white) }
                    else { RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white).frame(width: 20, height: 20) }
                }
                .frame(width: 64, height: 64).contentShape(Circle())
            }
            .buttonStyle(.plain).disabled(model.phase != .listening).sheetShortcut(.defaultAction, when: model.editingID == nil)
            .accessibilityLabel(model.phase == .stopping ? "Finishing" : "Stop listening").accessibilityIdentifier("liveStop")
        case .review:
            let count = model.includedCount
            Button { add(model) } label: {
                Text(count == 1 ? "Add 1 Task" : "Add \(count) Tasks")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    .padding(.horizontal, 22).frame(minWidth: 150, minHeight: 44)
                    .background(Capsule().fill(Color(brand: Brand.crimsonFill).opacity(count == 0 || applied ? 0.4 : 1)))
            }
            .buttonStyle(.plain).disabled(count == 0 || applied).sheetShortcut(.defaultAction, when: model.editingID == nil)
            .accessibilityLabel(count == 1 ? "Add 1 Task" : "Add \(count) Tasks").accessibilityIdentifier("liveAdd")
        case .blocked:
            Color.clear.frame(width: 64, height: 64)
        }
    }

    // MARK: Actions

    private func typeInstead(_ model: LiveCaptureModel) {
        let text = model.transcript, project = request.project
        model.cancel(); dismiss()
        // The sheet leaves first, so the window itself presents the Brain dump.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { workspace.openBrainDump(project: project, text: text) }
    }

    private func add(_ model: LiveCaptureModel) {
        guard !applied, store.workflowReady(request.workspace) else { error = store.error; return }
        let items = model.committable()
        guard !items.isEmpty else { return }
        do {
            let changes = try store.brainDumpChanges(items)
            var saved = false
            workspace.run("Add Tasks") { saved = store.commit(changes) }
            guard saved else { error = store.error; return }
            store.error = nil; applied = true
            model.cancel(); dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Pieces

/// The 8 pt crimson dot beside "Listening". It breathes slowly; still under Reduce Motion.
private struct ListeningDot: View {
    let active: Bool
    @State private var dim = false
    var body: some View {
        Circle().fill(Color(brand: Brand.crimson)).frame(width: 8, height: 8)
            .opacity(active && dim ? 0.35 : 1)
            .onAppear { if active { withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { dim = true } } }
            .accessibilityHidden(true)
    }
}

/// 2.5 pt bars, crimson, with the newest tail in tertiary (mockup frame 7).
private struct Waveform: View {
    let levels: [Float]
    let bars: Int
    var body: some View {
        Canvas { context, size in
            let pitch = size.width / CGFloat(bars)
            let tail = Int(Double(bars) * 0.16)
            for slot in 0..<bars {
                let index = levels.count - bars + slot
                let level = index >= 0 && index < levels.count ? CGFloat(levels[index]) : 0.02
                let isTail = slot >= bars - tail
                let height = max(4, (4 + level * 30) * (isTail ? 0.35 : 1))
                let rect = CGRect(x: CGFloat(slot) * pitch, y: (size.height - height) / 2, width: 2.5, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.25), with: .color(isTail ? DS.Palette.textTertiary : Color(brand: Brand.crimson)))
            }
        }
    }
}

private struct LiveCardView: View {
    let card: LiveCard
    let position: Int
    var destination: (name: String, dot: Color?) = ("Inbox", nil)
    var forming = false
    var editing: Binding<Bool> = .constant(false)
    var toggle: () -> Void = {}
    var commit: (String) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft = ""
    @State private var shimmer = false
    @FocusState private var focused: Bool

    private var tint: Color { Color(brand: Brand.crimson, opacity: 0.10, darkOpacity: 0.16) }
    private var ring: Color {
        let priority = card.parsed.task.priority
        return priority < 4 ? DS.Palette.priority(priority) : DS.Palette.textTertiary
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if forming {
                Circle().strokeBorder(DS.Palette.textTertiary, lineWidth: 1.5).frame(width: 22, height: 22).accessibilityHidden(true)
            } else {
                Button(action: toggle) {
                    Circle().strokeBorder(card.dropped ? .clear : ring, lineWidth: 1.5)
                        .background(card.dropped ? DS.Palette.surfaceSunken : .clear, in: .circle)
                        .frame(width: 22, height: 22).contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(card.dropped ? "Put task \(position) back" : "Leave task \(position) out")
                .accessibilityIdentifier("liveCardDrop-\(position)")
            }
            VStack(alignment: .leading, spacing: 8) {
                if editing.wrappedValue {
                    TextField("Task", text: $draft).textFieldStyle(.plain).font(.system(size: 15))
                        .focused($focused).onAppear { DispatchQueue.main.async { focused = true } }.onSubmit { finishEditing() }
                        // Return and Esc belong to the line being edited, not to the sheet's Add and Cancel.
                        .onKeyPress(.return) { finishEditing(); return .handled }
                        .onKeyPress(.escape) { draft = card.text; editing.wrappedValue = false; return .handled }
                        .onChange(of: focused) { _, now in if !now { finishEditing() } }
                        .accessibilityLabel("Task \(position)").accessibilityIdentifier("liveCardEdit-\(position)")
                } else {
                    Text(attributed).font(.system(size: 15)).strikethrough(card.dropped).foregroundStyle(card.dropped ? DS.Palette.textSecondary : DS.Palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect).onTapGesture { if !forming { draft = card.text; editing.wrappedValue = true; focused = true } }
                        .accessibilityLabel(card.text).accessibilityIdentifier("liveCardText-\(position)")
                }
                if !card.dropped { chips }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12).padding(.horizontal, 14)
        .background {
            let base = Color(brand: Brand.cell)
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(base)
            if forming && !reduceMotion {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: [base, DS.Palette.surfaceSunken, base], startPoint: UnitPoint(x: shimmer ? 1.0 : -0.6, y: 0.3), endPoint: UnitPoint(x: shimmer ? 1.6 : 0.0, y: 0.7)))
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(DS.Palette.separator.opacity(0.5), lineWidth: 0.5))
        .opacity(forming ? 0.6 : (card.dropped ? 0.5 : 1))
        .onAppear { if forming && !reduceMotion { withAnimation(.linear(duration: 2.4).repeatForever(autoreverses: false)) { shimmer = true } } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(BrainDump.accessibilityLabel(position: position, count: position, title: card.parsed.task.title, chips: card.parsed.chips) + (card.dropped ? ", left out" : ""))
        .accessibilityAction(named: card.dropped ? "Put back" : "Leave out") { toggle() }
        .accessibilityIdentifier(forming ? "liveFormingCard" : "liveCard-\(position)")
    }

    private func finishEditing() {
        guard editing.wrappedValue else { return }
        editing.wrappedValue = false
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, text != card.text { commit(text) }
    }

    /// The text with recognised words underlined: ink-grey for the quiet ones, crimson for dates and P1 to P2.
    private var attributed: AttributedString {
        var text = AttributedString(card.text)
        for span in card.spans {
            guard let range = Range(span.range, in: text) else { continue }
            let crimson = Self.isCrimson(group: span.group, label: span.label)
            text[range].underlineStyle = Text.LineStyle(pattern: .solid, color: crimson ? Color(brand: Brand.crimson) : DS.Palette.textSecondary)
            if crimson { text[range].foregroundColor = Color(brand: Brand.crimsonOnTint) }
        }
        return text
    }
    /// Dates and the two strongest priorities.
    static func isCrimson(group: String, label: String) -> Bool {
        switch group {
        case "due_date", "due_time", "deadline_date", "recurrence": return true
        case "priority": return (Int(label.filter(\.isNumber)) ?? 4) <= 2
        default: return false
        }
    }

    @ViewBuilder private var chips: some View {
        let items = chipItems
        if !items.isEmpty {
            QuickEntryChipLayout(spacing: 6) {
                ForEach(items) { item in
                    HStack(spacing: 5) {
                        if let dot = item.dot { Circle().fill(dot).frame(width: 7, height: 7) }
                        Text(item.text).lineLimit(1)
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(item.crimson ? Color(brand: Brand.crimsonOnTint) : DS.Palette.textPrimary)
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(item.crimson ? tint : DS.Palette.chipFill, in: Capsule())
                }
            }
        }
    }

    private struct ChipItem: Identifiable { let id: String; let text: String; let crimson: Bool; let dot: Color? }
    /// A date and its time are one chip ("Tomorrow 9:00"); the destination closes the row ("Inbox").
    private var chipItems: [ChipItem] {
        var result: [ChipItem] = []
        let chips = card.parsed.chips
        let date = chips.first { $0.group == "due_date" }, time = chips.first { $0.group == "due_time" }
        if let date { result.append(ChipItem(id: date.id, text: [date.label, time?.label].compactMap { $0 }.joined(separator: " "), crimson: true, dot: nil)) }
        else if let time { result.append(ChipItem(id: time.id, text: time.label, crimson: true, dot: nil)) }
        for chip in chips where !["due_date", "due_time", "project_id"].contains(chip.group) {
            result.append(ChipItem(id: chip.id, text: chip.label, crimson: Self.isCrimson(group: chip.group, label: chip.label), dot: nil))
        }
        if let project = chips.first(where: { $0.group == "project_id" }) { result.append(ChipItem(id: project.id, text: project.label, crimson: false, dot: nil)) }
        else { result.append(ChipItem(id: "destination", text: destination.name, crimson: false, dot: destination.dot)) }
        return result
    }
}

private extension View {
    /// The sheet's Return and Esc shortcuts step aside while a card's text is being edited.
    @ViewBuilder func sheetShortcut(_ shortcut: KeyboardShortcut, when active: Bool) -> some View {
        if active { keyboardShortcut(shortcut) } else { self }
    }
}
