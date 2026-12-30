import AppKit
import Observation
import Sparkle

/// Automatic updates via Sparkle, driven by `SUFeedURL` and `SUPublicEDKey` in
/// Info.plist (injected only on release builds; local dev builds never update).
@MainActor
@Observable
final class Updater: NSObject, NSMenuItemValidation {
    static let shared = Updater()

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    /// Version string of an update found by a scheduled check that has not yet
    /// received user attention.
    private(set) var pendingUpdateVersion: String?
    private(set) var canCheckForUpdates = false

    var automaticallyChecksForUpdates = false {
        didSet {
            guard let updater = controller?.updater,
                  updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates
            else { return }
            updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }

    var isConfigured: Bool { controller != nil }

    func start() {
        guard controller == nil, Self.isConfigured(info: Bundle.main.infoDictionary) else { return }
        let ctrl = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: self
        )
        controller = ctrl
        canCheckForUpdates = ctrl.updater.canCheckForUpdates
        automaticallyChecksForUpdates = ctrl.updater.automaticallyChecksForUpdates
        observations = [
            ctrl.updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, change in
                guard let value = change.newValue else { return }
                Task { @MainActor in self?.canCheckForUpdates = value }
            },
            ctrl.updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { [weak self] _, change in
                guard let value = change.newValue else { return }
                Task { @MainActor in self?.automaticallyChecksForUpdates = value }
            },
        ]
    }

    @objc func checkForUpdates(_ sender: Any?) {
        NSApp.activate()
        controller?.checkForUpdates(sender)
    }

    nonisolated func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(checkForUpdates(_:)) else { return true }
        let (title, enabled) = MainActor.assumeIsolated {
            (Self.menuItemTitle(pendingVersion: pendingUpdateVersion), canCheckForUpdates)
        }
        item.title = title
        return enabled
    }

    static func isConfigured(info: [String: Any]?) -> Bool {
        nonEmpty(info?["SUFeedURL"] as? String) != nil && nonEmpty(info?["SUPublicEDKey"] as? String) != nil
    }

    static func menuItemTitle(pendingVersion: String?) -> String {
        if let version = nonEmpty(pendingVersion) {
            return "Update Available (\(version))…"
        }
        return "Check for Updates…"
    }

    static func versionSubtitle(info: [String: Any]?, pendingVersion: String? = nil) -> String? {
        let current = nonEmpty(info?["CFBundleShortVersionString"] as? String)
        let pending = nonEmpty(pendingVersion)
        switch (current, pending) {
        case let (cur?, next?): return "Version \(cur) · \(next) available"
        case let (cur?, nil): return "Version \(cur)"
        case let (nil, next?): return "Version \(next) available"
        case (nil, nil): return nil
        }
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

extension Updater: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        true
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        let version = update.displayVersionString
        let userInitiated = state.userInitiated
        MainActor.assumeIsolated {
            if !userInitiated {
                pendingUpdateVersion = version
            }
            if handleShowingUpdate {
                NSApp.activate()
            }
        }
    }

    nonisolated func standardUserDriverWillShowModalAlert() {
        MainActor.assumeIsolated {
            NSApp.activate()
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated {
            pendingUpdateVersion = nil
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated {
            pendingUpdateVersion = nil
        }
    }
}
