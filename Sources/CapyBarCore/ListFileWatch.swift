import Foundation
import os

private let logger = Log.logger("list-watch")

/// Tells when the list file changes: the user flipped a switch in System Settings, or
/// MenuBarAgent added an entry for an app that just showed its item.
///
/// cfprefsd replaces the file atomically, so after a delete, rename or revoke the old file
/// is gone and the watch opens the new one after short one-shot delays; if none shows up,
/// it stays idle until `ensureAttached()` (called on every reconcile). CapyBar's own
/// writes fire it too, which is harmless: the next reconcile finds nothing to change.
/// Real only, like `NetworkWatch`: tests never touch the real file.
@MainActor
package final class ListFileWatch {
    /// Delays before opening the file again after it was replaced.
    static let reopenDelays: [Duration] = [.milliseconds(200), .seconds(1), .seconds(3)]

    private let url: URL
    private let onChange: @MainActor () -> Void
    private var source: (any DispatchSourceFileSystemObject)?
    private var reopens: [ScheduledAction] = []
    private let scheduler: any OneShotScheduler = TaskScheduler()
    /// Bumped by every attach and stop, so a late reopen can't attach twice.
    private var generation = 0

    package init(url: URL = ControlCenterListStore.fileURL, onChange: @escaping @MainActor () -> Void) {
        self.url = url
        self.onChange = onChange
    }

    /// Starts watching if not already; does nothing while attached.
    package func ensureAttached() {
        guard source == nil else { return }
        _ = attach()
    }

    package func stop() {
        generation += 1
        reopens.forEach { $0.cancel() }
        reopens = []
        source?.cancel()
        source = nil
    }

    @discardableResult
    private func attach() -> Bool {
        source?.cancel()
        source = nil
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else {
            logger.info("can't watch the list file (errno \(errno, privacy: .public))")
            return false
        }
        // Attached: reopens still waiting are no longer needed.
        generation += 1
        reopens.forEach { $0.cancel() }
        reopens = []
        let watch = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .attrib, .delete, .rename, .revoke],
            queue: .main)
        watch.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.handle(watch.data) }
        }
        watch.setCancelHandler { close(descriptor) }
        source = watch
        watch.resume()
        return true
    }

    private func handle(_ events: DispatchSource.FileSystemEvent) {
        onChange()
        guard !events.isDisjoint(with: [.delete, .rename, .revoke]) else { return }
        // The file was replaced: watch the new one once it is there.
        source?.cancel()
        source = nil
        let generation = generation
        reopens = Self.reopenDelays.map { delay in
            scheduler.schedule(after: delay) { [weak self] in
                guard let self, self.generation == generation, source == nil else { return }
                if attach() { onChange() }
            }
        }
    }
}
