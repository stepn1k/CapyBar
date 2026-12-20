import CapyBarCore
import SwiftUI

/// The setup step after Accessibility: CapyBar hides icons with macOS's own "Allow in the
/// Menu Bar" switches, which live in one protected file the user picks in an Open panel.
/// Looks like `AccessSetupView`.
struct ListAccessView: View {
    /// The user picked a file and CapyBar still can't open the list.
    let failed: Bool
    /// CapyBar had switched apps off when it lost access: they stay off until it has it back.
    let lost: Bool
    let choose: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            VStack(alignment: .leading, spacing: 7) {
                if failed {
                    GrantStep(
                        number: 1,
                        text: "Click **Choose File**, then select **group.com.apple.controlcenter.plist**.",
                        spoken: "Click Choose File, then select group.com.apple.controlcenter.plist.")
                } else {
                    GrantStep(number: 1, text: "Click **Choose File**.", spoken: "Click Choose File.")
                }
                GrantStep(number: 2, text: "The file is already selected. Click **Allow**.")
            }
            PrivacyNote(
                title: "What’s in this list",
                text: "The Allow in the Menu Bar switches from System Settings. CapyBar switches an app off "
                    + "here to hide its icon and changes nothing else.")
            footer
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }

    private var title: String {
        if failed { return "CapyBar still can’t open the list" }
        return lost ? "CapyBar lost access to the menu bar list" : "Allow access to the menu bar list"
    }

    private var detail: String {
        if lost {
            return "Choose the file again to hide or show icons. Until then, apps CapyBar switched off "
                + "stay off in System Settings › Menu Bar."
        }
        if failed { return "Try choosing the file again." }
        return "macOS protects this list, so CapyBar needs your OK to open it."
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if failed || lost {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            Text(detail).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button(action: cancel) { Text("Cancel").frame(maxWidth: .infinity, minHeight: 18) }
                .controlSize(.large)
                .frame(width: 80)
                .help("Close the panel")
            Button(action: choose) {
                Text("Choose File…").font(.system(size: 13, weight: .medium)).frame(maxWidth: .infinity, minHeight: 18)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .help("Open the folder with the menu bar list already selected")
        }
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
    }
}

/// MenuBarAgent hasn't written its list yet: opening Menu Bar settings once makes it.
struct NoListView: View {
    let openSettings: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "menubar.rectangle")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("macOS hasn’t made its menu bar list yet").font(.headline)
            Text("Open Menu Bar settings once so macOS creates it, then open this panel again.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Menu Bar Settings", action: openSettings)
                .controlSize(.small)
                .padding(.top, 2)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
    }
}
