// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Darwin
import Foundation
import os

/// Authorization state for macOS System Audio Recording Only (`kTCCServiceAudioCapture`),
/// used by Core Audio Process Taps (`AudioHardwareCreateProcessTap`).
public enum SystemAudioAuthorizationCause: Equatable, Sendable {
    case authorized
    case notDetermined
    case denied
    /// Reported when TCC preflight cannot be read (for example if private TCC SPI is unavailable).
    /// Fails closed to System Settings repair so the audio tile never hangs in `checking`.
    case unknown

    var permissionAXState: AXPermissionState {
        switch self {
        case .authorized:
            return .granted
        case .notDetermined, .denied, .unknown:
            return .denied
        }
    }
}

/// Injectable seam over macOS `kTCCServiceAudioCapture` preflight and request so tests and
/// snapshots never touch TCC or Core Audio HAL.
public struct SystemAudioPermissionProvider: Sendable {
    public var readAuthorization: @Sendable () -> SystemAudioAuthorizationCause
    public var requestAuthorization: @MainActor @Sendable () async -> Bool
    public var hasPrompted: @Sendable () -> Bool
    public var markPrompted: @Sendable () -> Void

    public init(
        readAuthorization: @escaping @Sendable () -> SystemAudioAuthorizationCause,
        requestAuthorization: @escaping @MainActor @Sendable () async -> Bool,
        hasPrompted: @escaping @Sendable () -> Bool,
        markPrompted: @escaping @Sendable () -> Void
    ) {
        self.readAuthorization = readAuthorization
        self.requestAuthorization = requestAuthorization
        self.hasPrompted = hasPrompted
        self.markPrompted = markPrompted
    }

    public static let promptedDefaultsKey = "SolstoneSystemAudioPrompted"

    public static let live = SystemAudioPermissionProvider(
        readAuthorization: { SystemAudioTCCBridge.preflight() },
        requestAuthorization: {
            UserDefaults.standard.set(true, forKey: promptedDefaultsKey)
            let granted = await SystemAudioTCCBridge.request()
            NSApp.activate(ignoringOtherApps: true)
            return granted
        },
        hasPrompted: { UserDefaults.standard.bool(forKey: promptedDefaultsKey) },
        markPrompted: { UserDefaults.standard.set(true, forKey: promptedDefaultsKey) }
    )

    public static func constant(
        cause: SystemAudioAuthorizationCause,
        prompted: Bool = false
    ) -> SystemAudioPermissionProvider {
        SystemAudioPermissionProvider(
            readAuthorization: { cause },
            requestAuthorization: { cause == .authorized },
            hasPrompted: { prompted },
            markPrompted: {}
        )
    }
}

/// Thin cached `dlopen`/`dlsym` bridge to macOS `TCC.framework` for `kTCCServiceAudioCapture`.
/// Core Audio's `AudioHardwareCreateProcessTap` has no public preflight/request API on macOS 15–27;
/// `coreaudiod` itself checks this exact service key. If the SPI symbol is ever absent, `preflight()`
/// returns `.unknown` and fails closed cleanly.
internal enum SystemAudioTCCBridge {
    private static let serviceNameString = "kTCCServiceAudioCapture"
    private static let tccFrameworkPath = "/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC"

    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int32
    /// C `Boolean` is `unsigned char` (`UInt8`), and `TCCAccessRequest` invokes its completion
    /// block on `tccd`'s background XPC queue — mark `@Sendable` and keep `invokeRequest`
    /// `nonisolated` so Swift 6 SE-0423 never injects `@MainActor` isolation checks on the block.
    internal typealias RequestFn = @convention(c) (CFString, CFDictionary?, @escaping @Sendable @convention(block) (UInt8) -> Void) -> Void
    internal struct RequestFunction: @unchecked Sendable {
        let call: RequestFn
    }

    private struct Symbols: @unchecked Sendable {
        let preflight: PreflightFn?
        let request: RequestFn?
    }

    private static let symbols: Symbols = {
        guard let handle = dlopen(tccFrameworkPath, RTLD_LAZY) else {
            Logger.setup.warning("[Permissions] Failed to open TCC.framework for kTCCServiceAudioCapture")
            return Symbols(preflight: nil, request: nil)
        }
        let preflight = dlsym(handle, "TCCAccessPreflight").map { unsafeBitCast($0, to: PreflightFn.self) }
        let request = dlsym(handle, "TCCAccessRequest").map { unsafeBitCast($0, to: RequestFn.self) }
        return Symbols(preflight: preflight, request: request)
    }()

    static func preflight() -> SystemAudioAuthorizationCause {
        guard let fn = symbols.preflight else { return .unknown }
        switch fn(serviceNameString as CFString, nil) {
        case 0: return .authorized
        case 1: return .denied
        case 2: return .notDetermined
        default: return .unknown
        }
    }

    nonisolated static func request() async -> Bool {
        guard let fn = symbols.request else {
            Logger.setup.warning("[Permissions] TCCAccessRequest symbol unavailable for kTCCServiceAudioCapture")
            return preflight() == .authorized
        }
        Logger.setup.info("[Permissions] requestSystemAudio: calling TCCAccessRequest(kTCCServiceAudioCapture)")
        return await invokeRequest(using: RequestFunction(call: fn))
    }

    internal nonisolated static func invokeRequest(using fn: RequestFunction) async -> Bool {
        await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            fn.call(serviceNameString as CFString, nil) { @Sendable granted in
                let isGranted = granted != 0
                let shouldResume = resumed.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldResume {
                    Logger.setup.info("[Permissions] requestSystemAudio: returned granted=\(isGranted, privacy: .public)")
                    continuation.resume(returning: isGranted)
                }
            }
        }
    }
}
