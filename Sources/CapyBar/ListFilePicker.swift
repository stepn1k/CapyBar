import AppKit
import CapyBarCore

/// Asks the user to pick the menu bar list in an Open panel that opens on its folder and
/// enables no other file. Picking it is what lets CapyBar open that one file in Control
/// Center's protected container (`ListFileAccess`).
@MainActor
enum ListFilePicker {
    /// Calls `completion` with the picked file, or nil when the user cancelled or picked
    /// something else.
    static func choose(completion: @escaping @MainActor (URL?) -> Void) {
        let file = ControlCenterListStore.fileURL
        let panel = NSOpenPanel()
        let delegate = OnlyThisFile(file)
        panel.delegate = delegate
        panel.directoryURL = file
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = false
        panel.message = "Choose \(file.lastPathComponent) to let CapyBar switch icons. Only this file is opened."
        panel.prompt = "Allow"
        NSApp.activate()
        panel.begin { response in
            // The delegate is held until the panel is done with it.
            withExtendedLifetime(delegate) {}
            guard response == .OK, let url = panel.url, ListFileAccess.isListFile(url) else {
                completion(nil)
                return
            }
            completion(url)
        }
    }
}

/// Enables only the one file in an Open panel, and the folders on the way to it.
private final class OnlyThisFile: NSObject, NSOpenSavePanelDelegate {
    private let path: String

    init(_ url: URL) {
        path = url.standardizedFileURL.path
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        let candidate = url.standardizedFileURL.path
        return candidate == path || path.hasPrefix(candidate + "/")
    }
}
