// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import JournalMarkKit

@Suite("JournalMarkAccessibility")
struct JournalMarkAccessibilityTests {
    @Test func spokenValueUsesDecodedColorName() {
        let mark = Self.mark(color1: "amber", color2: "lime")
        #expect(JournalMarkAccessibility.spokenValue(mark: mark) == "amber, lime, afoot, unfixed")
        #expect(JournalMarkAccessibility.spokenValue(mark: .uiTestSample) == "amber, lime, afoot, unfixed")
    }

    @Test func spokenValueFallsBackToWordsOnlyWhenColorNameAbsent() {
        let markBothNil = Self.mark(color1: nil, color2: nil)
        #expect(JournalMarkAccessibility.spokenValue(mark: markBothNil) == "afoot, unfixed")
        #expect(!JournalMarkAccessibility.spokenValue(mark: markBothNil).contains("bug"))
        #expect(!JournalMarkAccessibility.spokenValue(mark: markBothNil).contains("gem"))
        let markOneNil = Self.mark(color1: "amber", color2: nil)
        #expect(JournalMarkAccessibility.spokenValue(mark: markOneNil) == "afoot, unfixed")
        let markBlank = Self.mark(color1: "  ", color2: "lime")
        #expect(JournalMarkAccessibility.spokenValue(mark: markBlank) == "afoot, unfixed")
    }

    @Test func spokenValueForNilIsGeneric() {
        #expect(JournalMarkAccessibility.spokenValue(mark: nil) == "your journal, not set up yet")
        #expect(JournalMarkGeneric.spokenValue == "your journal, not set up yet")
        #expect(JournalMarkGeneric.words == ["your", "journal"])
        #expect(!JournalMarkAccessibility.spokenValue(mark: nil).contains("bug"))
        #expect(!JournalMarkAccessibility.spokenValue(mark: nil).contains("gem"))
    }

    @Test func everyLanguagePutsTheTwoWordsInItsOwnOrder() throws {
        let localizations = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JournalMarkKit/Localization")
        let key = "m" + "macos.journalmarkgeneric.yourjournal".utf8.map { String(format: "%02x", $0) }.joined()
        var words: [String: [String]] = [:]
        for folder in try FileManager.default.contentsOfDirectory(at: localizations, includingPropertiesForKeys: nil)
        where folder.pathExtension == "lproj" {
            let table = try #require(NSDictionary(contentsOf: folder.appendingPathComponent("Mac.strings")) as? [String: String])
            let language = folder.deletingPathExtension().lastPathComponent
            words[language] = JournalMarkGeneric.pair(from: try #require(table[key], "\(language)"))
        }
        for (language, pair) in words {
            #expect(pair.count == 2 && pair.allSatisfy { !$0.isEmpty }, "\(language)")
        }
        #expect(words["en-US"] == ["your", "journal"])
        #expect(words["th"]?.first == "journal")
    }

    @Test func everyLanguageOrdersTheNotPresentedPhrase() throws {
        let localizations = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JournalMarkKit/Localization")
        let key = "m" + "macos.journalmarkgeneric.notpresented".utf8.map { String(format: "%02x", $0) }.joined()
        var words: [String: [String]] = [:]
        for folder in try FileManager.default.contentsOfDirectory(at: localizations, includingPropertiesForKeys: nil)
        where folder.pathExtension == "lproj" {
            let table = try #require(NSDictionary(contentsOf: folder.appendingPathComponent("Mac.strings")) as? [String: String])
            let language = folder.deletingPathExtension().lastPathComponent
            words[language] = JournalMarkGeneric.pair(from: try #require(table[key], "\(language)"))
        }
        #expect(words.count > 1)
        for (language, pair) in words {
            #expect(pair.count == 2 && pair.allSatisfy { !$0.isEmpty }, "\(language)")
        }
        #expect(words["en-US"] == ["not", "presented"])
    }

    @Test func aPendingReadIsNotSpokenAsNotSetUp() {
        let pending = JournalMarkAccessibility.spokenValue(mark: nil, isReadPending: true)
        #expect(pending == JournalMarkGeneric.readPendingSpokenValue)
        #expect(pending != JournalMarkGeneric.spokenValue)
        #expect(JournalMarkAccessibility.spokenValue(mark: .uiTestSample, isReadPending: true)
            == JournalMarkAccessibility.spokenValue(mark: .uiTestSample))
    }

    @Test func slotAndUnavailableProperties() {
        #expect(JournalMarkSlot.join(["afoot", "unfixed"]) == "afoot\u{00B7}unfixed")
        #expect(JournalMarkSlot.join(["one"]) == "one")
        #expect(JournalMarkSlot.join([]) == "")
        #expect(JournalMarkUnavailable.words == ["mark", "unavailable"])
        #expect(JournalMarkUnavailable.slot == "mark\u{00B7}unavailable")
        #expect(JournalMarkUnavailable.accessibleName == "your journal's mark, unavailable right now")
    }

    @Test func spokenLabelAppliesOnlyToConfirmedTwoWordMarks() {
        #expect(JournalMarkAccessibility.spokenLabel(mark: .uiTestSample, isConfirmed: true) == UICopy.JOURNAL_MARK_CONFIRMED_LINE)
        #expect(JournalMarkAccessibility.spokenLabel(mark: .uiTestSample, isConfirmed: false) == nil)
        #expect(JournalMarkAccessibility.spokenLabel(mark: nil, isConfirmed: false) == nil)
        #expect(JournalMarkAccessibility.spokenLabel(mark: nil, isConfirmed: true) == nil)
        let shortMark = Self.mark(color1: "amber", color2: "lime", words: ["afoot"])
        #expect(JournalMarkAccessibility.spokenLabel(mark: shortMark, isConfirmed: true) == nil)
        let emptyMark = Self.mark(color1: "amber", color2: "lime", words: [])
        #expect(JournalMarkAccessibility.spokenLabel(mark: emptyMark, isConfirmed: true) == nil)
    }

    @MainActor
    @Test func journalMarkViewWiresSpokenValueAndConfirmedLabel() throws {
        _ = NSApplication.shared

        // Visual height check: confirmed real marks show the confirmation line; generic marks never do,
        // even when a caller passes `isConfirmed: true`.
        func cardHeight(_ view: JournalMarkView) -> CGFloat {
            NSHostingView(rootView: view.frame(width: 260)).fittingSize.height
        }
        let confirmedHeight = cardHeight(JournalMarkView(mark: .uiTestSample, isConfirmed: true))
        let unconfirmedHeight = cardHeight(JournalMarkView(mark: .uiTestSample, isConfirmed: false))
        let genericConfirmedHeight = cardHeight(JournalMarkView(mark: nil, isConfirmed: true))
        let genericUnconfirmedHeight = cardHeight(JournalMarkView(mark: nil, isConfirmed: false))
        #expect(confirmedHeight > unconfirmedHeight)
        #expect(genericConfirmedHeight == genericUnconfirmedHeight)

        // Headless swiftpm-testing-helper does not materialize SwiftUI AX children via NSHostingView,
        // so guard the accessibility modifier order on JournalMarkView.body directly.
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JournalMarkKit/JournalMark.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        let ignoreRange = try #require(source.range(of: ".accessibilityElement(children: .ignore)"))
        let valueRange = try #require(
            source.range(of: ".accessibilityValue(JournalMarkAccessibility.spokenValue(mark: self.mark, isReadPending: self.isReadPending))")
        )
        let labelRange = try #require(
            source.range(of: ".accessibilityOptionalLabel(JournalMarkAccessibility.spokenLabel(mark: self.mark, isConfirmed: self.isConfirmed))")
        )
        let traitRange = try #require(source.range(of: ".accessibilityAddTraits(.isStaticText)"))
        #expect(ignoreRange.upperBound < valueRange.lowerBound)
        #expect(ignoreRange.upperBound < labelRange.lowerBound)
        #expect(ignoreRange.upperBound < traitRange.lowerBound)
        #expect(source.contains(".accessibilityLabel(Text(verbatim: label))"))
    }

    private static func mark(color1: String?, color2: String?, words: [String] = ["afoot", "unfixed"]) -> JournalMark {
        JournalMark(
            icon1: JournalMark.Icon(
                name: "bug",
                color: JournalMark.MarkColor(hex: "#f59e0b", name: color1),
                rot: 0,
                svg: #"<path d="M0 0" />"#
            ),
            icon2: JournalMark.Icon(
                name: "gem",
                color: JournalMark.MarkColor(hex: "#84cc16", name: color2),
                rot: 45,
                svg: #"<path d="M0 0" />"#
            ),
            words: words
        )
    }
}
