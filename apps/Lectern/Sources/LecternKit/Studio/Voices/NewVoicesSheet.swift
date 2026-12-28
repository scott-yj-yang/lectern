import SwiftUI

/// New voices…: in which language, how, and how many. It closes once the Studio has taken the job; what goes wrong is said
/// here, over what was typed.
package struct NewVoicesSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var language: VoiceLanguage
    /// nil until you choose.
    @State private var picked: VoiceOrigin?
    @State private var description: String
    @State private var count = 6.0
    @State private var isSending = false
    @State private var problem: String?
    /// How often Describe a voice was chosen: each time you go on in the description.
    @State private var describes = 0
    @FocusState private var isDescribing: Bool

    package init(language: VoiceLanguage, method: VoiceOrigin? = nil, description: String = "") {
        _language = State(initialValue: language)
        _picked = State(initialValue: method)
        _description = State(initialValue: description)
    }

    private var can: VoiceLibrary.Methods { state.voiceLibrary?.canDesign ?? .init() }
    /// The first way that is installed, until you choose.
    private var method: VoiceOrigin { picked ?? (can.drama || !can.qwen ? .drama : .qwen) }
    private var request: NewVoices { Self.request(language: language, method: method, count: count, description: description) }

    private static let examples = [
        ("Storyteller", "A warm, unhurried storyteller in their sixties, close to the microphone."),
        ("Museum guide", "Calm and clear, like a museum guide, in their thirties."),
        ("Radio essayist", "Dry and precise, a little husky, like a radio essayist."),
    ]

    package var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Text("New voices").font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Text("Speaks").font(.system(size: 12.5)).foregroundStyle(.secondary).accessibilityHidden(true)
                    ChoiceBar("Speaks", selection: $language, items: VoiceLanguage.choices)
                }
            }
            HStack(spacing: 10) {
                ChoiceCard(title: "Surprise me", detail: can.drama ? "Drama 3 makes up a different voice each time." : Self.missing("Drama 3"),
                           symbol: "dice", isSelected: method == .drama) { picked = .drama }
                    .disabled(!can.drama)
                ChoiceCard(title: "Describe a voice", detail: can.qwen ? "You say what it should sound like." : Self.missing("Qwen's voice model"),
                           symbol: "text.quote", isSelected: method == .qwen) {
                    picked = .qwen
                    describes += 1
                }
                    .disabled(!can.qwen)
            }
            .choiceCards("How to make them")
            if method == .qwen { describe }
            HStack(spacing: 12) {
                Text("How many").font(.system(size: 13))
                StepField("How many voices", value: Binding(get: { count }, set: { count = $0.rounded() }), in: 1...12, step: 1, format: .plain)
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("\(VoiceEstimate.text(request.count, method: method, candidates: state.voiceLibrary?.candidates ?? [])). Renders wait meanwhile.")
                Text("You hear each one before you keep it.")
            }
            .font(.system(size: 12.5)).foregroundStyle(.secondary)
            if let problem = problem ?? Self.problem(description, method: method) { WarningLine(problem) }
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }
                    .buttonStyle(SecondaryActionStyle(height: PrimaryActionStyle.height, padding: 16))
                    .keyboardShortcut(.cancelAction)
                Button(request.count == 1 ? "Make 1 voice" : "Make \(request.count) voices", action: make)
                    .buttonStyle(PrimaryActionStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSending || !Self.canMake(method, can: can, description: description))
            }
        }
        .padding(20)
        .frame(width: 480)
        // Opening, a sheet gives its first text field the focus: the number, which the next key would replace.
        .background { WindowReader { window in Task { if method != .qwen { window?.makeFirstResponder(nil) } } } }
    }

    private var describe: some View {
        VStack(alignment: .leading, spacing: 8) {
            InspectorLabel("What it should sound like")
            DirectionField(label: "What it should sound like", example: "Warm and unhurried, in their sixties, a little husky.", goesOn: true, text: $description)
                .focused($isDescribing)
                .task(id: describes) {
                    // Asked for as the field comes in, the focus can go to the number beside it: asked until it is here.
                    for _ in 0..<20 where !isDescribing {
                        isDescribing = true
                        try? await Task.sleep(for: .milliseconds(25))
                    }
                }
            HStack(spacing: 8) {
                Text("Start from").font(.system(size: 12)).foregroundStyle(.secondary)
                ForEach(Self.examples, id: \.0) { example in
                    Button(example.0) { description = example.1 }
                        .buttonStyle(SecondaryActionStyle())
                        .help(example.1)
                }
            }
        }
    }

    private func make() {
        TypedNumber.take()   // a number still being typed, too
        let request = request
        problem = nil
        isSending = true
        Task {
            problem = await state.saying { await state.makeVoices(request) }
            isSending = false
            if problem == nil { dismiss() }
        }
    }

    // MARK: Pure

    static func request(language: VoiceLanguage, method: VoiceOrigin, count: Double, description: String) -> NewVoices {
        NewVoices(language: language, method: method, count: Int(count),
                  descriptions: method == .qwen ? [description.trimmingCharacters(in: .whitespacesAndNewlines)] : nil)
    }

    static func canMake(_ method: VoiceOrigin, can: VoiceLibrary.Methods, description: String) -> Bool {
        guard method == .qwen else { return can.drama }
        return can.qwen && !description.allSatisfy(\.isWhitespace) && problem(description, method: method) == nil
    }

    static func problem(_ description: String, method: VoiceOrigin) -> String? {
        let length = description.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
        return method == .qwen && length > 500 ? "Say it in at most 500 characters (this has \(length))." : nil
    }

    private static func missing(_ model: String) -> String { "\(model) isn't installed on the Studio." }
}

/// A name for a new voice, or another one for a voice.
package struct VoiceNameSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    private let action: String
    /// To hear it once more while you think of a name.
    private let candidate: VoiceCandidate?
    private let save: (String) async -> Bool
    /// The title, and the other voices' names, as the sheet opened: the voice it names is listed by its new name while it
    /// still shows, and is no other voice.
    @State private var title: String
    @State private var taken: [String]
    @State private var name: String
    @State private var isSaving = false
    @State private var problem: String?

    package init(keep candidate: VoiceCandidate, in state: AppState) {
        let taken = state.voiceLibrary?.names() ?? []
        action = "Keep"
        self.candidate = candidate
        save = { await state.keepCandidate(candidate, name: $0) != nil }
        _title = State(initialValue: "Keep \(candidate.title)")
        _taken = State(initialValue: taken)
        _name = State(initialValue: VoiceNames.suggestion(for: candidate, taken: taken))
    }

    package init(rename voice: StudioVoice, in state: AppState) {
        let current = state.voiceLibrary?.name(of: voice.id) ?? voice.name
        action = "Rename"
        candidate = nil
        save = { await state.renameVoice(voice, to: $0) }
        _title = State(initialValue: "Rename \(current)")
        _taken = State(initialValue: state.voiceLibrary?.names(except: voice.id) ?? [])
        _name = State(initialValue: current)
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if let candidate { SampleButton(.new(candidate)) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
                    if let candidate {
                        Text(VoiceText.line(candidate)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(VoiceText.line(candidate))
                    }
                }
            }
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .onSubmit(submit)
            if let problem = problem ?? VoiceNames.problem(name, taken: taken) { WarningLine(problem) }
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }
                    .buttonStyle(SecondaryActionStyle(height: PrimaryActionStyle.height, padding: 16))
                    .keyboardShortcut(.cancelAction)
                Button(action, action: submit)
                    .buttonStyle(PrimaryActionStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving || !VoiceNames.isUsable(name, taken: taken))
            }
        }
        .padding(20)
        .frame(width: 380)
        .onChange(of: name) { problem = nil }
    }

    private func submit() {
        guard !isSaving, VoiceNames.isUsable(name, taken: taken) else { return }
        isSaving = true
        Task {
            problem = await state.saying { await save(name) }
            isSaving = false
            if problem == nil { dismiss() }
        }
    }
}

extension AppState {
    /// Runs a change asked for in a sheet. What went wrong, for the sheet to say instead of the window's banner behind it; nil
    /// when nothing did.
    fileprivate func saying(_ change: () async -> Bool) async -> String? {
        let (before, generation) = (alert, connectionGeneration)
        alert = nil
        let isDone = await change()
        guard generation == connectionGeneration else { return nil }   // another Studio: the sheet has gone with the old one
        let problem = alert
        alert = before
        return isDone ? nil : problem ?? (connection.isReachable ? "That didn't work. Try again." : ConnectionCopy.unreachable(remote: isRemote))
    }
}
