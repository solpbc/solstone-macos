// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Darwin
import Foundation
import SolstoneSPL
import Testing
import WebKit
@testable import solstone

@Suite("JournalWindow Downloads Policy")
@MainActor
struct JournalWindowDownloadsPolicyTests {
    @Test func blobOriginParsesJournalOriginsAndRejectsAdversarialForms() {
        let loopback = JournalWindowOrigin(url: URL(string: "http://127.0.0.1:54321/")!)
        let httpsDefault = JournalWindowOrigin(url: URL(string: "https://journal.example/")!)
        let ipv6 = JournalWindowOrigin(url: URL(string: "http://[::1]:54321/")!)

        #expect(JournalWindowOrigin(blobURL: URL(string: "blob:http://127.0.0.1:54321/550e8400-e29b-41d4-a716-446655440000")!) == loopback)
        #expect(JournalWindowOrigin(blobURL: URL(string: "BLOB:HTTPS://JOURNAL.EXAMPLE:443/550e8400-e29b-41d4-a716-446655440000")!) == httpsDefault)
        let ipv6Raw = URL(string: "blob:http://[::1]:54321/550e8400-e29b-41d4-a716-446655440000")!
        #expect(JournalWindowOrigin(blobURL: ipv6Raw) == ipv6)
        #expect(JournalWindowOrigin(blobURL: URL(string: "blob:http://%5B::1%5D:54321/550e8400-e29b-41d4-a716-446655440000")!) == ipv6)
        #expect(JournalWindowOrigin(blobURL: URL(string: "blob:https://[::1]:443/550e8400-e29b-41d4-a716-446655440000")!)
            == JournalWindowOrigin(url: URL(string: "https://[::1]/")!))

        let rejected = [
            "http://127.0.0.1:54321/not-a-blob",
            "blob:",
            "blob:null/550e8400-e29b-41d4-a716-446655440000",
            "blob:http://user:pass@127.0.0.1:54321/uuid",
            "blob:http://127.0.0.1:54321@evil.example/uuid",
            "blob:http%3a//%5b::1?x=%5d/uuid",
            "blob:blob:http://127.0.0.1:54321/uuid",
            "blob:file:///etc/passwd",
            "blob:javascript:alert(1)",
            "blob://http://127.0.0.1:54321/uuid",
        ]
        for raw in rejected {
            let url = URL(string: raw)!
            #expect(JournalWindowOrigin(blobURL: url) == nil, "expected nil for \(raw)")
        }
    }

    @Test func navigationActionPolicyCoversAllDownloadAndBlobShapes() {
        let base = URL(string: "http://127.0.0.1:54321")!

        // Journal HTTP & blob downloads in main frame, nil target, and subframe -> .download.
        let allowedDownloads: [(String, Bool?, Bool, Bool)] = [
            ("http://127.0.0.1:54321/app/agents/api/lan-door/ca.pem", true, false, true),
            ("http://127.0.0.1:54321/app/agents/api/lan-door/ca.pem", nil, true, true),
            ("http://127.0.0.1:54321/app/agents/api/lan-door/ca.pem", false, false, true),
            ("blob:http://127.0.0.1:54321/550e8400-e29b-41d4-a716-446655440000", true, false, true),
            ("blob:http://127.0.0.1:54321/550e8400-e29b-41d4-a716-446655440000", nil, true, true),
            ("blob:http://127.0.0.1:54321/550e8400-e29b-41d4-a716-446655440000", true, false, false),
            ("blob:http://127.0.0.1:54321/550e8400-e29b-41d4-a716-446655440000", nil, true, false),
        ]
        for (raw, mainFrame, targetNil, performDownload) in allowedDownloads {
            let decision = JournalWindowPolicy.decideNavigationAction(JournalWindowNavigationPolicyInput(
                requestURL: URL(string: raw)!,
                targetFrameIsMainFrame: mainFrame,
                targetFrameIsNil: targetNil,
                shouldPerformDownload: performDownload,
                currentBaseURL: base
            ))
            #expect(decision == .download, "expected .download for \(raw)")
        }

        // Off-origin downloads, off-origin blobs, opaque blobs, data/file downloads -> .cancel (never external).
        let refused: [(String, Bool?, Bool, Bool, Bool)] = [
            ("http://127.0.0.1:9999/ca.pem", true, false, true, false),
            ("https://outside.example/payload.bin", true, false, true, false),
            ("https://outside.example/payload.bin", false, false, true, false),
            ("https://outside.example/payload.bin", nil, true, true, false),
            ("blob:http://127.0.0.1:9999/uuid", true, false, true, false),
            ("blob:http://127.0.0.1:9999/uuid", true, false, false, false),
            ("blob:https://outside.example/uuid", true, false, true, false),
            ("blob:https://outside.example/uuid", true, false, false, false),
            ("blob:null/uuid", true, false, true, false),
            ("blob:null/uuid", true, false, false, false),
            ("data:text/plain;base64,aGVsbG8=", true, false, true, false),
            ("file:///etc/passwd", true, false, true, false),
            ("http://127.0.0.1:54321/ca.pem", true, false, true, true), // linkDown
            ("blob:http://127.0.0.1:54321/uuid", true, false, true, true), // linkDown
            ("blob:http://127.0.0.1:54321/uuid", true, false, false, true), // linkDown
        ]
        for (raw, mainFrame, targetNil, performDownload, linkDown) in refused {
            let decision = JournalWindowPolicy.decideNavigationAction(JournalWindowNavigationPolicyInput(
                requestURL: URL(string: raw)!,
                targetFrameIsMainFrame: mainFrame,
                targetFrameIsNil: targetNil,
                shouldPerformDownload: performDownload,
                currentBaseURL: base,
                isLinkDown: linkDown
            ))
            #expect(decision == .cancel, "expected .cancel for \(raw) linkDown=\(linkDown)")
        }

        // No active base URL -> refuse downloads.
        #expect(JournalWindowPolicy.decideNavigationAction(JournalWindowNavigationPolicyInput(
            requestURL: URL(string: "blob:http://127.0.0.1:54321/uuid")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: true,
            currentBaseURL: nil
        )) == .cancel)
    }

    @Test func navigationResponsePolicyDistinguishesAttachmentAndOrigin() {
        let base = URL(string: "http://127.0.0.1:54321")!
        let journalURL = URL(string: "http://127.0.0.1:54321/app/transcripts/api/item/original")!
        let foreignURL = URL(string: "https://outside.example/item")!

        #expect(JournalWindowPolicy.decideNavigationResponse(
            canShowMIMEType: true,
            responseURL: journalURL,
            contentDisposition: nil,
            currentBaseURL: base
        ) == .allow)
        #expect(JournalWindowPolicy.decideNavigationResponse(
            canShowMIMEType: true,
            responseURL: journalURL,
            contentDisposition: "inline; filename=\"preview.png\"",
            currentBaseURL: base
        ) == .allow)
        #expect(JournalWindowPolicy.decideNavigationResponse(
            canShowMIMEType: true,
            responseURL: journalURL,
            contentDisposition: "attachment; filename=\"notes.txt\"",
            currentBaseURL: base
        ) == .download)
        #expect(JournalWindowPolicy.decideNavigationResponse(
            canShowMIMEType: true,
            responseURL: journalURL,
            contentDisposition: "ATTACHMENT",
            currentBaseURL: base
        ) == .download)
        #expect(JournalWindowPolicy.decideNavigationResponse(
            canShowMIMEType: true,
            responseURL: foreignURL,
            contentDisposition: "attachment; filename=\"evil.txt\"",
            currentBaseURL: base
        ) == .cancel)
        #expect(JournalWindowPolicy.decideNavigationResponse(
            canShowMIMEType: false,
            responseURL: journalURL,
            contentDisposition: nil,
            currentBaseURL: base,
            isLinkDown: true
        ) == .cancel)
    }

    @Test func seamDownloadActionLeavesSessionLoadedAndResponseDownloadRestoresDestination() async {
        var opened: [URL] = []
        let base = "http://127.0.0.1:54321"
        let session = JournalWindowSession(resolveHomeBase: { .url(base) })
        let seam = JournalWindowWebViewSeam(session: session, openExternalURL: { opened.append($0); return true })
        let health = JournalWindowDestination(path: "/app/health")!
        let command = await session.open(destination: health)!
        let nav = NSObject()
        seam.registerAppInitiatedLoad(navigation: nav, generation: command.generation)
        seam.didCommit(navigation: nav, committedDocumentURL: command.url)
        seam.didFinish(navigation: nav)
        let loadedGeneration = session.generation

        let actionResult = seam.decideNavigationAction(
            requestURL: URL(string: "blob:http://127.0.0.1:54321/550e8400-e29b-41d4-a716-446655440000")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: true,
            isUserInitiated: true
        )
        #expect(actionResult == .download)
        #expect(session.state == .loaded)
        #expect(session.generation == loadedGeneration)
        #expect(session.destination == health)
        #expect(opened.isEmpty)

        // A main-frame link without `download` attribute that becomes a response download
        // must restore the committed destination rather than sticking on the download route.
        let linkNav = seam.decideNavigationAction(
            requestURL: URL(string: "\(base)/app/agents/api/lan-door/ca.pem")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: true
        )
        #expect(linkNav == .allow)
        let respDecision = seam.decideNavigationResponse(
            canShowMIMEType: false,
            responseURL: URL(string: "\(base)/app/agents/api/lan-door/ca.pem")!,
            contentDisposition: "attachment; filename=\"solstone-lan-ca.pem\"",
            isForMainFrame: true
        )
        #expect(respDecision == .download)
        #expect(session.destination == health)
    }

    @Test func sanitizeFilenameKeepsSafeNamesAndReplacesUnsafeOnes() {
        #expect(JournalWindowDownloads.sanitizeFilename("solstone-logs-2026-11-29T150000.txt") == "solstone-logs-2026-11-29T150000.txt")
        #expect(JournalWindowDownloads.sanitizeFilename("journal-recovery-key.txt") == "journal-recovery-key.txt")
        #expect(JournalWindowDownloads.sanitizeFilename("solstone-lan-ca.pem") == "solstone-lan-ca.pem")
        #expect(JournalWindowDownloads.sanitizeFilename("dir/nested.txt") == "nested.txt")
        #expect(JournalWindowDownloads.sanitizeFilename("Fwd: invoice.pdf") == "Fwd- invoice.pdf")
        #expect(JournalWindowDownloads.sanitizeFilename("bad:name") == "bad-name")
        #expect(JournalWindowDownloads.sanitizeFilename("") == "download")
        #expect(JournalWindowDownloads.sanitizeFilename(".hidden") == "download")
        #expect(JournalWindowDownloads.sanitizeFilename("..") == "download")
        #expect(JournalWindowDownloads.sanitizeFilename("/") == "download")
        #expect(JournalWindowDownloads.sanitizeFilename("bad\nname") == "download")
    }
}

@Suite("JournalWindow Downloads WebKit", .serialized)
@MainActor
struct JournalWindowDownloadsWebKitTests {
    @Test func allJournalDownloadShapesSaveBytesAndRefuseOtherOrigins() async throws {
        let foreignServer = try LocalDownloadServer(requireCapabilityCookie: false)
        defer { foreignServer.stop() }
        let journalServer = try LocalDownloadServer(
            requireCapabilityCookie: true,
            foreignOrigin: foreignServer.baseURL.absoluteString
        )
        defer { journalServer.stop() }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("journal-window-downloads-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = DownloadTestRecorder(tempDir: tempDir)
        let session = JournalWindowSession(resolveHomeBase: { .url(journalServer.baseURL.absoluteString) })
        let coordinator = JournalWebView.Coordinator(
            session: session,
            openExternalURL: { url in state.openedExternal.append(url); return true },
            downloadSavePanel: { suggested, _, _ in
                state.suggestedNames.append(suggested)
                if state.panelDelayMilliseconds > 0 {
                    try? await Task.sleep(for: .milliseconds(state.panelDelayMilliseconds))
                }
                if state.cancelNextPanel {
                    state.cancelNextPanel = false
                    return nil
                }
                if let explicit = state.nextDestination {
                    state.nextDestination = nil
                    return explicit
                }
                return tempDir.appendingPathComponent(suggested)
            },
            onDownloadCompletion: { event in
                state.completions.append(event)
            }
        )
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let config = JournalWebView.makeConfiguration(dataStore: dataStore)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), configuration: config)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = webView
        defer {
            coordinator.tearDown()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            window.close()
        }

        let command = try #require(await session.open(destination: .root))
        coordinator.loadAfterCapabilityCookie(command, webView: webView)
        try await waitUntil("page loaded") { session.state == .loaded }

        // 1. Service logs export (health.js exact shape: Blob + synchronous URL.revokeObjectURL + slow save panel).
        state.panelDelayMilliseconds = 300
        _ = try await webView.evaluateJavaScript("window.triggerLogExport()")
        try await waitUntil("log export finished") { state.completions.count == 1 }
        #expect(state.suggestedNames.last == "solstone-logs-2026-11-29T150000.txt")
        let logURL = tempDir.appendingPathComponent("solstone-logs-2026-11-29T150000.txt")
        #expect(state.completions.last == .finished(logURL))
        #expect(try String(contentsOf: logURL, encoding: .utf8) == "line 1\nline 2\n")
        #expect(session.state == .loaded)
        #expect(state.openedExternal.isEmpty)

        // 2. Backup recovery key (backup.js fallback shape: File + blob URL + delayed revoke after 1000ms).
        state.panelDelayMilliseconds = 0
        _ = try await webView.evaluateJavaScript("window.triggerRecoveryKeyBlob()")
        try await waitUntil("recovery key finished") { state.completions.count == 2 }
        #expect(state.suggestedNames.last == "journal-recovery-key.txt")
        let keyURL = tempDir.appendingPathComponent("journal-recovery-key.txt")
        #expect(state.completions.last == .finished(keyURL))
        #expect(try String(contentsOf: keyURL, encoding: .utf8) == "alpha beta gamma delta\n")

        // 3. LAN door CA certificate (<a download="solstone-lan-ca.pem"> over HTTP with loopback capability cookie).
        _ = try await webView.evaluateJavaScript("document.getElementById('dl-ca').click()")
        try await waitUntil("CA cert finished") { state.completions.count == 3 }
        #expect(state.suggestedNames.last == "solstone-lan-ca.pem")
        let caURL = tempDir.appendingPathComponent("solstone-lan-ca.pem")
        #expect(state.completions.last == .finished(caURL))
        #expect(try String(contentsOf: caURL, encoding: .utf8) == "-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----\n")
        #expect(journalServer.sawCapabilityCookie(on: "/app/agents/api/lan-door/ca.pem"))

        // 4. Quarantined import (<a download=""> with filename from Content-Disposition).
        _ = try await webView.evaluateJavaScript("document.getElementById('dl-quarantined').click()")
        try await waitUntil("quarantined finished") { state.completions.count == 4 }
        #expect(state.suggestedNames.last == "quarantined-sample.eml")
        let qURL = tempDir.appendingPathComponent("quarantined-sample.eml")
        #expect(state.completions.last == .finished(qURL))
        #expect(try String(contentsOf: qURL, encoding: .utf8) == "From: test@example.com\r\n\r\nBody")

        // 5. Email attachment original (<a download="invoice.pdf"> over HTTP).
        _ = try await webView.evaluateJavaScript("document.getElementById('dl-attachment').click()")
        try await waitUntil("attachment finished") { state.completions.count == 5 }
        #expect(state.suggestedNames.last == "invoice.pdf")
        let attURL = tempDir.appendingPathComponent("invoice.pdf")
        #expect(state.completions.last == .finished(attURL))
        #expect(try Data(contentsOf: attURL) == Data("PDF-BYTES-12345".utf8))

        // 6. Overwriting an existing file replaces atomically with no leftover .part files.
        let existingURL = tempDir.appendingPathComponent("existing.pem")
        try Data("OLD-STALE-DATA".utf8).write(to: existingURL)
        state.nextDestination = existingURL
        _ = try await webView.evaluateJavaScript("document.getElementById('dl-ca').click()")
        try await waitUntil("overwrite finished") { state.completions.count == 6 }
        #expect(state.completions.last == .finished(existingURL))
        #expect(try String(contentsOf: existingURL, encoding: .utf8) == "-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----\n")

        // 7. Response-triggered download (plain link without `download` attribute returning Content-Disposition: attachment).
        _ = try await webView.evaluateJavaScript("document.getElementById('dl-response-only').click()")
        try await waitUntil("response download finished") { state.completions.count == 7 }
        #expect(state.suggestedNames.last == "direct-attachment.txt")
        let directURL = tempDir.appendingPathComponent("direct-attachment.txt")
        #expect(state.completions.last == .finished(directURL))
        #expect(try String(contentsOf: directURL, encoding: .utf8) == "direct response payload")
        #expect(session.state == .loaded)
        #expect(session.destination == .root)

        // 8. Owner cancels save panel -> cancels cleanly, nothing written.
        state.cancelNextPanel = true
        _ = try await webView.evaluateJavaScript("document.getElementById('dl-ca').click()")
        try await waitUntil("cancelled save") { state.completions.count == 8 }
        #expect(state.completions.last == .cancelled)
        #expect(coordinator.downloads.activeDownloadCount == 0)

        // 9. Foreign-origin <a download> is ignored as a download by HTML spec (treated as external link, never downloaded).
        let panelCountBeforeForeign = state.suggestedNames.count
        let completionCountBeforeForeign = state.completions.count
        _ = try await webView.evaluateJavaScript("document.getElementById('dl-foreign').click()")
        try await waitUntil("foreign link sent to external opener") { !state.openedExternal.isEmpty }
        #expect(state.suggestedNames.count == panelCountBeforeForeign)
        #expect(state.completions.count == completionCountBeforeForeign)
        #expect(foreignServer.requestCount() == 0)
        state.openedExternal.removeAll()

        // 9b. Foreign-origin blob: <a download> is cancelled without save panel or external open.
        _ = try await webView.evaluateJavaScript("""
            (() => {
              const a = document.createElement('a');
              a.href = 'blob:https://outside.example/550e8400-e29b-41d4-a716-446655440000';
              a.download = 'evil.txt';
              document.body.appendChild(a);
              a.click();
              a.remove();
            })()
        """)
        try await Task.sleep(for: .milliseconds(250))
        #expect(state.suggestedNames.count == panelCountBeforeForeign)
        #expect(state.completions.count == completionCountBeforeForeign)
        #expect(state.openedExternal.isEmpty)

        // 10. Journal-origin download that redirects off-origin is cancelled by willPerformHTTPRedirection.
        _ = try await webView.evaluateJavaScript("document.getElementById('dl-redirect-foreign').click()")
        try await waitUntil("off-origin redirect refused") { state.completions.count == completionCountBeforeForeign + 1 }
        #expect(state.suggestedNames.count == panelCountBeforeForeign)
        #expect(foreignServer.requestCount() == 0)

        // No hidden staging files remain in tempDir.
        let leftoverParts = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
            .filter { $0.hasPrefix(".solstone-download-") }
        #expect(leftoverParts.isEmpty)
        #expect(coordinator.downloads.activeDownloadCount == 0)
    }

    @Test func teardownWhileSavePanelIsAwaitingCancelsDownloadWithoutWriting() async throws {
        let server = try LocalDownloadServer(requireCapabilityCookie: true)
        defer { server.stop() }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("journal-window-teardown-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let gate = SavePanelTestGate()
        let session = JournalWindowSession(resolveHomeBase: { .url(server.baseURL.absoluteString) })
        let coordinator = JournalWebView.Coordinator(
            session: session,
            openExternalURL: { _ in true },
            downloadSavePanel: { suggested, _, _ in
                await gate.awaitDecision(suggested: suggested)
            }
        )
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let config = JournalWebView.makeConfiguration(dataStore: dataStore)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), configuration: config)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = webView
        defer {
            coordinator.tearDown()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            window.close()
        }

        let command = try #require(await session.open(destination: .root))
        coordinator.loadAfterCapabilityCookie(command, webView: webView)
        try await waitUntil("page loaded") { session.state == .loaded }

        _ = try await webView.evaluateJavaScript("document.getElementById('dl-ca').click()")
        try await waitUntil("save panel presented") { gate.requestedFilename == "solstone-lan-ca.pem" }
        #expect(coordinator.downloads.activeDownloadCount == 1)

        // Window tears down while the owner's save panel is still awaiting a response.
        coordinator.tearDown()
        gate.resolve(tempDir.appendingPathComponent("should-not-exist.pem"))
        try await Task.sleep(for: .milliseconds(200))

        #expect(coordinator.downloads.activeDownloadCount == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: tempDir.path).isEmpty)
    }

    @Test func cancelActiveUnblocksQueuedPanelWaitersWithoutTeardown() async throws {
        let server = try LocalDownloadServer(requireCapabilityCookie: true)
        defer { server.stop() }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("journal-window-cancel-active-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let gate = SavePanelTestGate()
        var completions: [JournalWindowDownloads.CompletionEvent] = []
        let session = JournalWindowSession(resolveHomeBase: { .url(server.baseURL.absoluteString) })
        let coordinator = JournalWebView.Coordinator(
            session: session,
            openExternalURL: { _ in true },
            downloadSavePanel: { suggested, _, _ in
                await gate.awaitDecision(suggested: suggested)
            },
            onDownloadCompletion: { event in
                completions.append(event)
            }
        )
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let config = JournalWebView.makeConfiguration(dataStore: dataStore)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), configuration: config)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = webView
        defer {
            coordinator.tearDown()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            window.close()
        }

        let command = try #require(await session.open(destination: .root))
        coordinator.loadAfterCapabilityCookie(command, webView: webView)
        try await waitUntil("page loaded") { session.state == .loaded }

        // Trigger two downloads concurrently: first holds the save panel, second queues in panelWaiters.
        _ = try await webView.evaluateJavaScript("document.getElementById('dl-ca').click()")
        try await waitUntil("first panel presented") { gate.requestedFilename == "solstone-lan-ca.pem" }
        _ = try await webView.evaluateJavaScript("document.getElementById('dl-attachment').click()")
        try await waitUntil("second download adopted") { coordinator.downloads.activeDownloadCount == 2 }
        // Let the second download reach decideDestinationUsing and wait behind the first panel.
        try await Task.sleep(for: .milliseconds(150))

        // Simulate webViewWebContentProcessDidTerminate (cancelActive without tearDown).
        coordinator.downloads.cancelActive()
        // Queued second download must unblock and cancel immediately even before the first panel resolves.
        try await waitUntil("queued waiter cancelled immediately") { completions.contains(.cancelled) }
        #expect(coordinator.downloads.activeDownloadCount == 0)

        // Resolving the first panel later must also cancel cleanly without writing or presenting a second panel.
        gate.resolve(tempDir.appendingPathComponent("should-not-exist.pem"))
        try await waitUntil("both downloads cancelled") { completions.count == 2 }
        #expect(completions == [.cancelled, .cancelled])
        #expect(try FileManager.default.contentsOfDirectory(atPath: tempDir.path).isEmpty)
    }
}

@MainActor
private final class SavePanelTestGate {
    var requestedFilename: String?
    private var continuation: CheckedContinuation<URL?, Never>?

    func awaitDecision(suggested: String) async -> URL? {
        requestedFilename = suggested
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resolve(_ url: URL?) {
        let cont = continuation
        continuation = nil
        cont?.resume(returning: url)
    }
}

@MainActor
private final class DownloadTestRecorder {
    let tempDir: URL
    var suggestedNames: [String] = []
    var completions: [JournalWindowDownloads.CompletionEvent] = []
    var openedExternal: [URL] = []
    var panelDelayMilliseconds: Int = 0
    var cancelNextPanel = false
    var nextDestination: URL?

    init(tempDir: URL) {
        self.tempDir = tempDir
    }
}

@MainActor
private func waitUntil(
    _ label: String,
    timeout: Duration = .seconds(10),
    condition: @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(25))
    }
    throw DownloadTestTimeoutError(label: label)
}

private struct DownloadTestTimeoutError: Error, CustomStringConvertible {
    let label: String
    var description: String { "timed out waiting for \(label)" }
}

/// Minimal loopback HTTP/1.1 fixture serving journal download shapes for real WKWebView tests.
final class LocalDownloadServer: @unchecked Sendable {
    private let requireCapabilityCookie: Bool
    private let foreignOrigin: String
    /// Extra fixed responses by path: content type and body.
    private let routes: [String: (String, Data)]
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var stopped = false
    private var totalRequests = 0
    private var pathsWithCookie: Set<String> = []
    let port: UInt16

    init(requireCapabilityCookie: Bool, foreignOrigin: String = "http://127.0.0.1:1",
         routes: [String: (String, Data)] = [:]) throws {
        self.requireCapabilityCookie = requireCapabilityCookie
        self.foreignOrigin = foreignOrigin
        self.routes = routes

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRC == 0, Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EADDRINUSE)
        }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: bound.sin_port)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.acceptLoop()
        }
    }

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    func requestCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return totalRequests
    }

    func sawCapabilityCookie(on path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pathsWithCookie.contains(path)
    }

    func stop() {
        lock.lock()
        stopped = true
        let fd = listenFD
        listenFD = -1
        lock.unlock()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    deinit { stop() }

    private func acceptLoop() {
        while true {
            lock.lock()
            let fd = listenFD
            let isStopped = stopped
            lock.unlock()
            if isStopped || fd < 0 { return }
            let client = Darwin.accept(fd, nil, nil)
            if client < 0 { continue }
            var noSigPipe: Int32 = 1
            _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                defer { Darwin.close(client) }
                self?.serve(client: client)
            }
        }
    }

    private func serve(client: Int32) {
        var reqBuf = Data()
        var tmp = [UInt8](repeating: 0, count: 4096)
        while !reqBuf.contains(Data("\r\n\r\n".utf8)) && reqBuf.count < 16384 {
            let n = Darwin.recv(client, &tmp, tmp.count, 0)
            if n <= 0 { return }
            reqBuf.append(contentsOf: tmp[..<n])
        }
        let text = String(decoding: reqBuf, as: UTF8.self)
        let lines = text.split(separator: "\r\n", omittingEmptySubsequences: false)
        guard let requestLine = lines.first else { return }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return }
        let path = String(parts[1])
        var cookieHeader = ""
        for line in lines.dropFirst() {
            let kv = line.split(separator: ":", maxSplits: 1)
            if kv.count == 2, kv[0].trimmingCharacters(in: .whitespaces).lowercased() == "cookie" {
                cookieHeader = kv[1].trimmingCharacters(in: .whitespaces)
            }
        }
        let expectedCookie = LoopbackCapability.process.cookieHeaderValue
        let hasCap = cookieHeader.contains(expectedCookie)

        lock.lock()
        totalRequests += 1
        if hasCap {
            pathsWithCookie.insert(path)
        }
        lock.unlock()

        if requireCapabilityCookie && !hasCap {
            send(client: client, status: "403 Forbidden", headers: ["Content-Type": "text/plain"], body: Data("missing capability".utf8))
            return
        }

        if let (type, body) = routes[path] {
            send(client: client, status: "200 OK", headers: ["Content-Type": type, "Cache-Control": "no-store"], body: body)
            return
        }

        switch path {
        case "/":
            let html = """
            <!doctype html>
            <html><head><title>journal</title></head><body>
            <a id="dl-ca" href="/app/agents/api/lan-door/ca.pem" download="solstone-lan-ca.pem">ca</a>
            <a id="dl-quarantined" href="/app/health/api/integrity/observer-failed/download?path=foo" download="">q</a>
            <a id="dl-attachment" href="/app/transcripts/api/item/original" download="invoice.pdf">att</a>
            <a id="dl-response-only" href="/direct-attachment">direct</a>
            <a id="dl-foreign" href="\(foreignOrigin)/evil.txt" download="evil.txt">foreign</a>
            <a id="dl-redirect-foreign" href="/redirect-foreign" download="redir.txt">redir</a>
            <script>
            window.triggerLogExport = () => {
              const blob = new Blob(['line 1\\nline 2\\n'], { type: 'text/plain' });
              const url = URL.createObjectURL(blob);
              const a = document.createElement('a');
              a.href = url;
              a.download = 'solstone-logs-2026-11-29T150000.txt';
              document.body.appendChild(a);
              a.click();
              document.body.removeChild(a);
              URL.revokeObjectURL(url);
            };
            window.triggerRecoveryKeyBlob = () => {
              const file = new File(['alpha beta gamma delta\\n'], 'journal-recovery-key.txt', { type: 'text/plain' });
              const url = URL.createObjectURL(file);
              const link = document.createElement('a');
              link.href = url;
              link.download = file.name;
              document.body.appendChild(link);
              link.click();
              link.remove();
              setTimeout(() => URL.revokeObjectURL(url), 1000);
            };
            </script>
            </body></html>
            """
            send(client: client, status: "200 OK", headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(html.utf8))
        case "/app/agents/api/lan-door/ca.pem":
            send(
                client: client,
                status: "200 OK",
                headers: [
                    "Content-Type": "application/x-pem-file",
                    "Content-Disposition": "attachment; filename=\"solstone-lan-ca.pem\"",
                ],
                body: Data("-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----\n".utf8)
            )
        case "/app/health/api/integrity/observer-failed/download?path=foo":
            send(
                client: client,
                status: "200 OK",
                headers: [
                    "Content-Type": "application/octet-stream",
                    "Content-Disposition": "attachment; filename=\"quarantined-sample.eml\"",
                ],
                body: Data("From: test@example.com\r\n\r\nBody".utf8)
            )
        case "/app/transcripts/api/item/original":
            send(
                client: client,
                status: "200 OK",
                headers: [
                    "Content-Type": "application/pdf",
                    "Content-Disposition": "attachment",
                ],
                body: Data("PDF-BYTES-12345".utf8)
            )
        case "/direct-attachment":
            send(
                client: client,
                status: "200 OK",
                headers: [
                    "Content-Type": "text/plain",
                    "Content-Disposition": "attachment; filename=\"direct-attachment.txt\"",
                ],
                body: Data("direct response payload".utf8)
            )
        case "/redirect-foreign":
            send(
                client: client,
                status: "302 Found",
                headers: [
                    "Location": "\(foreignOrigin)/evil.txt",
                ],
                body: Data()
            )
        default:
            send(client: client, status: "404 Not Found", headers: ["Content-Type": "text/plain"], body: Data("not found".utf8))
        }
    }

    private func send(client: Int32, status: String, headers: [String: String], body: Data) {
        var raw = "HTTP/1.1 \(status)\r\n"
        for (k, v) in headers {
            raw += "\(k): \(v)\r\n"
        }
        raw += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var data = Data(raw.utf8)
        data.append(body)
        data.withUnsafeBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(client, base.advanced(by: sent), data.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }
}
