// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Testing
@testable import solstone

@MainActor
struct JournalContinuityTests {
    private func message(_ type: String, _ sequence: Int, session: String = "session") -> [String: Any] {
        ["type": type, "session": session, "sequence": sequence, "id": "request", "version": 1]
    }

    @Test func onlyCurrentDocumentAndShowingMayAnswer() async {
        let host = JournalContinuity(session: "session")
        var answers = [JournalContinuity.Settled]()
        host.onSettled = { state, _ in answers.append(state) }
        let ready = message("continuity.ready", 1)
        for bad in [true, 1.5, 0, -1, Double.infinity, 9_007_199_254_740_992.0] as [Any] {
            var invalid = ready
            invalid["sequence"] = bad
            let rejected = await host.receive(invalid, from: "a")
            #expect(rejected == nil)
        }
        _ = await host.receive(message("continuity.ready", 1, session: "other"), from: "a")
        #expect(!host.isTakingPart)
        let reply = await host.receive(ready, from: "a")
        #expect(reply?["visibility"] as? String == "visible")
        var settled = message("continuity.settled", 2)
        settled["answers"] = 1
        settled["state"] = "content"
        _ = await host.receive(settled, from: "b")
        host.show(as: .hidden)
        _ = await host.receive(settled, from: "a")
        host.show(as: .visible)
        _ = await host.receive(settled, from: "a")
        settled["answers"] = host.sequence
        _ = await host.receive(settled, from: "a")
        _ = await host.receive(settled, from: "a")
        #expect(answers == [.content])
        host.documentEnded()
        _ = await host.receive(ready, from: "b")
        settled["state"] = "locked"
        _ = await host.receive(settled, from: "a")
        _ = await host.receive(settled, from: "b")
        #expect(answers == [.content, .locked])
        host.show(as: .retired)
        host.show(as: .visible)
        #expect(!host.isTakingPart)
    }

    @Test func onlyAVisiblePageCanWake() async {
        let host = JournalContinuity(session: "session")
        var wakes = [JournalContinuity.WakeReason]()
        host.onWake = { reason in
            wakes.append(reason)
            return .init(accepted: true, restored: false)
        }
        _ = await host.receive(message("continuity.ready", 1), from: "a")
        host.show(as: .hidden)
        var wake = message("continuity.wake", 2)
        wake["reason"] = "blocked"
        let hidden = await host.receive(wake, from: "a")
        #expect(hidden?["accepted"] as? Bool == false)
        host.show(as: .visible)
        _ = await host.receive(wake, from: "a")
        #expect(wakes.isEmpty)
        wake["sequence"] = 3
        wake["reason"] = "refused"
        let refused = await host.receive(wake, from: "a")
        #expect(refused?["restored"] as? Bool == false)
        #expect(wakes == [.refused])
    }
}
