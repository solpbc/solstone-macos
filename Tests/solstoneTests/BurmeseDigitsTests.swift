// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstoneCore
import Testing
@testable import UpdateKit
@testable import solstone

/// Our Burmese text is written with 0-9, and the system formatters default to Myanmar digits.
@Suite("Burmese digits")
struct BurmeseDigitsTests {
    private let burmese = Locale(identifier: "my_MM")
    private let utc = TimeZone(identifier: "UTC")!

    @Test func countsDatesAndTimesUseTheDigitsOfTheTextAroundThem() throws {
        #expect(groupedDecimalNumber(1_234_567, locale: burmese) == "1,234,567")
        #expect(MacPhotosCopy.grouped(9_876, locale: burmese) == "9,876")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let date = try #require(calendar.date(from: DateComponents(year: 2025, month: 12, day: 28)))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 29)))

        let day = monthDayWords(date, now: now, calendar: calendar, language: "my")
        #expect(day.contains("2025") && day.contains("28") && day.contains("ဒီဇင်ဘာ"))

        let taken = try #require(PendingDeviceNotice.displayTimestamp(
            for: "2026-12-28T14:05:00Z", locale: burmese, timeZone: utc
        ))
        #expect(taken.contains("2026") && taken.contains("28") && taken.contains("14:05"))

        let checked = UpdatesCopy(provider: .solstone)
            .lastCheckedRelative(checkedAt: now.addingTimeInterval(-5 * 60), now: now, language: "my")
        #expect(checked.contains("5"))

        for text in [day, taken, checked] {
            #expect(!text.unicodeScalars.contains { (0x1040...0x1049).contains($0.value) }, "\(text)")
        }
    }

    @Test func onlyMyanmarDigitsChange() {
        #expect("၀၁၂၃၄၅၆၇၈၉".latinDigits == "0123456789")
        #expect("လွန်ခဲ့သည့် ၅ မိနစ်".latinDigits == "လွန်ခဲ့သည့် 5 မိနစ်")
        for text in ["1.5 GB", "२८ दिसंबर", "๒๘ ธ.ค.", "12月28日", ""] {
            #expect(text.latinDigits == text)
        }
    }
}
