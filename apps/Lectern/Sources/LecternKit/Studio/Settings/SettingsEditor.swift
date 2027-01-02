import AppKit
import Observation
import SwiftUI

/// A Studio setting, by its name in `/studio/settings`.
public enum PrefKey: String, CodingKey, CaseIterable, Sendable {
    case batchHoldoffS = "batch_holdoff_s", enrichHoldoffS = "enrich_holdoff_s", outputDir = "output_dir",
         asrCheck = "asr_check", llmModel = "llm_model", defaultVoice = "default_voice",
         defaultVoiceChinese = "default_voice_chinese",
         discoverAppleBooks = "discover_apple_books", appleBooksDir = "apple_books_dir",
         discoverIntervalS = "discover_interval_s", remoteBrowse = "remote_browse"
}

/// One setting with its new value. Encoded, it is the body of the request that saves it: this key and no other.
public enum PrefChange: Equatable, Sendable, Encodable {
    case batchHoldoffS(Double), enrichHoldoffS(Double), outputDir(String), asrCheck(Bool), llmModel(String),
         defaultVoice(String), defaultVoiceChinese(String), discoverAppleBooks(Bool), appleBooksDir(String),
         discoverIntervalS(Double), remoteBrowse(Bool)

    public var key: PrefKey {
        switch self {
        case .batchHoldoffS: .batchHoldoffS
        case .enrichHoldoffS: .enrichHoldoffS
        case .outputDir: .outputDir
        case .asrCheck: .asrCheck
        case .llmModel: .llmModel
        case .defaultVoice: .defaultVoice
        case .defaultVoiceChinese: .defaultVoiceChinese
        case .discoverAppleBooks: .discoverAppleBooks
        case .appleBooksDir: .appleBooksDir
        case .discoverIntervalS: .discoverIntervalS
        case .remoteBrowse: .remoteBrowse
        }
    }

    var isDefaultVoice: Bool { [.defaultVoice, .defaultVoiceChinese].contains(key) }

    /// What is wrong with the value: a blank folder or model name, which the service would save.
    public var problem: String? {
        switch self {
        case .outputDir(let text), .appleBooksDir(let text): text.isBlank ? "Choose a folder." : nil
        case .llmModel(let text): text.isBlank ? "Type the model's name." : nil
        default: nil
        }
    }

    public func applied(to prefs: StudioPrefs) -> StudioPrefs {
        var prefs = prefs
        switch self {
        case .batchHoldoffS(let value): prefs.batchHoldoffS = value
        case .enrichHoldoffS(let value): prefs.enrichHoldoffS = value
        case .outputDir(let value): prefs.outputDir = value
        case .asrCheck(let value): prefs.asrCheck = value
        case .llmModel(let value): prefs.llmModel = value
        case .defaultVoice(let value): prefs.defaultVoice = value
        case .defaultVoiceChinese(let value): prefs.defaultVoiceChinese = value
        case .discoverAppleBooks(let value): prefs.discoverAppleBooks = value
        case .appleBooksDir(let value): prefs.appleBooksDir = value
        case .discoverIntervalS(let value): prefs.discoverIntervalS = value
        case .remoteBrowse(let value): prefs.remoteBrowse = value
        }
        return prefs
    }

    public func encode(to encoder: any Encoder) throws {
        var body = encoder.container(keyedBy: PrefKey.self)
        switch self {
        case .batchHoldoffS(let value), .enrichHoldoffS(let value), .discoverIntervalS(let value):
            try body.encode(value, forKey: key)
        case .outputDir(let value), .llmModel(let value), .defaultVoice(let value), .defaultVoiceChinese(let value), .appleBooksDir(let value):
            try body.encode(value, forKey: key)
        case .asrCheck(let value), .discoverAppleBooks(let value), .remoteBrowse(let value):
            try body.encode(value, forKey: key)
        }
    }
}

private extension String {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}

/// Saves the Settings window's changes, each on its own and as soon as it is made: a refused one says why in its row
/// and goes back, and the others are untouched. What was changed on one connection never reaches another.
@MainActor @Observable public final class SettingsEditor {
    fileprivate let state: AppState
    /// `AppState.connectionGeneration` the changes below were made on; on another connection they count for nothing.
    private var generation: Int
    /// Made, not sent yet: their delay runs, or an earlier value of the same setting is still on its way.
    private var waiting: [PrefKey: PrefChange] = [:]
    /// Sent, not answered yet: one per setting, so the service always ends on the last value.
    private var sending: [PrefKey: PrefChange] = [:]
    private var refused: [PrefKey: String] = [:]
    /// How many settings had been saved from here (`AppState.savedChanges`) when each was refused.
    @ObservationIgnored private var refusedAfter: [PrefKey: Int] = [:]
    /// The last change asked for, per setting: an answer to an earlier one says nothing about it.
    @ObservationIgnored private var asked: [PrefKey: PrefChange] = [:]
    @ObservationIgnored private var delays: [PrefKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var requests: [PrefKey: Task<Void, Never>] = [:]
    /// The Settings window it belongs to, once it is open.
    @ObservationIgnored weak var window: NSWindow?
    /// Waits out a change's delay (tests replace it).
    @ObservationIgnored var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    public init(state: AppState) {
        self.state = state
        generation = state.connectionGeneration
        state.settingsEditors.add(self)
    }

    /// A change is waiting, or its answer is.
    var isSaving: Bool { isCurrent && !(waiting.isEmpty && requests.isEmpty) }

    /// One of its window's fields has the keyboard.
    var isTyping: Bool { (window?.firstResponder as? NSText)?.isFieldEditor == true }

    private var isCurrent: Bool { generation == state.connectionGeneration }

    /// Why a setting's last change wasn't saved: shown in its row until a change of it is, here or on the Voices page, or
    /// until the service turns out to hold its value (`settle`).
    public var errors: [PrefKey: String] {
        guard isCurrent else { return [:] }
        return refused.filter { key, _ in
            !state.savedChanges.dropFirst(refusedAfter[key] ?? 0).contains { $0.key == key }
        }
    }

    /// The service's settings were read: a change they hold was saved, and only its answer got lost. Its message is over,
    /// whatever another Mac sets later.
    func settle() {
        guard isCurrent, !refused.isEmpty, let saved = state.prefs else { return }
        for (key, change) in asked where refused[key] != nil && change.applied(to: saved) == saved { refused[key] = nil }
    }

    /// The settings on their way to the service.
    public var saving: Set<PrefKey> { isCurrent ? Set(sending.keys) : [] }

    /// The service's settings with the changes on their way on top (nil: not read yet).
    public var shown: StudioPrefs? {
        guard isCurrent, let saved = state.prefs else { return state.prefs }
        return [sending, waiting].reduce(saved) { prefs, changes in
            changes.values.reduce(prefs) { $1.applied(to: $0) }
        }
    }

    /// `shown`, for the window's rows.
    var form: SettingsForm? { shown.map { SettingsForm(prefs: $0, editor: self, generation: state.connectionGeneration) } }

    /// The same as `change(_:after:)`, for a change that belongs to the connection of that number. While a notice stands in
    /// the rows' place there is none: what a field hands over as it goes was only half typed.
    fileprivate func change(_ change: PrefChange, after delay: Duration, on generation: Int) {
        if generation == state.connectionGeneration, state.settingsNotice == nil { self.change(change, after: delay) }
    }

    /// Saves a change once `delay` has passed without another one of the same setting (steppers and sliders: 0.6 s).
    public func change(_ change: PrefChange, after delay: Duration = .zero) {
        startOverIfSwitched()
        let key = change.key
        if errors[key] == nil { refused[key] = nil }   // the one before was saved after all: its message is over
        asked[key] = change
        if let refusal = state.refusal(of: change) {
            stopDelay(key)
            waiting[key] = nil
            refuse(key, refusal)
            return
        }
        if let shown, change.applied(to: shown) == shown {   // ⏎, then the field loses focus; or back to the old value
            refused[key] = nil
            return
        }
        waiting[key] = change
        stopDelay(key)
        guard delay > .zero else { return send(key) }
        delays[key] = Task {
            try? await sleep(delay)
            if !Task.isCancelled { send(key) }
        }
    }

    /// Sends what is waiting now, and returns when everything is answered (the window is closing).
    public func flush() async {
        startOverIfSwitched()
        for key in Array(waiting.keys) { send(key) }
        while let request = requests.values.first { await request.value }
    }

    private func send(_ key: PrefKey) {
        stopDelay(key)
        guard requests[key] == nil, let change = waiting.removeValue(forKey: key) else { return }
        sending[key] = change
        let generation = generation
        requests[key] = Task {
            let refusal = await state.changePref(change, generation: generation)
            guard generation == self.generation else { return }   // started over on another connection
            requests[key] = nil
            sending[key] = nil
            // An answer to an earlier change leaves the message about the last one, and is none of the saves that end it.
            refuse(key, asked[key] == change ? refusal : refused[key])
            if delays[key] == nil { send(key) }                    // a newer value that waited for this answer
        }
    }

    /// `why`: nil when it was saved.
    private func refuse(_ key: PrefKey, _ why: String?) {
        refused[key] = why
        refusedAfter[key] = state.savedChanges.count
        if why != nil { settle() }
    }

    private func stopDelay(_ key: PrefKey) {
        delays.removeValue(forKey: key)?.cancel()
    }

    private func startOverIfSwitched() {
        guard !isCurrent else { return }
        delays.values.forEach { $0.cancel() }
        delays = [:]
        requests = [:]
        waiting = [:]
        sending = [:]
        refused = [:]
        asked = [:]
        generation = state.connectionGeneration
    }
}

/// The settings as the window's rows show and change them. Hand it to a row, which then changes them only on the connection
/// they were read from: what comes after a switch (a number half typed, taken as its field goes) is dropped.
@MainActor struct SettingsForm {
    let prefs: StudioPrefs
    fileprivate let editor: SettingsEditor
    fileprivate let generation: Int

    /// Why the last change wasn't saved, or what is missing from a value that was saved blank.
    func error(_ key: PrefKey) -> String? {
        if let error = editor.errors[key] { return error }
        let missing = switch key {
        case .outputDir: PrefChange.outputDir(prefs.outputDir).problem
        case .appleBooksDir: PrefChange.appleBooksDir(prefs.appleBooksDir).problem
        case .llmModel: PrefChange.llmModel(prefs.llmModel).problem
        default: String?.none
        }
        // The Studio's folders have no Choose… on another Mac.
        let isElsewhere = editor.state.isRemote && StudioPrefs.localOnlyKeys.contains(key.rawValue)
        return missing != nil && isElsewhere ? "No folder is chosen. Choose it on the Studio." : missing
    }

    /// `delay`: see `SettingsEditor.change(_:after:)`.
    func binding<Value>(_ path: any KeyPath<StudioPrefs, Value> & Sendable, after delay: Duration = .zero,
                        _ change: @escaping (Value) -> PrefChange) -> Binding<Value> {
        Binding { (editor.shown ?? prefs)[keyPath: path] } set: { editor.change(change($0), after: delay, on: generation) }
    }

    /// For a setting some Studios don't have; `value` stands in while it is gone, as its row goes.
    func binding<Value>(_ path: any KeyPath<StudioPrefs, Value?> & Sendable, or value: Value,
                        _ change: @escaping (Value) -> PrefChange) -> Binding<Value> {
        Binding { (editor.shown ?? prefs)[keyPath: path] ?? value } set: { editor.change(change($0), after: .zero, on: generation) }
    }
}

extension AppState {
    /// Why a change can't be sent at all: its value is blank, or only the Studio itself may change it.
    func refusal(of change: PrefChange) -> String? {
        if let problem = change.problem { return problem }
        let studioOnly = isRemote && StudioPrefs.localOnlyKeys.contains(change.key.rawValue)
        return studioOnly ? "This can only be changed on the Studio." : nil
    }

    /// Saves one setting. `generation`: the connection the change was made on; one made on another is dropped. Returns
    /// nil when it was saved or dropped, else what to say in its row (there is no alert).
    func changePref(_ change: PrefChange, generation: Int) async -> String? {
        guard generation == connectionGeneration else { return nil }
        if let refusal = refusal(of: change) { return refusal }
        if isPreview {   // the demo has no service
            prefs = prefs.map(change.applied)
            return nil
        }
        let known = savedChanges.count
        do {
            takeSaved(change, try await fromService { try await $0.patchPrefs(change) }, knowing: known)
        } catch {
            return rowMessage(error)
        }
        if change.isDefaultVoice { Task { await loadVoiceLibrary() } }
        if [.discoverAppleBooks, .appleBooksDir].contains(change.key) {
            Task {
                await refreshLibrary()   // on or off at once; the books found by the scan it started a moment later
                try? await Task.sleep(for: .seconds(discoveryScanTime))
                await refreshLibrary()
            }
        }
        return nil
    }

    /// Reads the settings again: they may have been changed on another Mac. Quietly, as the ones here stay when it fails.
    func refreshPrefs() async {
        guard !isPreview, !isOffline, prefs != nil else { return }
        let known = savedChanges.count
        if let answer = try? await fromService({ try await $0.prefs() }) { takePrefs(answer, knowing: known) }
    }

    /// The answer to a save. The Voices page says at once whose default each voice is now: reading its list again may fail.
    func takeSaved(_ change: PrefChange, _ answer: StudioPrefs, knowing known: Int) {
        takePrefs(answer, knowing: known)
        savedChanges.append(change)
        if change.isDefaultVoice, let prefs { voiceLibrary?.follow(prefs) }
    }

    /// The service's settings, asked for when the first `known` changes were saved: one saved since may be missing from
    /// them, so it goes on top.
    func takePrefs(_ answer: StudioPrefs, knowing known: Int) {
        prefs = savedChanges[known...].reduce(answer) { $1.applied(to: $0) }
    }
}
