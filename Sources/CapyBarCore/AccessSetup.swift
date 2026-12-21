/// The grant comes from macOS. The phase belongs to the current panel, so removing
/// the last entry in Settings needn't change the instructions under the user's hand.
package struct AccessSetup {
    package enum Phase {
        case idle, waiting, clearing, failed
    }

    package enum Action {
        case none, prompt, openSettings, registerAndOpenSettings
    }

    package let manual: Bool
    package private(set) var grant: AccessibilityTrust.Grant
    package private(set) var phase: Phase = .idle
    private var didPrompt = false

    package init(manual: Bool, grant: AccessibilityTrust.Grant) {
        self.manual = manual
        self.grant = grant
    }

    package var needsPrompt: Bool { !manual && !didPrompt && grant == .none }
    package var isPinned: Bool { phase == .waiting || phase == .clearing }
    package var showsCleanup: Bool { grant == .someApps || phase == .clearing }

    package mutating func update(_ grant: AccessibilityTrust.Grant) {
        self.grant = grant
        if grant == .allApps {
            stop()
        } else if grant == .someApps && phase == .waiting {
            phase = .clearing
        }
    }

    /// The caller refreshes the grant before each click, including Set Up Again.
    /// Only a click can restart registration after the list has been cleared.
    package mutating func advance() -> Action {
        guard grant != .allApps else { return .none }
        if needsPrompt {
            didPrompt = true
            return .prompt
        }
        guard manual else {
            phase = .idle
            return .openSettings
        }
        if grant == .someApps {
            phase = .clearing
            return .openSettings
        }
        phase = .waiting
        return .registerAndOpenSettings
    }

    package mutating func openingFailed() {
        phase = .failed
    }

    package mutating func stop() {
        phase = .idle
    }
}

/// Which setup screen the panel shows before CapyBar can hide anything.
package enum SetupStep: Equatable, Sendable {
    case accessibility
    /// The user picks the menu bar list file.
    case listFile
    /// MenuBarAgent hasn't written its list yet.
    case noList
    /// macOS's list isn't in a format CapyBar knows; nothing the user does helps.
    case unsupported(String)
    case ready

    /// An unsupported list first (no step helps), then Accessibility, then the list file.
    package static func next(trusted: Bool, list: MenuBarSwitches.Status) -> SetupStep {
        if case .unsupported(let reason) = list { return .unsupported(reason) }
        guard trusted else { return .accessibility }
        switch list {
        case .needsAccess: return .listFile
        case .noList: return .noList
        case .ready: return .ready
        case .unsupported(let reason): return .unsupported(reason)
        }
    }
}
