import Foundation

/// The jobs making voices that broke off and that you dismissed, for each Studio by its address: a job's line doesn't come
/// back when the app is opened again.
enum DismissedJobs {
    private static let key = "voices.dismissedJobs"

    static func load(_ defaults: UserDefaults?, at studio: URL) -> Set<String> {
        Set((defaults?.dictionary(forKey: key)?[studio.absoluteString] as? [String]) ?? [])
    }

    static func save(_ jobs: Set<String>, _ defaults: UserDefaults?, at studio: URL) {
        var all = defaults?.dictionary(forKey: key) ?? [:]
        all[studio.absoluteString] = jobs.isEmpty ? nil : jobs.sorted()
        defaults?.set(all, forKey: key)
    }
}

extension AppState {
    /// Done with a job that broke off, for good.
    func dismiss(_ job: JobSummary) { setDismissed(voicesPage.dismissedJobs.union([job.id])) }

    /// Somebody resumed them: should one break off again, it says so.
    func undismiss(_ ids: Set<String>) { setDismissed(voicesPage.dismissedJobs.subtracting(ids)) }

    /// `listed`: all the jobs the Studio has. Those that are gone, or didn't stay broken off, needn't be kept in mind.
    func keepDismissals(for listed: [JobSummary]) {
        setDismissed(voicesPage.dismissedJobs.intersection(listed.filter { $0.status == .failed }.map(\.id)))
    }

    private func setDismissed(_ jobs: Set<String>) {
        guard jobs != voicesPage.dismissedJobs else { return }
        voicesPage.dismissedJobs = jobs
        DismissedJobs.save(jobs, libraryDefaults, at: client.baseURL)
    }
}
