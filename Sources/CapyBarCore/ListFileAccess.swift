import Foundation
import os

private let logger = Log.logger("list-access")

/// Access to the list file in Control Center's protected group container.
///
/// Full Disk Access opens it, but a file the user picks in an Open panel is enough: macOS
/// then lets CapyBar read and write that one file, through CFPreferences as well, and
/// nothing else in the container. The grant outlives a relaunch; a security-scoped bookmark
/// of the file is kept so it can be renewed at launch if macOS forgets it. The Open panel
/// itself is UI and lives in the app.
@MainActor
package enum ListFileAccess {
    package enum Renewal: Equatable, Sendable {
        /// Access renewed from the bookmark as it was.
        case ok
        /// Access renewed; the bookmark was stale, save this one instead.
        case refreshed(Data)
        /// The bookmark no longer resolves, or not to the list file.
        case failed
    }

    /// The file renewed from a bookmark, held for as long as CapyBar runs.
    private static var accessed: URL?

    /// A security-scoped bookmark of the picked file.
    package static func bookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Renews access from a saved bookmark. Call at launch, before the first read of the list.
    package static func renew(from bookmark: Data, listFile: URL = ControlCenterListStore.fileURL) -> Renewal {
        var isStale = false
        guard
            let url = try? URL(
                resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil,
                bookmarkDataIsStale: &isStale),
            isListFile(url, listFile: listFile)
        else {
            logger.error("the list file's bookmark no longer resolves to it")
            return .failed
        }
        stopAccessing()
        if url.startAccessingSecurityScopedResource() { accessed = url }
        guard isStale else { return .ok }
        return Self.bookmark(for: url).map(Renewal.refreshed) ?? .ok
    }

    /// Gives up the access `renew` started, at quit.
    package static func stopAccessing() {
        accessed?.stopAccessingSecurityScopedResource()
        accessed = nil
    }

    /// Whether a URL picked in the panel (or resolved from a bookmark) is the list file.
    package nonisolated static func isListFile(_ url: URL, listFile: URL = ControlCenterListStore.fileURL) -> Bool {
        url.isFileURL && url.standardizedFileURL.path == listFile.standardizedFileURL.path
    }
}
