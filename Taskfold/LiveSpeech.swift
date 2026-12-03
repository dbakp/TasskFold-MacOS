import Foundation
import AVFoundation
import Speech
import AppKit

/// Live voice capture on the Mac (Phase 11.12): the speech side. The sheet only ever talks to `LiveSpeechService`.
///
/// - `AnalyzerLiveSpeech` (macOS 26): `SpeechAnalyzer` + `SpeechTranscriber`, on-device, volatile and final results.
/// - `LegacyLiveSpeech`: on-device `SFSpeechRecognizer` (`requiresOnDeviceRecognition = true`) on earlier systems.
/// - `FixtureLiveSpeech` (DEBUG): replays a scripted, timed transcript. No microphone, no permission request.
/// There is never a server. Under `--uitesting`, `--preview` or a fixture flag the real recognisers never start
/// (`LiveSpeechFactory`), so a probe or a UI test can never raise a microphone or speech permission dialog.

enum LiveSpeechEvent {
    /// The microphone is open and the recogniser is running.
    case listening
    case update(LiveCapture.Update)
    /// Input level, 0...1, for the waveform.
    case level(Float)
    /// The language's speech assets are not installed (the system downloads them, not Taskfold).
    case needsAssets(language: String)
    case permissionDenied
    case failed(String)
    /// `finish()` has delivered every remaining result.
    case ended
}

@MainActor protocol LiveSpeechService: AnyObject {
    func start(locale: Locale, send: @escaping @MainActor (LiveSpeechEvent) -> Void) async
    /// Stops the microphone, lets the recogniser deliver what it still holds, then sends `.ended`.
    func finish() async
    func cancel()
    /// Asks the system to install the language's speech assets. False when it could not.
    func downloadAssets() async -> Bool
}

@MainActor enum LiveSpeechFactory {
    /// True for launches that must never reach a real recogniser.
    static var isolatedRun: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--uitesting") || arguments.contains("--preview") || fixtureName != nil
        #else
        return false
        #endif
    }
    /// `--live-capture-fixture` or `--live-capture-fixture=<name>` (`default`, `assets`, `denied`, `silence`).
    static var fixtureName: String? {
        #if DEBUG
        for argument in ProcessInfo.processInfo.arguments {
            if argument == "--live-capture-fixture" { return "default" }
            if argument.hasPrefix("--live-capture-fixture=") { return String(argument.dropFirst("--live-capture-fixture=".count)) }
        }
        #endif
        return nil
    }
    static func make() -> any LiveSpeechService {
        #if DEBUG
        if let name = fixtureName { return FixtureLiveSpeech(scenario: name) }
        if isolatedRun { return InertLiveSpeech() }
        #endif
        if #available(macOS 26, *), SpeechTranscriber.isAvailable { return AnalyzerLiveSpeech() }
        return LegacyLiveSpeech()
    }
    static func languageName(_ locale: Locale) -> String {
        // A region override such as en_US@rg=dkzzzz must not leak into the name: language and region only.
        let language = locale.language.languageCode?.identifier ?? "en"
        let identifier = locale.region.map { language + "_" + $0.identifier } ?? language
        return Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }
}

/// Tap callbacks run on the audio thread; this carries values across without retaining audio.
private final class AudioHop<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

private enum AudioLevel {
    /// Input level 0...1 from the first channel's RMS (speech sits around 0.02-0.2).
    static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        let count = Int(buffer.frameLength)
        for index in 0..<count { sum += data[index] * data[index] }
        return min(1, (sum / Float(count)).squareRoot() * 9)
    }
}

/// A launch that must not use the microphone (a UI test or a probe without a fixture flag).
@MainActor final class InertLiveSpeech: LiveSpeechService {
    func start(locale: Locale, send: @escaping @MainActor (LiveSpeechEvent) -> Void) async {
        send(.failed("Speech isn’t available in this run."))
    }
    func finish() async {}
    func cancel() {}
    func downloadAssets() async -> Bool { false }
}

// MARK: - macOS 26: SpeechAnalyzer

@available(macOS 26, *)
@MainActor final class AnalyzerLiveSpeech: LiveSpeechService {
    private let owner = UUID()
    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var results: Task<Void, Never>?
    private var tapped = false
    private var send: (@MainActor (LiveSpeechEvent) -> Void)?
    private var locale = Locale.current

    func start(locale requested: Locale, send: @escaping @MainActor (LiveSpeechEvent) -> Void) async {
        self.send = send
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .denied, .restricted: send(.permissionDenied); return
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { send(.permissionDenied); return }
        default: break
        }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
            send(.failed("Speech for \(LiveSpeechFactory.languageName(requested)) isn’t supported on this Mac. You can type instead.")); return
        }
        locale = supported
        guard TaskfoldAudioLease.claim(owner) else { send(.failed("Finish the other Taskfold recording first.")); return }
        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [.audioTimeRange])
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
            TaskfoldAudioLease.release(owner)
            send(.needsAssets(language: LiveSpeechFactory.languageName(supported))); return
        }
        do {
            let engine = AVAudioEngine(), node = engine.inputNode
            let hardware = node.outputFormat(forBus: 0)
            guard hardware.sampleRate > 0, hardware.channelCount > 0 else { throw LiveSpeechError("No microphone is available.") }
            let target = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: hardware) ?? hardware
            let converter = target == hardware ? nil : AVAudioConverter(from: hardware, to: target)
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            try await analyzer.start(inputSequence: stream)
            self.engine = engine; self.analyzer = analyzer; input = continuation
            results = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        let text = String(result.text.characters)
                        let start = result.range.start.seconds, end = result.range.end.seconds
                        let final = result.isFinal
                        await MainActor.run {
                            guard let self else { return }
                            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !clean.isEmpty else { return }
                            self.send?(.update(final ? .final(clean, start: start.isFinite ? start : 0, end: end.isFinite ? end : (start.isFinite ? start : 0)) : .volatile(clean)))
                        }
                    }
                } catch {
                    await MainActor.run { self?.send?(.failed("Listening stopped. Your tasks so far are still here.")) }
                }
            }
            let box = AudioHop<AVAudioConverter?>(converter)
            node.installTap(onBus: 0, bufferSize: 2048, format: hardware) { [weak self] buffer, _ in
                let level = AudioLevel.level(buffer)
                if let converter = box.value {
                    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / hardware.sampleRate) + 32
                    guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
                    var supplied = false, failure: NSError?
                    converter.convert(to: output, error: &failure) { _, status in
                        if supplied { status.pointee = .noDataNow; return nil }
                        supplied = true; status.pointee = .haveData; return buffer
                    }
                    if failure == nil { continuation.yield(AnalyzerInput(buffer: output)) }
                } else {
                    continuation.yield(AnalyzerInput(buffer: buffer))
                }
                Task { @MainActor in self?.send?(.level(level)) }
            }
            tapped = true
            engine.prepare()
            try engine.start()
            send(.listening)
        } catch {
            teardown()
            send(.failed((error as? LiveSpeechError)?.message ?? "Listening couldn’t start. You can type instead."))
        }
    }

    func finish() async {
        stopInput()
        if let analyzer { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
        await results?.value
        analyzer = nil; results = nil
        TaskfoldAudioLease.release(owner)
        send?(.ended)
    }

    func cancel() {
        teardown()
        send = nil
    }

    func downloadAssets() async -> Bool {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [.audioTimeRange])
        do {
            if let request = try await AssetInstallationRequestBox.request(for: transcriber) { try await request.downloadAndInstall() }
            return await AssetInventory.status(forModules: [transcriber]) == .installed
        } catch { return false }
    }

    private func stopInput() {
        if tapped { engine?.inputNode.removeTap(onBus: 0); tapped = false }
        engine?.stop(); engine = nil
        input?.finish(); input = nil
    }
    private func teardown() {
        stopInput()
        results?.cancel(); results = nil
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
        TaskfoldAudioLease.release(owner)
    }
}

@available(macOS 26, *)
private enum AssetInstallationRequestBox {
    static func request(for transcriber: SpeechTranscriber) async throws -> AssetInstallationRequest? {
        try await AssetInventory.assetInstallationRequest(supporting: [transcriber])
    }
}

private struct LiveSpeechError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

// MARK: - Earlier systems: on-device SFSpeechRecognizer

/// Partial results carry per-word timestamps. A pause of 1.2 s or more between two words turns everything before it
/// into a final segment (once), which is what `LiveCapture` splits on; the open tail stays volatile.
@MainActor final class LegacyLiveSpeech: LiveSpeechService {
    private let owner = UUID()
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var tapped = false
    private var emitted = 0
    private var send: (@MainActor (LiveSpeechEvent) -> Void)?

    func start(locale: Locale, send: @escaping @MainActor (LiveSpeechEvent) -> Void) async {
        self.send = send
        switch SFSpeechRecognizer.authorizationStatus() {
        case .denied, .restricted: send(.permissionDenied); return
        case .notDetermined:
            let status = await withCheckedContinuation { continuation in SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) } }
            guard status == .authorized else { send(.permissionDenied); return }
        default: break
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .denied, .restricted: send(.permissionDenied); return
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { send(.permissionDenied); return }
        default: break
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            send(.failed("On-device speech for \(LiveSpeechFactory.languageName(locale)) isn’t available on this Mac. You can type instead.")); return
        }
        guard TaskfoldAudioLease.claim(owner) else { send(.failed("Finish the other Taskfold recording first.")); return }
        let engine = AVAudioEngine(), request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        let node = engine.inputNode, format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            TaskfoldAudioLease.release(owner); send(.failed("No microphone is available.")); return
        }
        self.engine = engine; self.request = request; self.recognizer = recognizer; emitted = 0
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            let level = AudioLevel.level(buffer)
            Task { @MainActor in self?.send?(.level(level)) }
        }
        tapped = true
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let parts = result?.bestTranscription.segments.map { ($0.substring, $0.timestamp, $0.duration) } ?? []
            let final = result?.isFinal ?? false, failed = error != nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !parts.isEmpty { self.deliver(parts, final: final) }
                if final || (failed && parts.isEmpty) { if failed && !final { self.send?(.failed("Listening stopped. Your tasks so far are still here.")) } else { self.send?(.ended) } }
            }
        }
        do {
            engine.prepare(); try engine.start()
            send(.listening)
        } catch {
            teardown(); send(.failed("Listening couldn’t start. You can type instead."))
        }
    }

    private func deliver(_ parts: [(String, TimeInterval, TimeInterval)], final: Bool) {
        var start = min(emitted, parts.count)
        func join(_ slice: ArraySlice<(String, TimeInterval, TimeInterval)>) -> String { slice.map(\.0).joined(separator: " ") }
        if parts.count >= 2 {
            for index in start..<(parts.count - 1) {
                let gap = parts[index + 1].1 - (parts[index].1 + parts[index].2)
                if gap >= LiveCapture.defaultGapThreshold {
                    send?(.update(.final(join(parts[start...index]), start: parts[start].1, end: parts[index].1 + parts[index].2)))
                    start = index + 1
                }
            }
        }
        emitted = start
        guard start < parts.count else { return }
        if final {
            send?(.update(.final(join(parts[start...]), start: parts[start].1, end: parts[parts.count - 1].1 + parts[parts.count - 1].2)))
            emitted = parts.count
        } else {
            send?(.update(.volatile(join(parts[start...]))))
        }
    }

    func finish() async {
        stopInput()
        request?.endAudio()
        // The recogniser delivers its final result, then `.ended`; the sheet also times out on its own.
    }
    func cancel() { teardown(); send = nil }
    func downloadAssets() async -> Bool { false }

    private func stopInput() {
        if tapped { engine?.inputNode.removeTap(onBus: 0); tapped = false }
        engine?.stop(); engine = nil
    }
    private func teardown() {
        stopInput()
        request?.endAudio(); request = nil
        task?.cancel(); task = nil; recognizer = nil
        TaskfoldAudioLease.release(owner)
    }
}

// MARK: - DEBUG fixture

#if DEBUG
/// A scripted, timed transcript. Scenarios: `default` (three tasks), `assets` (speech assets missing), `denied`
/// (permission denied), `silence` (nothing is said), `fail`. Flags: `--live-capture-speed=<n>` plays n times
/// faster; `--live-capture-freeze=<seconds>` stops at that point of the script (the waveform and the last volatile
/// text keep coming, so the sheet stays "listening" for a capture).
@MainActor final class FixtureLiveSpeech: LiveSpeechService {
    let scenario: String
    private var task: Task<Void, Never>?
    private var send: (@MainActor (LiveSpeechEvent) -> Void)?
    private var stopped = false
    private var index = 0
    init(scenario: String) { self.scenario = scenario }

    static func argument(_ name: String) -> Double? {
        for argument in ProcessInfo.processInfo.arguments where argument.hasPrefix(name + "=") { return Double(argument.dropFirst(name.count + 1)) }
        return nil
    }

    /// (time, event). Final segments carry audio times; a gap of 1.2 s between finals closes the phrase before it.
    static let script: [(TimeInterval, LiveCapture.Update)] = [
        (0.5, .volatile("Call the")),
        (1.0, .volatile("Call the plumber tomorrow")),
        (1.6, .volatile("Call the plumber tomorrow at 9")),
        (2.2, .final("Call the plumber tomorrow at 9", start: 0.4, end: 2.1)),
        (3.8, .volatile("and the dentist")),
        (4.6, .volatile("and the dentist sometime next week")),
        (5.2, .final("and the dentist sometime next week", start: 3.7, end: 5.1)),
        (6.0, .volatile("oh and the Q4")),
        (6.6, .final("oh and the Q4 numbers", start: 5.9, end: 6.5)),
        (7.2, .volatile("need to be done by")),
        (7.8, .volatile("need to be done by Friday p1")),
        (8.4, .final("need to be done by Friday p1", start: 6.6, end: 8.3)),
    ]
    /// What the on-device model "tidies" the default transcript into (the fixture never runs the real model).
    static let tidied = ["Call the plumber tomorrow at 9", "Book the dentist next week", "The Q4 numbers by Friday p1"]

    func start(locale: Locale, send: @escaping @MainActor (LiveSpeechEvent) -> Void) async {
        self.send = send
        switch scenario {
        case "denied": send(.permissionDenied); return
        case "assets": send(.needsAssets(language: LiveSpeechFactory.languageName(locale))); return
        case "fail": send(.failed("Listening couldn’t start. You can type instead.")); return
        default: break
        }
        send(.listening)
        let speed = max(0.25, Self.argument("--live-capture-speed") ?? 1)
        let freeze = Self.argument("--live-capture-freeze")
        let silent = scenario == "silence"
        task = Task { [weak self] in
            var clock: TimeInterval = 0, lastVolatile = ""
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                clock += 0.05 * speed
                guard let self, !self.stopped else { return }
                // The waveform: speech-like while talking, flat when silent.
                let talking = !silent && (freeze != nil || clock < 9)
                let level: Float = talking ? Float(0.12 + 0.55 * abs(sin(clock * 9) * cos(clock * 3.3))) : (silent ? 0.01 : Float(0.04))
                self.send?(.level(level))
                guard !silent else { continue }
                while self.index < Self.script.count, Self.script[self.index].0 <= clock, freeze.map({ Self.script[self.index].0 <= $0 }) ?? true {
                    let update = Self.script[self.index].1
                    if case .volatile(let text) = update { lastVolatile = text } else { lastVolatile = "" }
                    self.send?(.update(update)); self.index += 1
                }
                // While frozen the last volatile text is re-sent, so the sheet knows the recogniser is still hearing speech.
                if freeze != nil, self.index < Self.script.count, !lastVolatile.isEmpty, Int(clock * 20) % 20 == 0 { self.send?(.update(.volatile(lastVolatile))) }
            }
        }
    }
    func finish() async {
        stopped = true
        task?.cancel(); task = nil
        // A real recogniser finalises what it was still hearing; the fixture plays the rest of its script.
        if scenario != "silence" { while index < Self.script.count { if case .final = Self.script[index].1 { send?(.update(Self.script[index].1)) }; index += 1 } }
        send?(.ended)
    }
    func cancel() { stopped = true; task?.cancel(); task = nil; send = nil }
    func downloadAssets() async -> Bool {
        try? await Task.sleep(for: .milliseconds(400))
        return false
    }
}
#endif
