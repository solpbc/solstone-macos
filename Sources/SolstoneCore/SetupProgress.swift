// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

public enum SetupPhase: String, Codable, Sendable, Equatable, CaseIterable {
    case journal
    case microphone
    case screen
    case connection
}

public enum SetupMode: String, Codable, Sendable, Equatable {
    case supporting
    case ownerComparison
}

public struct SetupAcceptedStep5Snapshot: Codable, Sendable, Equatable {
    public let handoffID: UUID
    public let journalRootPath: String
    public let expectedInstanceID: String
    public let expectedCAFingerprint: String

    public init(
        handoffID: UUID,
        journalRootPath: String,
        expectedInstanceID: String,
        expectedCAFingerprint: String
    ) {
        self.handoffID = handoffID
        self.journalRootPath = journalRootPath
        self.expectedInstanceID = expectedInstanceID
        self.expectedCAFingerprint = expectedCAFingerprint
    }

    public var isValid: Bool {
        guard !journalRootPath.isEmpty, journalRootPath.hasPrefix("/") else { return false }
        guard !expectedInstanceID.isEmpty else { return false }
        guard expectedCAFingerprint.count == 64,
              expectedCAFingerprint.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            return false
        }
        return true
    }
}

public struct SetupContinuation: Codable, Sendable, Equatable {
    public var phase: SetupPhase?
    public var pendingOutboundStep1ID: UUID?
    public var accepted: SetupAcceptedStep5Snapshot?
    public var mode: SetupMode?
    public var completed: Bool
    /// The owner was already using the app when they asked to create a journal, so the journal
    /// step has somewhere to go back to. Missing in records saved by earlier versions.
    public var startedFromApp: Bool?

    public init(
        phase: SetupPhase? = nil,
        pendingOutboundStep1ID: UUID? = nil,
        accepted: SetupAcceptedStep5Snapshot? = nil,
        mode: SetupMode? = nil,
        completed: Bool = false,
        startedFromApp: Bool? = nil
    ) {
        self.phase = phase
        self.pendingOutboundStep1ID = pendingOutboundStep1ID
        self.accepted = accepted
        self.mode = mode
        self.completed = completed
        self.startedFromApp = startedFromApp
    }
}
