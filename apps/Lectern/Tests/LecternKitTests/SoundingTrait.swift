import Foundation
import Testing

/// For a suite whose tests play real (silent) audio: at most half as many of them at once as the Mac has cores. On GitHub's
/// Macs (three cores) dozens at once made AVPlayer say now and then that it plays while its clock stands still for good.
/// The app has one player.
struct Sounding: SuiteTrait, TestTrait, TestScoping {
    let isRecursive = true

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        await Places.shared.take()
        do { try await function() } catch {
            await Places.shared.free()
            throw error
        }
        await Places.shared.free()
    }

    actor Places {
        static let shared = Places(max(2, ProcessInfo.processInfo.activeProcessorCount / 2))

        private var left: Int
        private var waiting: [CheckedContinuation<Void, Never>] = []

        init(_ places: Int) { left = places }

        func take() async {
            if left > 0 { left -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
        }

        func free() {
            if waiting.isEmpty { left += 1 } else { waiting.removeFirst().resume() }
        }
    }
}

extension Trait where Self == Sounding {
    static var sounding: Self { Self() }
}
