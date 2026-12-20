/// Runs an action once, after a delay. The list's rechecks, the stall check and the file
/// watch's reopening use it: production waits with `Task.sleep`, and tests move time
/// themselves, so they check what happens in which order without waiting.
@MainActor
package protocol OneShotScheduler: AnyObject {
    /// Runs `action` on the main actor after `delay`, unless cancelled first.
    func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) -> ScheduledAction
}

/// An action waiting in a `OneShotScheduler`.
@MainActor
package struct ScheduledAction {
    private let onCancel: @MainActor () -> Void

    package init(cancel: @escaping @MainActor () -> Void) {
        onCancel = cancel
    }

    /// The action will not run. Does nothing once it has run.
    package func cancel() { onCancel() }
}

/// Waits with `Task.sleep`, which is cancellable, so nothing repeats or keeps running.
package final class TaskScheduler: OneShotScheduler {
    package init() {}

    package func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) -> ScheduledAction {
        let task = Task { @MainActor in
            guard (try? await Task.sleep(for: delay)) != nil, !Task.isCancelled else { return }
            action()
        }
        return ScheduledAction { task.cancel() }
    }
}
