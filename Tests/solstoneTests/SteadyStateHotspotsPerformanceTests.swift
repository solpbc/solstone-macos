// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
import Testing
@testable import UpdateKit
@testable import solstone

@Suite("Steady-state UI formatters and chunked loopback streaming", .serialized)
struct SteadyStateHotspotsPerformanceTests {

    // MARK: - Formatter Cache Parity

    @Test func cachedFormattersMatchUncachedAcrossLocalesTimeZonesAndCalendars() {
        // 1. Decimal grouping (DesktopShellModel + ScreenshotCopy) across locales.
        for localeID in ["en_US", "de_DE", "ja_JP"] {
            let locale = Locale(identifier: localeID)
            for value in [0, 7, 1_234, 9_876_543] {
                let reference = NumberFormatter()
                reference.numberStyle = .decimal
                reference.usesGroupingSeparator = true
                reference.locale = locale
                let expected = reference.string(from: NSNumber(value: value)) ?? String(value)
                #expect(groupedDecimalNumber(value, locale: locale) == expected)
                #expect(ScreenshotCopy.grouped(value, locale: locale) == expected)
            }
        }

        // 2. unwrittenSegmentName across distinct TimeZones (UTC vs America/Denver).
        let segment = UnwrittenSegment(
            day: "20261108",
            segment: "143000_300"
        )
        for tzID in ["UTC", "America/Denver", "Asia/Tokyo"] {
            let tz = TimeZone(identifier: tzID)!
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            let date = cal.date(from: DateComponents(year: 2026, month: 11, day: 8, hour: 14, minute: 30))!
            let reference = DateFormatter()
            reference.dateStyle = .medium
            reference.timeStyle = .short
            reference.locale = .current
            reference.timeZone = tz
            let expected = reference.string(from: date).lowercased()
            #expect(unwrittenSegmentName(segment, timeZone: tz) == expected)
        }

        // 3. monthDayWords across distinct calendars, time zones, languages, and same-year vs prior-year.
        let now = Date(timeIntervalSince1970: 1_794_000_000) // Nov 2026
        let sameYearDate = Date(timeIntervalSince1970: 1_780_000_000) // May 2026
        let priorYearDate = Date(timeIntervalSince1970: 1_748_000_000) // May 2025
        for (calID, tzID, lang) in [
            (Calendar.Identifier.gregorian, "UTC", "en"),
            (Calendar.Identifier.gregorian, "America/Denver", "de"),
            (Calendar.Identifier.japanese, "Asia/Tokyo", "ja"),
        ] {
            var cal = Calendar(identifier: calID)
            cal.timeZone = TimeZone(identifier: tzID)!
            for targetDate in [sameYearDate, priorYearDate] {
                let ref = DateFormatter()
                ref.calendar = cal
                ref.timeZone = cal.timeZone
                ref.locale = Locale(identifier: lang)
                let sameYear = cal.component(.year, from: targetDate) == cal.component(.year, from: now)
                ref.setLocalizedDateFormatFromTemplate(sameYear ? "MMMMd" : "yMMMMd")
                let expected = lowercaseVoiceDate(ref.string(from: targetDate), locale: ref.locale)
                #expect(monthDayWords(targetDate, now: now, calendar: cal, language: lang) == expected)
            }
        }
        // Indonesian month names keep their capital.
        #expect(monthDayWords(sameYearDate, now: now, calendar: Calendar(identifier: .gregorian), language: "id").contains("Mei"))

        // 4. UpdatesCopy.byteProgress against uncached ByteCountFormatter in Locale.current.
        let copy = UpdatesCopy(provider: .solstone)
        let refByte = ByteCountFormatter()
        refByte.allowedUnits = [.useKB, .useMB, .useGB]
        refByte.countStyle = .file
        refByte.includesUnit = true
        refByte.isAdaptive = true
        let expectedPartial = UpdateKit.MacStrings.macos_updates_downloaded("\(refByte.string(fromByteCount: 2_500_000))")
        #expect(copy.byteProgress(receivedBytes: 2_500_000, totalBytes: nil) == expectedPartial)
        let expectedRatio = UpdateKit.MacStrings.macos_updates_ofdownloaded(
            "\(refByte.string(fromByteCount: 512_000))",
            refByte.string(fromByteCount: 4_096_000)
        )
        #expect(copy.byteProgress(receivedBytes: 512_000, totalBytes: 4_096_000) == expectedRatio)
    }

    // MARK: - Unified Chunked Loopback Streaming

    @Test func chunkedStreamHandlesExactLimitOversizedEarlyAbortNoticeStatusTimeoutCancelAndRedirectRefusal() async throws {
        // 1. Exact limit succeeds; maxBytes + 1 rejects/truncates cleanly across all 3 callers.
        let exactBody = Data(repeating: 0x41, count: 1024)
        let exactSession = makeStreamingTestSession(mode: .chunks(status: 200, chunks: [Data(exactBody.prefix(512)), Data(exactBody.suffix(512))]))
        let (gotData, gotHTTP) = try await BoundedLoopbackClient.execute(
            request: URLRequest(url: URL(string: "http://127.0.0.1:5015/exact")!),
            session: exactSession,
            maxBytes: 1024
        )
        #expect(gotHTTP.statusCode == 200)
        #expect(gotData == exactBody)

        // Multi-chunk oversized stream aborts early (stops loading after crossing maxBytes).
        let oversizedState = StreamingTestProtocol.reset()
        let oversizedSession = makeStreamingTestSession(
            mode: .chunks(
                status: 200,
                chunks: Array(repeating: Data(repeating: 0x42, count: 512), count: 20),
                delayPerChunkMs: 10
            )
        )
        await #expect(throws: BoundedLoopbackClientError.self) {
            _ = try await BoundedLoopbackClient.execute(
                request: URLRequest(url: URL(string: "http://127.0.0.1:5015/oversized")!),
                session: oversizedSession,
                maxBytes: 1024
            )
        }
        // Give URLProtocol a brief beat for stopLoading to fire and assert it aborted before sending all 20 chunks.
        for _ in 0..<30 {
            if oversizedState.stopLoadingCount > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(oversizedState.stopLoadingCount >= 1)
        #expect(oversizedState.chunksSent < 20)

        // 2. LoopbackNoticeTransport preserves HTTP status (404/423/200) with failed == false, bodyTruncated == true.
        for status in [404, 423, 200] {
            let noticeSession = makeStreamingTestSession(
                mode: .chunks(status: status, chunks: [Data(repeating: 0x43, count: 70_000)])
            )
            let transport = await LoopbackNoticeTransport(session: noticeSession)
            let result = await transport.get(URLRequest(url: URL(string: "http://127.0.0.1:5015/api/notifications/1")!))
            #expect(result.status == status)
            #expect(result.failed == false)
            #expect(result.bodyTruncated == true)
            #expect(result.body.isEmpty)
        }

        // 3. UploadClient.tileBlob uses chunked streaming and rejects oversized bodies cleanly.
        StreamingTestProtocol.configure(
            .chunks(status: 200, chunks: [Data(repeating: 0x55, count: 600), Data(repeating: 0x55, count: 600)])
        )
        let blobConfig = BoundedLoopbackClient.makeSessionConfiguration(
            additionalProtocolClasses: [StreamingTestProtocol.self]
        )
        let client = UploadClient(sessionConfiguration: blobConfig)
        await #expect(throws: UploadError.invalidResponse) {
            _ = try await client.tileBlob(
                serverURL: "http://127.0.0.1:5015",
                cid: "bafkreie2grvv6epokcwlxyj3dexqf2hkhuwxop2pg4p7koagzmg3frn4xi",
                maxBytes: 1024
            )
        }

        // 4. withTaskDeadline timeout cancels underlying URLSessionDataTask (stopLoading called).
        let hangState = StreamingTestProtocol.reset()
        let hangSession = makeStreamingTestSession(mode: .hang)
        await #expect(throws: BoundedLoopbackClientError.timedOut) {
            _ = try await BoundedLoopbackClient.execute(
                request: URLRequest(url: URL(string: "http://127.0.0.1:5015/hang")!),
                session: hangSession,
                deadline: .milliseconds(80)
            )
        }
        for _ in 0..<30 {
            if hangState.stopLoadingCount > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(hangState.stopLoadingCount >= 1)

        // 5. Non-HTTPURLResponse throws .invalidResponse.
        let nonHTTPSession = makeStreamingTestSession(mode: .nonHTTP)
        await #expect(throws: BoundedLoopbackClientError.invalidResponse) {
            _ = try await BoundedLoopbackClient.execute(
                request: URLRequest(url: URL(string: "http://127.0.0.1:5015/non-http")!),
                session: nonHTTPSession
            )
        }

        // 6. HTTP 302 redirect is refused with 1 request even when caller's URLSession has NO redirect delegate.
        let redirectState = StreamingTestProtocol.reset()
        let redirectConfig = URLSessionConfiguration.ephemeral
        redirectConfig.protocolClasses = [StreamingTestProtocol.self]
        let noDelegateSession = URLSession(configuration: redirectConfig)
        StreamingTestProtocol.configure(.redirect(status: 302, location: "http://127.0.0.1:5015/other"))
        let (_, redirectHTTP) = try await BoundedLoopbackClient.execute(
            request: URLRequest(url: URL(string: "http://127.0.0.1:5015/start")!),
            session: noDelegateSession
        )
        #expect(redirectHTTP.statusCode == 302)
        #expect(redirectState.requestCount == 1)
    }

    private func makeStreamingTestSession(mode: StreamingTestProtocol.Mode) -> URLSession {
        StreamingTestProtocol.configure(mode)
        let config = BoundedLoopbackClient.makeSessionConfiguration(
            additionalProtocolClasses: [StreamingTestProtocol.self]
        )
        return BoundedLoopbackClient.makeSession(configuration: config)
    }
}

private final class StreamingTestState: @unchecked Sendable {
    private let lock = NSLock()
    private var _requestCount = 0
    private var _chunksSent = 0
    private var _stopLoadingCount = 0

    var requestCount: Int { lock.withLock { _requestCount } }
    var chunksSent: Int { lock.withLock { _chunksSent } }
    var stopLoadingCount: Int { lock.withLock { _stopLoadingCount } }

    func recordRequest() { lock.withLock { _requestCount += 1 } }
    func recordChunk() { lock.withLock { _chunksSent += 1 } }
    func recordStopLoading() { lock.withLock { _stopLoadingCount += 1 } }
}

private final class StreamingTestProtocol: URLProtocol, @unchecked Sendable {
    enum Mode: Sendable {
        case chunks(status: Int, chunks: [Data], delayPerChunkMs: Int = 0)
        case hang
        case nonHTTP
        case redirect(status: Int, location: String)
    }

    private static let shared = OSAllocatedUnfairLock(initialState: (mode: Mode.hang, state: StreamingTestState()))

    private let stopFlag = OSAllocatedUnfairLock(initialState: false)

    @discardableResult
    static func reset() -> StreamingTestState {
        shared.withLock { box in
            let next = StreamingTestState()
            box.state = next
            return next
        }
    }

    static func configure(_ mode: Mode) {
        shared.withLock { box in
            box.mode = mode
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (mode, state) = Self.shared.withLock { ($0.mode, $0.state) }
        state.recordRequest()
        guard let url = request.url else { return }

        switch mode {
        case .nonHTTP:
            let response = URLResponse(url: url, mimeType: "application/octet-stream", expectedContentLength: 0, textEncodingName: nil)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)

        case .redirect(let status, let location):
            let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": location]
            )!
            let redirectReq = URLRequest(url: URL(string: location)!)
            client?.urlProtocol(self, wasRedirectedTo: redirectReq, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)

        case .hang:
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

        case .chunks(let status, let chunks, let delayMs):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                for chunk in chunks {
                    if self.stopFlag.withLock({ $0 }) { return }
                    state.recordChunk()
                    self.client?.urlProtocol(self, didLoad: chunk)
                    if delayMs > 0 {
                        usleep(useconds_t(delayMs * 1000))
                    }
                }
                if self.stopFlag.withLock({ $0 }) { return }
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    override func stopLoading() {
        stopFlag.withLock { $0 = true }
        let state = Self.shared.withLock { $0.state }
        state.recordStopLoading()
    }
}
