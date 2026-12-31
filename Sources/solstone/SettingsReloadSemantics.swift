import Foundation

public enum ReloadSemantic: String, Sendable {
    case live
    case restartRequired
    case appRestart
}

public enum SettingsReloadSemantics {
    public static let semantic: [String: ReloadSemantic] = [
        // live: applied through AppState.updateConfig / handleExternalDefaultsChange; microphone authorization re-read via CaptureCoordinator.refreshMicrophoneAuthorization(), no relaunch
        "serverURL": .live,
        "serverKey": .live,
        "serviceMode": .live,
        "journalPath": .live,
        "microphoneGain": .live,
        "microphoneGranted": .live,
        "systemAudioGranted": .live,
        "silenceMusic": .live,
        "microphonePriority": .live,
        "excludedApps": .live,
        "excludedTitlePatterns": .live,
        "excludedSites": .live,
        "excludedSitesState": .live,
        "excludePrivateBrowsing": .live,
        "excludePrivateBrowsingAccessibility": .live,
        "syncPaused": .live,
        "debugSegments": .live,
        "preserveSyncedSegments": .live,
        "observerName": .live,
        "loginItemEnabled": .live,
        "isScreenCaptureEnabled": .live,
        "isMicrophoneCaptureEnabled": .live,
        "isSystemAudioCaptureEnabled": .live,
        "isBrowserIntakeEnabled": .live,
        "isTerminalEnabled": .live,
        "isActivityEnabled": .live,
        "activityTitlesEnabled": .live,
        "activityURLsEnabled": .live,
        "activityAccessibilityEnabled": .live,
        "activityContinuesThroughPause": .live,
        "pauseForProtectedVideo": .live,
        "protectedVideoTitlePatterns": .live,
        "pauseShortcut": .live,
        // app-restart: screen recording grant requires host-process relaunch
        "screenRecordingGranted": .appRestart,
    ]
}
