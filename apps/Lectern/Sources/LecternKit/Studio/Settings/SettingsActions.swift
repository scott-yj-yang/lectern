import Foundation
import Observation

/// What the window asks for besides a changed setting. The window keeps it, not the page: that a scan runs, or why one
/// failed, is still there after a look at another category. Another connection starts over.
@MainActor @Observable final class SettingsActions {
    enum Action { case scan, showAgain, idleTime, removeDownloads }

    private let state: AppState
    /// `AppState.connectionGeneration` the rest belongs to.
    private var generation: Int
    /// Per action, its latest run.
    private var running: [Action: UUID] = [:]
    private var failures: [Action: String] = [:]

    init(state: AppState) {
        self.state = state
        generation = state.connectionGeneration
    }

    private var isCurrent: Bool { generation == state.connectionGeneration }

    func isRunning(_ action: Action) -> Bool { isCurrent && running[action] != nil }

    /// Why it didn't work the last time.
    func failure(_ action: Action) -> String? {
        failures[action].flatMap { isCurrent && state.isStillTrue($0) ? $0 : nil }
    }

    /// `request` returns why it didn't work. Asked again meanwhile, only the later answer counts.
    func run(_ action: Action, _ request: @escaping @MainActor (AppState) async -> String?) {
        if !isCurrent { (generation, running, failures) = (state.connectionGeneration, [:], [:]) }
        let run = UUID()
        running[action] = run
        failures[action] = nil
        Task {
            let failure = await request(state)
            guard running[action] == run else { return }
            running[action] = nil
            failures[action] = failure
        }
    }
}
