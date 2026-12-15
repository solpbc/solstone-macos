// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

public enum SiteRule: Sendable {
    public static let SECOND_LEVELS: Set<String> = [
        "co", "com", "org", "net", "ac", "gov", "edu", "ne", "or", "go"
    ]

    private static let leadingWildcardRegex = try! NSRegularExpression(
        pattern: #"^(https?:\/\/)?(?:\*|%2a)\."#,
        options: .caseInsensitive
    )
    private static let httpSchemePrefixRegex = try! NSRegularExpression(
        pattern: #"^https?:\/\/"#,
        options: .caseInsensitive
    )
    private static let bracketedIPv6Regex = try! NSRegularExpression(
        pattern: #"^\[[0-9a-f:.]+\]$"#,
        options: .caseInsensitive
    )
    private static let plainHostnameRegex = try! NSRegularExpression(
        pattern: #"^[a-z0-9-]+(?:\.[a-z0-9-]+)*$"#,
        options: .caseInsensitive
    )
    private static let dottedIPv4Regex = try! NSRegularExpression(
        pattern: #"^(?:\d{1,3}\.){3}\d{1,3}$"#
    )

    /// Ports `excludedHostname` from hosts.js.
    /// Returns canonical stored host, or nil if invalid.
    public static func storedHost(_ raw: String) -> String? {
        var input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.isEmpty { return nil }

        // Strip leading wildcards like *. or %2a.
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        input = leadingWildcardRegex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "$1")

        if input.isEmpty || input.contains(where: { $0.isWhitespace }) {
            return nil
        }

        let urlString: String
        if httpSchemePrefixRegex.firstMatch(in: input, options: [], range: NSRange(input.startIndex..<input.endIndex, in: input)) != nil {
            urlString = input
        } else {
            urlString = "https://" + input
        }

        guard let components = URLComponents(string: urlString),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.user == nil,
              components.password == nil else {
            return nil
        }

        // Use Foundation URL host or components percent-encoded host for raw host extraction
        guard let rawHost = components.host, !rawHost.isEmpty else {
            return nil
        }

        // Bracketed IPv6 literal check
        let isBracketedIPv6 = rawHost.hasPrefix("[") && rawHost.hasSuffix("]")
        let hostnameToClean: String
        if isBracketedIPv6 {
            hostnameToClean = rawHost
        } else if let url = URL(string: urlString), let uHost = url.host {
            // URL(string:) converts IDNA to ASCII punycode (e.g. bücher.de -> xn--bcher-kva.de)
            hostnameToClean = uHost
        } else {
            hostnameToClean = rawHost
        }

        let host = siteHostname(hostnameToClean)

        if bracketedIPv6Regex.firstMatch(in: host, options: [], range: NSRange(host.startIndex..<host.endIndex, in: host)) != nil {
            return host.lowercased()
        }

        // Browsers open hosts with an underscore, so one can be left out.
        let underscoreSanitized = host.replacingOccurrences(of: "_", with: "-")
        return isPlainHostname(underscoreSanitized) ? host : nil
    }

    /// Ports `siteHostname` from hosts.js.
    public static func siteHostname(_ hostname: String) -> String {
        var host = hostname.lowercased()
        if host.hasPrefix("*.") {
            host.removeFirst(2)
        }
        while host.hasPrefix(".") {
            host.removeFirst()
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }

        if host.hasPrefix("www.") {
            let candidate = String(host.dropFirst(4))
            if registrableLooking(candidate) {
                return candidate
            }
        }
        return host
    }

    /// Ports `registrableLooking` from hosts.js.
    public static func registrableLooking(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if labels.count == 2 {
            return labels.allSatisfy { !$0.isEmpty }
        }
        if labels.count == 3 && labels.allSatisfy({ !$0.isEmpty }) && labels[2].count == 2 && SECOND_LEVELS.contains(String(labels[1])) {
            return true
        }
        return false
    }

    /// Ports `isPlainHostname` from hosts.js.
    public static func isPlainHostname(_ hostname: String) -> Bool {
        if isDottedIPv4(hostname) { return true }
        return plainHostnameRegex.firstMatch(in: hostname, options: [], range: NSRange(hostname.startIndex..<hostname.endIndex, in: hostname)) != nil
    }

    /// Ports `isLocalHostname` from hosts.js.
    public static func isLocalHostname(_ hostname: String) -> Bool {
        let host = hostname.lowercased()
        return host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || isDottedIPv4(host)
    }

    private static func isDottedIPv4(_ host: String) -> Bool {
        guard dottedIPv4Regex.firstMatch(in: host, options: [], range: NSRange(host.startIndex..<host.endIndex, in: host)) != nil else {
            return false
        }
        let parts = host.split(separator: ".")
        guard parts.count == 4 else { return false }
        for part in parts {
            guard let n = Int(part), n >= 0, n <= 255 else { return false }
        }
        return true
    }

    /// Ports `coversSubdomains` from hosts.js.
    public static func coversSubdomains(_ hostname: String) -> Bool {
        let host = hostname.lowercased()
        return host.contains(".") && !isLocalHostname(host) && isPlainHostname(host.replacingOccurrences(of: "_", with: "-"))
    }

    /// Ports `hostCovers` from hosts.js.
    public static func covers(siteHost: String, host: String) -> Bool {
        let site = siteHost.lowercased()
        let h = host.lowercased()
        if site.isEmpty || h.isEmpty { return false }
        return h == site || (coversSubdomains(site) && h.hasSuffix(".\(site)"))
    }

    public static func covers(sites: [String], host: String) -> Bool {
        sites.contains { covers(siteHost: $0, host: host) }
    }

    /// Read-side normalizer.
    /// Unwraps one blob: or view-source: wrapper when inner text is http: or https:.
    /// Lowercases, drops port, drops one trailing dot, IDNA to ASCII, brackets IPv6.
    /// Does not strip www.
    public static func normalizeReadHost(_ input: String) -> String? {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return nil }

        // Firefox's Reader View names the page it shows in its `url` parameter. It unwraps once:
        // a Reader View address inside another reads as no host.
        if isReaderViewURL(raw) {
            guard let inner = readerViewInnerURL(raw), !isReaderViewURL(inner) else { return nil }
            raw = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Unwrap one blob:, view-source:, or filesystem: wrapper if inner URL is http: or https:
        if raw.hasPrefix("blob:") {
            let inner = String(raw.dropFirst(5))
            if inner.hasPrefix("http://") || inner.hasPrefix("https://") {
                raw = inner
            } else {
                return nil
            }
        } else if raw.hasPrefix("view-source:") {
            let inner = String(raw.dropFirst(12))
            if inner.hasPrefix("http://") || inner.hasPrefix("https://") {
                raw = inner
            } else {
                return nil
            }
        } else if raw.hasPrefix("filesystem:") {
            let inner = String(raw.dropFirst(11))
            if inner.hasPrefix("http://") || inner.hasPrefix("https://") {
                raw = inner
            } else {
                return nil
            }
        }

        guard let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }

        guard let rawHost = components.host, !rawHost.isEmpty else {
            return nil
        }

        // Bracket IPv6 host if needed
        var host: String
        if rawHost.contains(":") && !rawHost.hasPrefix("[") {
            host = "[\(rawHost)]"
        } else if let url = URL(string: raw), let uHost = url.host {
            // URL(string:) converts IDNA to ASCII punycode (e.g. bücher.de -> xn--bcher-kva.de)
            if uHost.contains(":") && !uHost.hasPrefix("[") {
                host = "[\(uHost)]"
            } else {
                host = uHost
            }
        } else {
            host = rawHost
        }

        host = host.lowercased()
        if host.hasSuffix(".") {
            host.removeLast()
        }

        return host.isEmpty ? nil : host
    }

    /// `about:reader`, with or without a query or fragment.
    public static func isReaderViewURL(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        guard lower.hasPrefix("about:reader") else { return false }
        let rest = lower.dropFirst("about:reader".count)
        return rest.isEmpty || rest.hasPrefix("?") || rest.hasPrefix("#")
    }

    /// The page a Reader View address shows: its one `url` parameter, percent-decoded. Nil when it
    /// is missing, empty, given more than once, or the address doesn't parse.
    public static func readerViewInnerURL(_ raw: String) -> String? {
        guard isReaderViewURL(raw),
              let components = URLComponents(string: raw),
              components.scheme?.lowercased() == "about",
              components.path.lowercased() == "reader" else { return nil }
        let values = (components.queryItems ?? []).filter { $0.name == "url" }
        guard values.count == 1, let value = values[0].value, !value.isEmpty else { return nil }
        return value
    }
}
