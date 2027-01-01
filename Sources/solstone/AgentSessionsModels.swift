// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// Per-source status for a desktop-detected coding-agent session source (`Claude Code` or `Codex`).
struct AgentSessionSourceStatus: Decodable, Equatable, Hashable, Sendable {
    var detected: Bool
    var enabled: Bool
    var pending: Int
    var busy: Bool
    var error: Bool

    init(
        detected: Bool = false,
        enabled: Bool = false,
        pending: Int = 0,
        busy: Bool = false,
        error: Bool = false
    ) {
        self.detected = detected
        self.enabled = enabled
        self.pending = pending
        self.busy = busy
        self.error = error
    }

    static let empty = AgentSessionSourceStatus()

    var isVisible: Bool {
        detected || enabled || busy || pending > 0 || error
    }
}

/// Combined status for desktop-detected coding-agent sources plus runtime tmux availability.
struct AgentSessionsStatus: Decodable, Equatable, Hashable, Sendable {
    var terminalAvailable: Bool
    var claudeCode: AgentSessionSourceStatus
    var codex: AgentSessionSourceStatus
    /// Whether the paired journal takes a session's last reply sent alone.
    var finals: Bool?
    var once: Bool?

    init(
        terminalAvailable: Bool = false,
        claudeCode: AgentSessionSourceStatus = .empty,
        codex: AgentSessionSourceStatus = .empty,
        finals: Bool? = nil,
        once: Bool? = nil
    ) {
        self.terminalAvailable = terminalAvailable
        self.claudeCode = claudeCode
        self.codex = codex
        self.finals = finals
        self.once = once
    }

    static let empty = AgentSessionsStatus()

    /// True when an enabled or one-shot coding-agent source is in an error state with nothing
    /// counted as waiting (`pending == 0`).
    var hasUnqueuedFailure: Bool {
        let onceActive = once == true
        let claudeFailed = claudeCode.pending == 0 && claudeCode.error && (claudeCode.enabled || onceActive)
        let codexFailed = codex.pending == 0 && codex.error && (codex.enabled || onceActive)
        return claudeFailed || codexFailed
    }

    func status(for source: DeckSource) -> AgentSessionSourceStatus {
        switch source {
        case .claudeCode: return claudeCode
        case .codex: return codex
        default: return .empty
        }
    }
}

enum AgentSessionsCopy {
    static let claudeCodeName = "Claude Code"
    static let codexName = "Codex"
    static let keepOn = MacStrings.macos_agents_keepon()
    static let importOnce = MacStrings.macos_agents_importonce()
    static let turnOff = MacStrings.macos_agents_turnoff()
    static let tryAgain = UICopy.SETTINGS_TRY_AGAIN
    static let choiceHelper = MacStrings.macos_agents_choicehelper()
    static let paused = MacStrings.macos_agents_paused()
    static let staysInJournal = MacStrings.macos_agents_staysinjournal()
    static let importingTile = MacStrings.macos_agents_importing()
    static let checkingTile = MacStrings.macos_agents_checking()
    static let troubleSub = MacStrings.macos_agents_troublesub()

    static func takesIn(for source: DeckSource) -> String {
        switch source {
        case .claudeCode: return MacStrings.macos_agents_claudecode_takesin()
        case .codex: return MacStrings.macos_agents_codex_takesin()
        default: return ""
        }
    }

    static func automationWarning(for source: DeckSource) -> String {
        MacStrings.macos_agents_automationwarning(source.label)
    }

    static func importingDetail(for source: DeckSource) -> String {
        MacStrings.macos_agents_importingdetail(source.label)
    }

    static func checkingDetail(for source: DeckSource) -> String {
        MacStrings.macos_agents_checkingdetail(source.label)
    }

    static func trouble(for source: DeckSource) -> String {
        MacStrings.macos_agents_trouble(source.label)
    }

    static func waiting(_ count: Int) -> String {
        MacStrings.macos_agents_waiting(count, MacStrings.number(count))
    }
}
