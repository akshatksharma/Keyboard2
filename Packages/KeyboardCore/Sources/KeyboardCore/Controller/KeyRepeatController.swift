import Foundation

@MainActor
final class KeyRepeatController {
    private var repeatTask: Task<Void, Never>?

    var isRepeating: Bool {
        repeatTask != nil
    }

    func start(
        initialDelay: Duration = .milliseconds(360),
        characterInterval: Duration = .milliseconds(80),
        wordAccelerationAfter: Duration = .milliseconds(1200),
        wordInterval: Duration = .milliseconds(140),
        onTick: @escaping @MainActor (_ byWord: Bool) -> Void
    ) {
        stop()
        repeatTask = Task { [weak self] in
            let clock = ContinuousClock()
            let startTime = clock.now
            do {
                try await Task.sleep(for: initialDelay)
                while !Task.isCancelled {
                    let elapsed = clock.now - startTime
                    let byWord = elapsed >= wordAccelerationAfter
                    onTick(byWord)
                    try await Task.sleep(for: byWord ? wordInterval : characterInterval)
                }
            } catch {
                // Cancellation is expected when finger lifts.
            }
            self?.repeatTask = nil
        }
    }

    func stop() {
        repeatTask?.cancel()
        repeatTask = nil
    }
}
