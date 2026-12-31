// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
@preconcurrency import ScreenCaptureKit

/// Returns which capture source(s) refused TCC permission for `error`, or `[]` when `error`
/// is not a TCC permission denial.
public func permissionDeniedSources(for error: Error) -> CaptureSources {
    if let tapError = error as? CoreAudioTapError, case .permissionDenied = tapError {
        return .systemAudio
    }
    let nsError = error as NSError
    if nsError.domain == SCStreamErrorDomain
        && nsError.code == SCStreamError.Code.userDeclined.rawValue {
        return .screen
    }
    return []
}

/// Check if an error indicates a permission/TCC denial that will never self-heal
public func isPermissionError(_ error: Error) -> Bool {
    !permissionDeniedSources(for: error).isEmpty
}

/// Check if an error indicates the user stopped stream capture via macOS Stop Sharing (a terminal user action, not a permission denial).
public func isUserStoppedStreamError(_ error: Error) -> Bool {
    let nsError = error as NSError
    return nsError.domain == SCStreamErrorDomain
        && nsError.code == SCStreamError.Code.userStopped.rawValue
}
