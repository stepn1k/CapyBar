import AppKit

/// Which copy of an app, and which process, a bundle ID stands for. CapyBar keeps
/// checking that a pid or a bundle on disk is still the one it means.
package enum AppIdentity {
    /// The pid still belongs to `bundleID` (pids get reused).
    package static func isRunning(_ bundleID: String, pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleID
    }

    /// The bundle's path with `..`, `.` and symbolic links resolved, so two spellings of
    /// one copy compare equal.
    package static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
