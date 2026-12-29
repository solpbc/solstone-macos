// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import CoreText
import Foundation
import os
import SolstoneCore

public enum JournalMarkFont {
    static let postScriptName = "Comfortaa-Bold"
    private static let fontSize: CGFloat = 19

    @MainActor
    public private(set) static var isRegistered = false

    @MainActor
    public static func register() {
        guard !isRegistered else { return }
        guard let url = Bundle.module.url(forResource: postScriptName, withExtension: "ttf", subdirectory: "Resources") else {
            Logger.journalMark.error("journal-mark font registration failed: resource missing")
            return
        }

        var registrationError: Unmanaged<CFError>?
        let registered = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &registrationError)
        guard let font = NSFont(name: postScriptName, size: fontSize) else {
            let detail = registrationError
                .map { CFErrorCopyDescription($0.takeRetainedValue()) as String }
                ?? "font probe returned nil"
            Logger.journalMark.error("journal-mark font registration failed: \(detail, privacy: .public)")
            isRegistered = false
            return
        }

        isRegistered = true
        Logger.journalMark.info("journal-mark font registered: name=\(font.fontName, privacy: .public) family=\(font.familyName ?? "<unknown>", privacy: .public) registered=\(registered, privacy: .public)")
    }

    /// The extra room a wrapped title needs between its lines. Vietnamese stacks two marks on a
    /// letter, taller than Comfortaa's own lines allow for. None for any other text.
    public static func lineSpacing(for text: String, size: CGFloat) -> CGFloat {
        let stacks = text.precomposedStringWithCanonicalMapping.unicodeScalars.contains {
            ("\u{1EA0}"..."\u{1EF9}").contains($0)
        }
        return stacks ? (size * 0.19).rounded() : 0
    }
}
