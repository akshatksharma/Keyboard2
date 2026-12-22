import Foundation

@MainActor
final class KeyRepeatController {
    private var nextTickWork: DispatchWorkItem?
    private var startUptime: TimeInterval = 0

    var isRepeating: Bool {
        nextTickWork != nil
    }

    func start(
        initialDelay: TimeInterval = 0.36,
        characterInterval: TimeInterval = 0.075,
        wordAccelerationAfter: TimeInterval = 1.2,
        wordInterval: TimeInterval = 0.14,
        onTick: @escaping @MainActor (_ byWord: Bool) -> Void
    ) {
        stop()
        startUptime = ProcessInfo.processInfo.systemUptime
        scheduleTick(
            after: initialDelay,
            characterInterval: characterInterval,
            wordAccelerationAfter: wordAccelerationAfter,
            wordInterval: wordInterval,
            onTick: onTick
        )
    }

    func stop() {
        nextTickWork?.cancel()
        nextTickWork = nil
    }

    private func scheduleTick(
        after delay: TimeInterval,
        characterInterval: TimeInterval,
        wordAccelerationAfter: TimeInterval,
        wordInterval: TimeInterval,
        onTick: @escaping @MainActor (_ byWord: Bool) -> Void
    ) {
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.nextTickWork != nil else { return }
                let elapsed = ProcessInfo.processInfo.systemUptime - self.startUptime
                let byWord = elapsed >= wordAccelerationAfter
                onTick(byWord)
                // Guard in case onTick stopped repeat.
                guard self.nextTickWork != nil else { return }
                self.scheduleTick(
                    after: byWord ? wordInterval : characterInterval,
                    characterInterval: characterInterval,
                    wordAccelerationAfter: wordAccelerationAfter,
                    wordInterval: wordInterval,
                    onTick: onTick
                )
            }
        }
        nextTickWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}
