// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

public extension String {
    /// Our Burmese is written with 0-9, but the system formatters write Myanmar digits for it.
    /// Apply this to what a formatter returns, never to text the owner wrote. Every other
    /// language comes back unchanged.
    var latinDigits: String {
        String(String.UnicodeScalarView(unicodeScalars.map { scalar in
            guard (0x1040...0x1049).contains(scalar.value) else { return scalar }
            return Unicode.Scalar(UInt8(scalar.value - 0x1040) + 0x30)
        }))
    }
}
