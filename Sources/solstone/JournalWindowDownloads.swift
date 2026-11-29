// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Darwin
import Foundation
import os
import UniformTypeIdentifiers
import WebKit

/// Presents a save panel for a journal-window download and writes the file
/// atomically through a same-directory staging path so replacing an existing
/// file succeeds cleanly and a failed or cancelled download never clobbers it.
@MainActor
final class JournalWindowDownloads: NSObject, WKDownloadDelegate {
    typealias SavePanelPresenter = @MainActor (
        _ suggestedFilename: String,
        _ window: NSWindow?,
        _ onPanelCreated: @escaping @MainActor (NSSavePanel) -> Void
    ) async -> URL?

    enum CompletionEvent: Equatable, Sendable {
        case finished(URL)
        case cancelled
        case failed(String)
    }

    private struct ActiveDownload {
        let download: WKDownload
        weak var webView: WKWebView?
        var destinationURL: URL?
        var stagingURL: URL?
    }

    private struct OpenPanel {
        let panel: NSSavePanel
        weak var window: NSWindow?
    }

    private let currentBaseURL: @MainActor () -> URL?
    private let presentSavePanel: SavePanelPresenter
    private let onCompletion: (@MainActor (CompletionEvent) -> Void)?
    private var active: [ObjectIdentifier: ActiveDownload] = [:]
    private var isPresentingPanel = false
    private var openPanel: OpenPanel?
    private var panelWaiters: [CheckedContinuation<Void, Never>] = []
    private var isTornDown = false

    /// The save panel currently presented, if any.
    var activeSavePanel: NSSavePanel? {
        openPanel?.panel
    }

    var activeDownloadCount: Int {
        active.count
    }

    init(
        currentBaseURL: @escaping @MainActor () -> URL?,
        presentSavePanel: @escaping SavePanelPresenter = JournalWindowDownloads.defaultSavePanelPresenter,
        onCompletion: (@MainActor (CompletionEvent) -> Void)? = nil
    ) {
        self.currentBaseURL = currentBaseURL
        self.presentSavePanel = presentSavePanel
        self.onCompletion = onCompletion
        super.init()
    }

    static func defaultSavePanelPresenter(
        suggestedFilename: String,
        window: NSWindow?,
        onPanelCreated: @escaping @MainActor (NSSavePanel) -> Void
    ) async -> URL? {
        await JournalExportSavePanel.present(
            suggestedFilename: suggestedFilename,
            allowedContentTypes: [],
            over: window,
            onPanelCreated: onPanelCreated
        )
    }

    static func sanitizeFilename(_ raw: String) -> String {
        let leaf = (raw as NSString).lastPathComponent
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = !leaf.isEmpty
            && !leaf.hasPrefix(".")
            && leaf.utf8.count <= 200
            && !leaf.contains("/")
            && !leaf.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        return ok ? leaf : "download"
    }

    func adopt(_ download: WKDownload, from webView: WKWebView) {
        guard !isTornDown else {
            download.cancel()
            return
        }
        guard let originalURL = download.originalRequest?.url,
              JournalWindowPolicy.isJournalDownloadURL(originalURL, currentBaseURL: currentBaseURL())
        else {
            Logger.journal.notice("journal-window: refused off-origin download")
            download.cancel()
            onCompletion?(.cancelled)
            return
        }
        let key = ObjectIdentifier(download)
        active[key] = ActiveDownload(download: download, webView: webView)
        download.delegate = self
    }

    /// Dismisses the currently open save sheet as if the owner clicked Cancel.
    func cancelOpenPanel() {
        guard let open = openPanel else { return }
        // Powerbox-backed NSSavePanel on macOS throws NSGenericException for `cancel:`;
        // end the attached sheet via NSWindow instead.
        if let window = open.window, window.attachedSheet === open.panel {
            window.endSheet(open.panel, returnCode: .cancel)
        }
    }

    func cancelActive() {
        cancelOpenPanel()
        let entries = Array(active.values)
        active.removeAll()
        let waiters = panelWaiters
        panelWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        for entry in entries {
            entry.download.delegate = nil
            if let stagingURL = entry.stagingURL {
                Self.unlinkQuietly(stagingURL)
                entry.download.cancel { _ in
                    Self.unlinkQuietly(stagingURL)
                }
            } else {
                entry.download.cancel()
            }
        }
    }

    func tearDown() {
        isTornDown = true
        cancelActive()
    }

    // MARK: - WKDownloadDelegate

    func download(
        _ download: WKDownload,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        decisionHandler: @escaping @MainActor @Sendable (WKDownload.RedirectPolicy) -> Void
    ) {
        guard !isTornDown,
              let baseURL = currentBaseURL(),
              let baseOrigin = JournalWindowOrigin(url: baseURL),
              let redirectURL = request.url,
              let redirectOrigin = JournalWindowOrigin(url: redirectURL),
              redirectOrigin == baseOrigin
        else {
            Logger.journal.notice("journal-window: refused off-origin download redirect")
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        let key = ObjectIdentifier(download)
        guard !isTornDown, active[key] != nil else {
            completionHandler(nil)
            return
        }
        guard let effectiveURL = response.url ?? download.originalRequest?.url,
              JournalWindowPolicy.isJournalDownloadURL(effectiveURL, currentBaseURL: currentBaseURL())
        else {
            Logger.journal.notice("journal-window: refused off-origin download response")
            active.removeValue(forKey: key)
            completionHandler(nil)
            onCompletion?(.cancelled)
            return
        }

        let filename = Self.sanitizeFilename(suggestedFilename)
        Task { @MainActor [weak self] in
            guard let self else {
                completionHandler(nil)
                return
            }
            let chosenURL = await self.chooseDestination(suggestedFilename: filename, for: key)
            guard !self.isTornDown,
                  var entry = self.active[key],
                  let destinationURL = chosenURL,
                  destinationURL.isFileURL
            else {
                self.active.removeValue(forKey: key)
                completionHandler(nil)
                self.onCompletion?(.cancelled)
                return
            }
            let stagingURL = Self.stagingURL(for: destinationURL)
            entry.destinationURL = destinationURL
            entry.stagingURL = stagingURL
            self.active[key] = entry
            completionHandler(stagingURL)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        guard let entry = active.removeValue(forKey: key) else { return }
        guard let destinationURL = entry.destinationURL,
              let stagingURL = entry.stagingURL
        else {
            onCompletion?(.failed("missing destination"))
            return
        }
        let rc = stagingURL.path.withCString { src in
            destinationURL.path.withCString { dst in
                Darwin.rename(src, dst)
            }
        }
        guard rc == 0 else {
            let code = errno
            Self.unlinkQuietly(stagingURL)
            Logger.journal.error("journal-window: download publish failed errno=\(code, privacy: .public)")
            onCompletion?(.failed("rename errno \(code)"))
            return
        }
        Logger.journal.notice("journal-window: download finished")
        onCompletion?(.finished(destinationURL))
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let key = ObjectIdentifier(download)
        guard let entry = active.removeValue(forKey: key) else { return }
        if let stagingURL = entry.stagingURL {
            Self.unlinkQuietly(stagingURL)
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            onCompletion?(.cancelled)
            return
        }
        Logger.journal.error(
            "journal-window: download failed domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public)"
        )
        onCompletion?(.failed("\(nsError.domain) (\(nsError.code))"))
    }

    // MARK: - Save panel serialization

    private func chooseDestination(suggestedFilename: String, for key: ObjectIdentifier) async -> URL? {
        while isPresentingPanel && !isTornDown && active[key] != nil {
            await withCheckedContinuation { continuation in
                panelWaiters.append(continuation)
            }
        }
        guard !isTornDown, let entry = active[key] else { return nil }
        isPresentingPanel = true
        defer {
            openPanel = nil
            isPresentingPanel = false
            if !panelWaiters.isEmpty {
                let next = panelWaiters.removeFirst()
                next.resume()
            }
        }
        let window = entry.webView?.window
        return await presentSavePanel(suggestedFilename, window) { [weak self, weak window] panel in
            self?.openPanel = OpenPanel(panel: panel, window: window)
        }
    }

    private static func stagingURL(for destinationURL: URL) -> URL {
        destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(".solstone-download-\(UUID().uuidString.lowercased()).part")
    }

    nonisolated private static func unlinkQuietly(_ url: URL) {
        _ = url.path.withCString { Darwin.unlink($0) }
    }
}
