// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import JournalLocalAccess
import MacTestSupport
import SolstoneCore
import SolstoneSPL
import SwiftUI
import Testing
import WebKit
@testable import solstone

@Suite("JournalWindow Composition")
@MainActor
struct JournalWindowCompositionTests {
    @Test func loadUsesResolvedBaseNotPersistedServerURL() async {
        let state = AppState.forSnapshot(config: AppConfig(
            serverURL: "http://127.0.0.1:11111",
            serverKey: "key"
        ))
        state.requestOpenJournal(.root)
        let session = JournalWindowSession(resolveHomeBase: {
            .url("http://127.0.0.1:54321")
        })

        let command = await session.open(destination: state.journalOpenIntent!.destination)

        #expect(state.config.serverURL == "http://127.0.0.1:11111")
        #expect(command?.url.absoluteString == "http://127.0.0.1:54321/")
    }

    @Test func heldBaseKeepsDestinationWithoutLoadAfterOpeningWindowIntent() async {
        let state = AppState.forSnapshot()
        state.dockMode = .alwaysAccessory
        var openedWindowID: String?
        let destination = JournalWindowDestination(path: "/app/chat/2026-05-09", fragment: "event-2")!
        let session = JournalWindowSession(resolveHomeBase: { .held })
        let observer = NotificationCenter.default.addObserver(
            forName: .openJournalWindow,
            object: nil,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                routeOpenJournalWindow(
                    appState: state,
                    openWindow: { openedWindowID = $0 },
                    activate: {}
                )
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        state.requestOpenJournal(destination)
        let command = await session.open(destination: state.journalOpenIntent!.destination)

        #expect(openedWindowID == SolstoneSceneID.journal.rawValue)
        #expect(state.openSceneIds.contains(.journal))
        #expect(session.state == .held)
        #expect(session.destination == destination)
        #expect(command == nil)
    }

    @Test func pairedSameMacOpenJournalUsesWindowNotBrowser() async {
        let nonRoot = JournalWindowDestination(
            path: "/app/chat/2026-05-09",
            query: "pane=owner",
            fragment: "event-99"
        )!
        let bundledConfig = AppConfig(
            serverURL: ServiceMode.bundledServiceURL,
            serverKey: ""
        )
        let remotePairing = pairing(
            localEndpoints: [LocalEndpoint(host: "192.168.1.10", port: 7657, scope: "lan")]
        )
        let cases: [(SameMachineStoredPairingState, (JournalURLOpenProbe) -> AppState)] = [
            (
                .pairedHome,
                { probe in
                    AppState.forSnapshot(
                        initialTunnelPairing: pairing(),
                        journalURLOpener: { url in
                            probe.opened.append(url)
                            return true
                        }
                    )
                }
            ),
            (
                .pairedHome,
                { probe in
                    AppState.forSnapshot(
                        config: bundledConfig,
                        initialTunnelPairing: pairing(),
                        journalURLOpener: { url in
                            probe.opened.append(url)
                            return true
                        }
                    )
                }
            ),
            (
                .differentHomeHeld,
                { probe in
                    AppState.forSnapshot(
                        config: bundledConfig,
                        initialTunnelPairing: remotePairing,
                        journalURLOpener: { url in
                            probe.opened.append(url)
                            return true
                        }
                    )
                }
            ),
            (
                .unavailable,
                { probe in
                    AppState.forSnapshot(
                        config: bundledConfig,
                        journalURLOpener: { url in
                            probe.opened.append(url)
                            return true
                        },
                        pairingLoad: { throw CocoaError(.fileReadUnknown) }
                    )
                }
            ),
        ]

        for (expectedState, makeState) in cases {
            let probe = JournalURLOpenProbe()
            let state = makeState(probe)
            #expect(state.tunnelLifecycleOwner.sameMachineStoredPairingState == expectedState)
            state.sameMacBrowserLink = { _, _ in
                Issue.record("unexpected same-Mac browser link for \(expectedState)")
                return URL(string: "http://localhost:15915/?auth=one-time")!
            }
            let observer = observeOpenJournalWindow(probe)
            defer { NotificationCenter.default.removeObserver(observer) }

            #expect(state.journalOpenIntent == nil)
            state.requestOpenJournal(.root)
            #expect(state.journalOpenIntent?.destination == .root)
            #expect(probe.posted)

            probe.posted = false
            let firstID = state.journalOpenIntent?.id
            state.requestOpenJournal(.root)
            #expect(state.journalOpenIntent?.destination == .root)
            #expect(state.journalOpenIntent?.id != firstID)
            #expect(probe.posted)

            probe.posted = false
            let secondID = state.journalOpenIntent?.id
            state.requestOpenJournal(nonRoot)
            #expect(state.journalOpenIntent?.destination == nonRoot)
            #expect(state.journalOpenIntent?.id != secondID)
            #expect(probe.posted)

            await Task.yield()
            #expect(probe.opened.isEmpty)
        }

        #expect(journalLocationLabel(
            isSameMacJournalDoor: isSameMacJournalDoor(
                sameMachineStoredPairingState: .pairedHome,
                serverURL: ServiceMode.bundledServiceURL
            )
        ) == UICopy.JOURNAL_MODE_THIS_MAC_LABEL)
    }

    @Test func aJournalWindowShownWithoutARequestAsksForItsPageOnce() {
        let state = AppState.forSnapshot(initialTunnelPairing: pairing())
        state.dockMode = .alwaysAccessory

        state.ensureWindowTrackedOpen(.settings)
        #expect(state.journalOpenIntent == nil)

        // The Window menu shows it: nothing asked for a page yet.
        state.ensureWindowTrackedOpen(.journal)
        let asked = state.journalOpenIntent
        #expect(asked?.destination == .root)
        #expect(!state.pendingJournalWindowOpen)
        #expect(state.openSceneIds.contains(.journal))

        // Each time the window becomes key this runs again, and must not load the page again.
        state.ensureWindowTrackedOpen(.journal)
        #expect(state.journalOpenIntent == asked)

        // With no journal to open, as on Home, there is nothing to ask for.
        let unpaired = AppState.forSnapshot()
        unpaired.dockMode = .alwaysAccessory
        unpaired.ensureWindowTrackedOpen(.journal)
        #expect(unpaired.journalOpenIntent == nil)
    }

    @Test func openJournalWindowAndVerifyRoutedReportsRoutingAndRollsBackUnroutedIntent() {
        let state = AppState.forSnapshot(initialTunnelPairing: pairing())
        var openedIDs: [String] = []

        // Direct openWindow closure routes synchronously and clears pendingJournalWindowOpen.
        let directRouted = state.openJournalWindowAndVerifyRouted(
            .root,
            openWindow: { openedIDs.append($0) },
            activate: {}
        )
        #expect(directRouted)
        #expect(openedIDs == [SolstoneSceneID.journal.rawValue])
        #expect(!state.pendingJournalWindowOpen)
        #expect(state.openSceneIds.contains(.journal))
        let priorIntent = state.journalOpenIntent
        #expect(priorIntent?.destination == .root)

        // With openWindow == nil and no observer, returns false even when .journal is already open,
        // and restores prior intent and pending flag.
        let unroutedDestination = JournalWindowDestination(path: "/app/chat")!
        let unrouted = state.openJournalWindowAndVerifyRouted(unroutedDestination, openWindow: nil, activate: {})
        #expect(!unrouted)
        #expect(state.journalOpenIntent == priorIntent)
        #expect(!state.pendingJournalWindowOpen)

        // With openWindow == nil and a synchronous observer calling routeOpenJournalWindow, succeeds.
        let observer = NotificationCenter.default.addObserver(
            forName: .openJournalWindow,
            object: nil,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                routeOpenJournalWindow(
                    appState: state,
                    openWindow: { openedIDs.append($0) },
                    activate: {}
                )
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let observerRouted = state.openJournalWindowAndVerifyRouted(unroutedDestination, openWindow: nil, activate: {})
        #expect(observerRouted)
        #expect(openedIDs == [SolstoneSceneID.journal.rawValue, SolstoneSceneID.journal.rawValue])
        #expect(!state.pendingJournalWindowOpen)
        #expect(state.journalOpenIntent?.destination == unroutedDestination)
        #expect(state.journalOpenIntent?.id != priorIntent?.id)
    }

    @Test(arguments: [
        (JournalLocalHTTPError.notOwnJournal as any Error, UICopy.LOCAL_JOURNAL_NOT_YOURS),
        (JournalLocalHTTPError.refused as any Error, UICopy.LOCAL_JOURNAL_NOT_YOURS),
        (URLError(.cannotConnectToHost) as any Error, UICopy.SAME_MACHINE_LINK_UNREACHABLE),
        (JournalLocalHTTPError.linkFailed("status 400") as any Error, UICopy.JOURNAL_LINK_FAILED),
    ])
    func aSameMacOpenThatFailsItsCheckOpensNothingAndSaysWhy(error: any Error, message: String) async {
        let probe = JournalURLOpenProbe()
        let state = AppState.forSnapshot(
            config: AppConfig(serverURL: "http://localhost:\(JournalLocalEndpoint.defaultTCPPort)", serverKey: ""),
            journalURLOpener: { url in
                probe.opened.append(url)
                return true
            }
        )
        let told = RefusalMessages()
        nonisolated(unsafe) let thrown = error
        state.sameMacBrowserLink = { _, _ in throw thrown }
        state.sameMacJournalOpenRefused = { told.messages.append($0) }

        state.requestOpenJournal(.root)
        for _ in 0..<200 where told.messages.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(told.messages == [message])
        #expect(probe.opened.isEmpty)
        #expect(state.journalOpenIntent == nil)
    }

    @Test func legacyUnpairedSameMacOpenChecksOwnJournal() async {
        let probe = JournalURLOpenProbe()
        let state = AppState.forSnapshot(
            config: AppConfig(serverURL: "http://localhost:\(JournalLocalEndpoint.defaultTCPPort)", serverKey: ""),
            journalURLOpener: { url in
                probe.opened.append(url)
                return true
            }
        )
        let anchors = AnchorLog()
        state.sameMacBrowserLink = {
            anchors.anchors.append($1)
            return URL(string: "http://localhost:15915/?auth=one-time")!
        }

        state.requestOpenJournal(.root)
        await opened(probe, count: 1)

        #expect(anchors.anchors == [.ownJournal])
    }

    @Test func elsewhereOpenJournalUsesWindowNotOpener() {
        let probe = JournalURLOpenProbe()
        let remote = pairing(
            localEndpoints: [LocalEndpoint(host: "192.168.1.10", port: 7657, scope: "lan")]
        )
        let state = AppState.forSnapshot(
            initialTunnelPairing: remote,
            journalURLOpener: { url in
                probe.opened.append(url)
                return true
            }
        )
        let observer = observeOpenJournalWindow(probe)
        defer { NotificationCenter.default.removeObserver(observer) }

        state.requestOpenJournal(.root)
        #expect(probe.opened.isEmpty)
        #expect(state.journalOpenIntent?.destination == .root)
        #expect(probe.posted)

        probe.posted = false
        let firstID = state.journalOpenIntent?.id
        state.requestOpenJournal(.root)
        #expect(probe.opened.isEmpty)
        #expect(state.journalOpenIntent?.id != firstID)
        #expect(probe.posted)
    }

    @Test func sameMacNonRootOpenPutsTheDestinationInTheLinkRequestAndOpensTheLinkUnchanged() async {
        let probe = JournalURLOpenProbe()
        let state = AppState.forSnapshot(
            config: AppConfig(serverURL: "http://localhost:\(JournalLocalEndpoint.defaultTCPPort)", serverKey: ""),
            journalURLOpener: { url in
                probe.opened.append(url)
                return true
            }
        )
        let destination = JournalWindowDestination(
            path: "/app/chat/2026-05-09",
            query: "pane=owner",
            fragment: "event-99"
        )!
        let targets = TargetLog()
        state.sameMacBrowserLink = { target, _ in
            targets.targets.append(target)
            return URL(string: "http://localhost:15915/?auth=one-time")!
        }

        state.requestOpenJournal(destination)
        await opened(probe, count: 1)
        #expect(targets.targets == ["/app/chat/2026-05-09?pane=owner#event-99"])
        #expect(probe.opened.map(\.absoluteString) == ["http://localhost:15915/?auth=one-time"])
        #expect(state.journalOpenIntent == nil)
    }

    @Test func theLinkTargetIsTheRootForTheRootDestination() {
        #expect(AppState.browserLinkTarget(for: .root) == "/")
    }

    @Test func sameMacOpenerFalseDoesNotFallThroughToWindow() async {
        let probe = JournalURLOpenProbe()
        let state = AppState.forSnapshot(
            config: AppConfig(serverURL: "http://localhost:\(JournalLocalEndpoint.defaultTCPPort)", serverKey: ""),
            journalURLOpener: { url in
                probe.opened.append(url)
                return false
            }
        )
        let observer = observeOpenJournalWindow(probe)
        defer { NotificationCenter.default.removeObserver(observer) }

        state.sameMacBrowserLink = { _, _ in URL(string: "http://localhost:15915/?auth=one-time")! }
        state.requestOpenJournal(.root)
        await opened(probe, count: 1)
        #expect(probe.opened.map(\.absoluteString) == ["http://localhost:15915/?auth=one-time"])
        #expect(state.journalOpenIntent == nil)
        #expect(!probe.posted)
    }

    private func opened(_ probe: JournalURLOpenProbe, count: Int) async {
        for _ in 0..<200 where probe.opened.count < count {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func rootDestinationLoadsResolvedBase() async {
        let session = JournalWindowSession(resolveHomeBase: {
            .url("https://journal.example")
        })

        let command = await session.open(destination: .root)

        #expect(session.state == .loading)
        #expect(command?.url.absoluteString == "https://journal.example/")
        #expect(command?.baseURL.absoluteString == "https://journal.example/")
    }

    @Test func revokedOrdinaryRouteRemovesAnAlreadyLoadedWebView() async {
        let routeAuthority = JournalWindowLiveRouteAuthority(true)
        let session = JournalWindowSession(
            resolveHomeBase: { .url("http://127.0.0.1:5015") },
            routeAuthority: { routeAuthority.authorized }
        )
        let command = await session.open(
            destination: JournalWindowDestination(path: "/app/chat", fragment: "entry")!
        )!
        session.noteMainFrameCommit(committedURL: command.url)
        session.handle(.committed(generation: command.generation))
        session.handle(.finished(generation: command.generation))
        #expect(session.state == .loaded)
        let oldGeneration = session.generation

        routeAuthority.authorized = false
        session.routeAuthorityDidChange()

        #expect(session.state == .held)
        #expect(!session.showsWebView)
        #expect(session.currentBaseURL == nil)
        #expect(session.loadCommand == nil)
        #expect(session.generation > oldGeneration)
    }

    @Test func chatDestinationComposesPathQueryAndFragmentAgainstResolvedBase() {
        let destination = JournalWindowDestination(
            path: "/app/chat/2026-05-09",
            query: "pane=owner",
            fragment: "event-99"
        )!

        let command = JournalWindowComposition.composeLoadCommand(
            base: "http://127.0.0.1:54321/base/",
            destination: destination,
            generation: 7
        )

        #expect(command?.url.absoluteString == "http://127.0.0.1:54321/base/app/chat/2026-05-09?pane=owner#event-99")
        #expect(command?.generation == 7)
    }

    @Test func repeatedIntentForSameOpenWindowProducesMonotonicIDAndNewDeepLinkLoad() async {
        let state = AppState.forSnapshot()
        let resolver = JournalWindowResolvedBaseSequence([
            .url("https://journal.example"),
            .url("https://journal.example")
        ])
        let session = JournalWindowSession(resolveHomeBase: {
            await resolver.next()
        })

        state.requestOpenJournal(.root)
        let firstIntent = state.journalOpenIntent!
        let first = await session.open(destination: firstIntent.destination)
        state.requestOpenJournal(JournalWindowDestination(path: "/app/home", fragment: "section")!)
        let secondIntent = state.journalOpenIntent!
        let second = await session.open(destination: secondIntent.destination)

        #expect(secondIntent.id > firstIntent.id)
        #expect(first?.url.absoluteString == "https://journal.example/")
        #expect(second?.url.absoluteString == "https://journal.example/app/home#section")
        #expect(second?.generation == 2)
    }

    @Test func programmaticLoadThenOwnerSameURLNavigationGetsNewGeneration() {
        var composition = JournalWindowComposition()
        let command = composition.open(destination: .root, resolvedBase: .url("https://journal.example"))!

        composition.continueCurrentNavigation(url: command.url, baseURL: command.baseURL)
        #expect(composition.loadCommand == command)
        let userGeneration = composition.beginUserInitiatedNavigation(url: command.url, baseURL: command.baseURL)

        #expect(userGeneration == command.generation + 1)
        #expect(composition.generation == userGeneration)
        #expect(composition.state == .loading)
    }

    @Test func sameDocumentNavigationClassificationUsesFragmentPresenceAndStableURLParts() {
        let rows: [(current: String?, target: String, expected: Bool)] = [
            ("http://h/a", "http://h/a#s", true),
            ("http://h/a#s", "http://h/a#t", true),
            ("http://h/a#s", "http://h/a#s", true),
            ("http://h/a", "http://h/a#", true),
            ("http://h/a#s", "http://h/a", false),
            ("http://h/a", "http://h/a", false),
            ("http://h/a", "http://h/a?q=1#s", false),
            ("http://h/a?q=1", "http://h/a#s", false),
            ("http://h/a", "http://h/b#s", false),
            ("http://h/a", "http://other/a#s", false),
            (nil, "http://h/a#s", false),
            ("http://h:80/a", "http://h/a#s", true)
        ]

        for row in rows {
            let current = row.current.map { URL(string: $0)! }
            let target = URL(string: row.target)!

            #expect(JournalWindowPolicy.isSameDocumentNavigation(from: current, to: target) == row.expected)
        }
    }

    @Test func applySameDocumentNavigationUpdatesDestinationAndBaseWithoutStateOrGeneration() {
        var composition = JournalWindowComposition()
        let command = composition.open(destination: .root, resolvedBase: .url("https://journal.example"))!
        composition.handle(.finished(generation: command.generation))
        let generation = composition.generation

        composition.applySameDocumentNavigation(
            url: URL(string: "https://journal.example/app/chat/2026-05-09#event-6")!,
            baseURL: command.baseURL
        )

        #expect(composition.state == .loaded)
        #expect(composition.generation == generation)
        #expect(composition.destination == JournalWindowDestination(
            path: "/app/chat/2026-05-09",
            fragment: "event-6"
        )!)
        #expect(composition.currentBaseURL == command.baseURL)
    }

    @Test func seamSameDocumentLinkNavigationDoesNotTouchStateOrGeneration() async {
        let session = JournalWindowSession(resolveHomeBase: { .url("https://journal.example") })
        let seam = makeJournalWindowSeam(session: session)
        let command = await session.open(destination: .root)!
        completeJournalWindowLoad(command, seam: seam)
        let generation = session.generation

        let result = seam.decideNavigationAction(
            requestURL: URL(string: "https://journal.example/#section")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: true
        )

        #expect(result == .allow)
        #expect(session.state == .loaded)
        #expect(session.generation == generation)
        #expect(session.destination == JournalWindowDestination(path: "/", fragment: "section")!)
    }

    @Test func seamSameDocumentOtherNavigationDoesNotTouchStateOrGeneration() async {
        let session = JournalWindowSession(resolveHomeBase: { .url("https://journal.example") })
        let seam = makeJournalWindowSeam(session: session)
        let command = await session.open(destination: .root)!
        completeJournalWindowLoad(command, seam: seam)
        let generation = session.generation

        let result = seam.decideNavigationAction(
            requestURL: URL(string: "https://journal.example/#section")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: false
        )

        #expect(result == .allow)
        #expect(session.state == .loaded)
        #expect(session.generation == generation)
        #expect(session.destination == JournalWindowDestination(path: "/", fragment: "section")!)
    }

    @Test func seamCrossDocumentLinkNavigationStillBumpsGenerationAndLoads() async {
        let session = JournalWindowSession(resolveHomeBase: { .url("https://journal.example") })
        let seam = makeJournalWindowSeam(session: session)
        let command = await session.open(destination: .root)!
        completeJournalWindowLoad(command, seam: seam)
        let generation = session.generation

        let result = seam.decideNavigationAction(
            requestURL: URL(string: "https://journal.example/app/home#section")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: true
        )

        #expect(result == .allow)
        #expect(session.state == .loading)
        #expect(session.generation == generation + 1)
        #expect(session.destination == JournalWindowDestination(path: "/app/home", fragment: "section")!)
    }

    @Test func seamRecycledNavigationIdentityRebindsAfterTerminalRelease() async {
        let session = JournalWindowSession(resolveHomeBase: { .url("https://journal.example") })
        let seam = makeJournalWindowSeam(session: session)
        let command = await session.open(destination: .root)!
        let navigation = NSObject()

        seam.didStartProvisionalNavigation(navigation)
        seam.didFinish(navigation: navigation)
        #expect(session.state == .loaded)
        #expect(seam.bindingCount == 0)

        let result = seam.decideNavigationAction(
            requestURL: URL(string: "https://journal.example/app/home")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: true
        )
        #expect(result == .allow)
        #expect(session.generation == command.generation + 1)
        #expect(session.state == .loading)

        seam.didStartProvisionalNavigation(navigation)
        seam.didFinish(navigation: navigation)

        #expect(session.state == .loaded)
        #expect(seam.bindingCount == 0)
    }

    @Test func seamTerminalCallbacksReleaseBindingsAfterSettlingSession() async {
        let finishedSession = JournalWindowSession(resolveHomeBase: { .url("https://journal.example") })
        let finishedSeam = makeJournalWindowSeam(session: finishedSession)
        _ = await finishedSession.open(destination: .root)!
        let finishedNavigation = NSObject()
        finishedSeam.didStartProvisionalNavigation(finishedNavigation)
        finishedSeam.didFinish(navigation: finishedNavigation)
        #expect(finishedSession.state == .loaded)
        #expect(finishedSeam.bindingCount == 0)

        let failedSession = JournalWindowSession(resolveHomeBase: { .url("https://journal.example") })
        let failedSeam = makeJournalWindowSeam(session: failedSession)
        _ = await failedSession.open(destination: .root)!
        let failedNavigation = NSObject()
        failedSeam.didStartProvisionalNavigation(failedNavigation)
        failedSeam.didFail(navigation: failedNavigation, isSelfInflictedCancellation: false)
        #expect(failedSession.state == .error)
        #expect(failedSeam.bindingCount == 0)

        let cancelledSession = JournalWindowSession(resolveHomeBase: { .url("https://journal.example") })
        let cancelledSeam = makeJournalWindowSeam(session: cancelledSession)
        _ = await cancelledSession.open(destination: .root)!
        let cancelledNavigation = NSObject()
        cancelledSeam.didStartProvisionalNavigation(cancelledNavigation)
        cancelledSeam.didFail(navigation: cancelledNavigation, isSelfInflictedCancellation: true)
        #expect(cancelledSession.state == .error)
        #expect(cancelledSeam.bindingCount == 0)
    }

    @Test func seamCommitWithoutBindingStillLatchesDisplayedContentBeforeFailure() async {
        let session = JournalWindowSession(resolveHomeBase: { .url("https://journal.example") })
        let seam = makeJournalWindowSeam(session: session)
        let command = await session.open(destination: .root)!
        let boundNavigation = NSObject()
        seam.registerAppInitiatedLoad(navigation: boundNavigation, generation: command.generation)

        seam.didCommit(
            navigation: NSObject(),
            committedDocumentURL: URL(string: "https://journal.example/")!
        )
        seam.didFail(navigation: boundNavigation, isSelfInflictedCancellation: true)

        #expect(session.state == .loaded)
        #expect(session.hasDisplayedContent)
        #expect(seam.bindingCount == 0)
    }

    @Test func seamUpdateLoadRegistrationPreservesSwiftUIDedupe() async {
        let session = JournalWindowSession(resolveHomeBase: { .url("https://journal.example") })
        let seam = makeJournalWindowSeam(session: session)
        let command = await session.open(destination: .root)!

        #expect(seam.prepareLoadCommandForUpdate(command) == command)
        seam.registerAppInitiatedLoad(navigation: NSObject(), generation: command.generation)
        #expect(seam.prepareLoadCommandForUpdate(command) == nil)
    }

    @Test func seamDirectLoadInCurrentWindowRegistersGenerationForSwiftUIDedupe() async {
        let session = JournalWindowSession(resolveHomeBase: { .url("https://journal.example/root") })
        var opened: [URL] = []
        let seam = JournalWindowWebViewSeam(session: session, openExternalURL: { opened.append($0); return true })
        _ = await session.open(destination: .root)!

        let result = seam.decideNewWindowNavigationAction(
            requestURL: URL(string: "https://journal.example/root/popout")!,
            targetFrameIsMainFrame: nil,
            targetFrameIsNil: true,
            shouldPerformDownload: false
        )

        let command: JournalWindowLoadCommand
        switch result {
        case .loadInCurrentWindow(let value):
            command = value
        case .allow, .download, .cancel:
            Issue.record("expected load in current window")
            return
        }
        #expect(session.loadCommand == command)
        seam.registerAppInitiatedLoad(navigation: NSObject(), generation: command.generation)
        #expect(seam.prepareLoadCommandForUpdate(session.loadCommand) == nil)
        #expect(opened.isEmpty)
    }

    @Test func offOriginNavigationOpensExternallyWithoutChangingLoadedSession() async {
        var opened: [URL] = []
        let session = JournalWindowSession(resolveHomeBase: { .url("https://journal.example") })
        let seam = JournalWindowWebViewSeam(session: session, openExternalURL: { opened.append($0); return true })
        let command = await session.open(destination: .root)!
        completeJournalWindowLoad(command, seam: seam)

        let state = session.state
        let generation = session.generation
        let destination = session.destination
        let url = URL(string: "https://outside.example/handoff")!
        let result = seam.decideNavigationAction(
            requestURL: url,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: false
        )

        #expect(result == .cancel)
        #expect(opened == [url])
        #expect(state == .loaded)
        #expect(session.state == state)
        #expect(session.generation == generation)
        #expect(session.destination == destination)
    }

    @Test func newWindowAllowedActionDoesNotBeginNavigation() async {
        let session = JournalWindowSession(resolveHomeBase: { .url("https://journal.example") })
        let seam = makeJournalWindowSeam(session: session)
        let command = await session.open(destination: .root)!
        completeJournalWindowLoad(command, seam: seam)
        let generation = session.generation

        let result = seam.decideNewWindowNavigationAction(
            requestURL: URL(string: "https://outside.example/embed")!,
            targetFrameIsMainFrame: false,
            targetFrameIsNil: true,
            shouldPerformDownload: false
        )

        #expect(result == .allow)
        #expect(session.state == .loaded)
        #expect(session.generation == generation)
    }

    @Test func navigationBindingsRetainRegisteredNavigationWithWeakControl() {
        weak var control: NSObject?
        do {
            let navigation = NSObject()
            control = navigation
        }
        #expect(control == nil)

        var bindings = JournalWindowNavigationBindings()
        weak var retained: NSObject?
        do {
            let navigation = NSObject()
            retained = navigation
            bindings.register(navigation, generation: 1)
        }
        #expect(retained != nil)
        bindings.removeAll()
        #expect(retained == nil)
    }

    @Test func navigationBindingsReleaseAndPruneOlderGenerations() {
        var bindings = JournalWindowNavigationBindings()
        let navigation = NSObject()

        bindings.register(navigation, generation: 1)
        #expect(bindings.generation(for: navigation) == 1)
        #expect(bindings.count == 1)
        bindings.release(navigation)
        #expect(bindings.generation(for: navigation) == nil)
        #expect(bindings.count == 0)

        let firstOld = NSObject()
        let secondOld = NSObject()
        bindings.register(firstOld, generation: 2)
        bindings.register(secondOld, generation: 2)
        #expect(bindings.count == 2)

        let registeredNew = NSObject()
        bindings.register(registeredNew, generation: 3)
        #expect(bindings.generation(for: firstOld) == nil)
        #expect(bindings.generation(for: secondOld) == nil)
        #expect(bindings.generation(for: registeredNew) == 3)
        #expect(bindings.count == 1)

        let boundExisting = NSObject()
        #expect(bindings.bind(boundExisting, currentGeneration: 4) == 4)
        #expect(bindings.bind(boundExisting, currentGeneration: 5) == 4)

        let boundNew = NSObject()
        #expect(bindings.bind(boundNew, currentGeneration: 5) == 5)
        #expect(bindings.generation(for: registeredNew) == nil)
        #expect(bindings.generation(for: boundExisting) == nil)
        #expect(bindings.generation(for: boundNew) == 5)
        #expect(bindings.count == 1)
    }

    @Test func successiveProgrammaticLoadsToSameURLGetDistinctGenerations() {
        var composition = JournalWindowComposition()
        let first = composition.open(destination: .root, resolvedBase: .url("https://journal.example"))!
        let second = composition.open(destination: .root, resolvedBase: .url("https://journal.example"))!

        #expect(first.url == second.url)
        #expect(second.generation == first.generation + 1)
        #expect(composition.generation == second.generation)
        #expect(composition.loadCommand == second)
    }

    @Test func conveyRootRedirectOtherContinuationFinishesOriginalProgrammaticGeneration() {
        var composition = JournalWindowComposition()
        let command = composition.open(destination: .root, resolvedBase: .url("https://journal.example"))!
        let redirectURL = URL(string: "https://journal.example/app/home/")!

        // Models convey 302 "/" -> "/app/home/": WebKit reports both policy callbacks as .other, so they must ride generation N.
        composition.continueCurrentNavigation(url: command.url, baseURL: command.baseURL)
        composition.continueCurrentNavigation(url: redirectURL, baseURL: command.baseURL)
        composition.handle(.finished(generation: command.generation))

        #expect(composition.state == .loaded)
        #expect(composition.generation == command.generation)
    }

    @Test func baseChangeAfterConveyRootRedirectReloadsHomeDestination() {
        var composition = JournalWindowComposition()
        let command = composition.open(destination: .root, resolvedBase: .url("https://journal.example"))!
        let redirectURL = URL(string: "https://journal.example/app/home/")!

        composition.continueCurrentNavigation(url: command.url, baseURL: command.baseURL)
        composition.continueCurrentNavigation(url: redirectURL, baseURL: command.baseURL)
        composition.handle(.finished(generation: command.generation))
        let reloaded = composition.reload(resolvedBase: .url("https://journal-new.example"))!

        #expect(reloaded.url.absoluteString == "https://journal-new.example/app/home/")
        #expect(reloaded.generation == command.generation + 1)
    }

    @Test func userInitiatedSameOriginNavigationBumpsGenerationAndRetainsDestination() {
        var composition = JournalWindowComposition()
        let command = composition.open(destination: .root, resolvedBase: .url("https://journal.example"))!
        let linkURL = URL(string: "https://journal.example/app/home/")!
        let expectedDestination = JournalWindowDestination(path: "/app/home/")!

        let userGeneration = composition.beginUserInitiatedNavigation(url: linkURL, baseURL: command.baseURL)

        #expect(userGeneration == command.generation + 1)
        #expect(composition.generation == userGeneration)
        #expect(composition.destination == expectedDestination)
        #expect(composition.state == .loading)
    }

    @Test func baseChangesReloadRetainedDestinationAndHeldRetainsIt() async {
        let state = AppState.forSnapshot(
            triggerTunnelConnectedSync: { _ in }
        )
        let destination = JournalWindowDestination(
            path: "/app/chat/2026-05-09",
            query: "pane=owner",
            fragment: "event-5"
        )!
        let resolver = JournalWindowResolvedBaseSequence([
            .url("http://127.0.0.1:41000"),
            .held,
            .url("http://127.0.0.1:42000")
        ])
        let session = JournalWindowSession(resolveHomeBase: {
            await resolver.next()
        })

        state.handleTunnelLifecycleState(TunnelLifecycleState.connected(localPort: 41000, via: TunnelConnectionRoute.relay))
        let first = await session.open(destination: destination)
        let tokenAfterA = state.journalHomeBaseChangeToken
        state.handleTunnelLifecycleState(TunnelLifecycleState.disconnected)
        let held = await session.reloadRetainedDestination()
        let tokenAfterHeld = state.journalHomeBaseChangeToken
        state.handleTunnelLifecycleState(TunnelLifecycleState.connected(localPort: 42000, via: TunnelConnectionRoute.relay))
        let second = await session.reloadRetainedDestination()

        #expect(first?.url.absoluteString == "http://127.0.0.1:41000/app/chat/2026-05-09?pane=owner#event-5")
        #expect(held == nil)
        #expect(session.destination == destination)
        #expect(tokenAfterHeld == tokenAfterA + 1)
        #expect(state.journalHomeBaseChangeToken == tokenAfterHeld + 1)
        #expect(second?.url.absoluteString == "http://127.0.0.1:42000/app/chat/2026-05-09?pane=owner#event-5")
    }

    @Test func unchangedBaseOnTokenBumpDoesNotReloadOrBumpGeneration() {
        var composition = JournalWindowComposition()
        let destination = JournalWindowDestination(path: "/app/chat/2026-05-09", fragment: "event-5")!
        let command = composition.open(destination: destination, resolvedBase: .url("https://journal.example"))!
        composition.handle(.finished(generation: command.generation))
        let generation = composition.generation

        let reloaded = composition.reload(resolvedBase: .url("https://journal.example"))

        #expect(reloaded == nil)
        #expect(composition.generation == generation)
        #expect(composition.state == .loaded)
    }

    @Test func unchangedBaseOnTokenBumpWhileLoadingDoesNotReloadOrBumpGeneration() {
        var composition = JournalWindowComposition()
        let destination = JournalWindowDestination(path: "/app/chat/2026-05-09", fragment: "event-5")!
        _ = composition.open(destination: destination, resolvedBase: .url("https://journal.example"))!
        let generation = composition.generation

        let reloaded = composition.reload(resolvedBase: .url("https://journal.example"))

        #expect(reloaded == nil)
        #expect(composition.generation == generation)
        #expect(composition.state == .loading)
    }

    @Test func unchangedBaseOnTokenBumpWhileErroredDoesReload() {
        var composition = JournalWindowComposition()
        let destination = JournalWindowDestination(path: "/app/chat/2026-05-09", fragment: "event-5")!
        let command = composition.open(destination: destination, resolvedBase: .url("https://journal.example"))!
        composition.handle(.failed(generation: command.generation, failure: .other))
        let generation = composition.generation

        let reloaded = composition.reload(resolvedBase: .url("https://journal.example"))

        #expect(reloaded != nil)
        #expect(reloaded?.generation == generation + 1)
        #expect(composition.state == .loading)
    }

    @Test func staleFailuresAndSelfInflictedCancellationsDoNotReplaceCurrentState() {
        var composition = JournalWindowComposition()
        let destination = JournalWindowDestination(path: "/app/chat/2026-05-09", fragment: "event-5")!
        let first = composition.open(destination: destination, resolvedBase: .url("https://a.example"))!
        let second = composition.reload(resolvedBase: .url("https://b.example"))!

        composition.handle(.failed(generation: first.generation, failure: .other))
        #expect(composition.state == .loading)
        #expect(composition.loadCommand?.url == second.url)

        composition.handle(.failed(
            generation: first.generation,
            failure: .selfInflictedCancellation
        ))
        #expect(composition.state == .loading)
        #expect(composition.loadCommand?.url == second.url)

        composition.handle(.failed(
            generation: first.generation,
            failure: .selfInflictedCancellation
        ))
        #expect(composition.state == .loading)
        #expect(composition.loadCommand?.url == second.url)

        composition.handle(.failed(
            generation: second.generation,
            failure: .selfInflictedCancellation
        ))
        #expect(composition.state == .error)

        let third = composition.reload(resolvedBase: .url("https://c.example"))!
        composition.noteMainFrameCommit(committedURL: third.url)
        composition.handle(.failed(
            generation: third.generation,
            failure: .selfInflictedCancellation
        ))
        #expect(composition.state == .loaded)
    }

    @Test func processTerminationEntersErrorState() {
        var composition = JournalWindowComposition()
        let command = composition.open(destination: .root, resolvedBase: .url("https://journal.example"))!

        composition.handle(.contentProcessTerminated(generation: command.generation))

        #expect(composition.state == .error)
    }

    @Test func retryReResolvesBaseAfterError() async {
        let resolver = JournalWindowResolvedBaseSequence([
            .url("https://first.example"),
            .url("https://second.example")
        ])
        let session = JournalWindowSession(resolveHomeBase: {
            await resolver.next()
        })
        let first = await session.open(destination: JournalWindowDestination(path: "/app/home", fragment: "section")!)
        session.handle(.failed(generation: first!.generation, failure: .other))

        let retried = await session.retry()

        #expect(await resolver.callCount == 2)
        #expect(session.state == .loading)
        #expect(retried?.url.absoluteString == "https://second.example/app/home#section")
    }

    @Test func selfInflictedCancellationErrorsAreRecognizedByDomainAndCode() {
        #expect(JournalWindowPolicy.isSelfInflictedCancellation(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        ))
        #expect(JournalWindowPolicy.isSelfInflictedCancellation(
            NSError(domain: "WebKitErrorDomain", code: 102)
        ))
        #expect(!JournalWindowPolicy.isSelfInflictedCancellation(
            NSError(domain: "WebKitErrorDomain", code: 101)
        ))
    }

    @Test func catalogHrefAllowlistParsesCanonicalRoutesAndRejectsUnsafeOrUnknownPaths() {
        #expect(JournalWindowDestination(catalogHref: "/app/sources/") == JournalWindowDestination(path: "/app/sources/"))
        #expect(JournalWindowDestination(catalogHref: "/app/sources/#add") == JournalWindowDestination(path: "/app/sources/", fragment: "add"))
        #expect(JournalWindowDestination(catalogHref: "/app/sources/?add=granola") == JournalWindowDestination(path: "/app/sources/", query: "add=granola"))
        #expect(JournalWindowDestination(catalogHref: "/app/sources/?add=calendar#add") == JournalWindowDestination(path: "/app/sources/", query: "add=calendar", fragment: "add"))
        #expect(JournalWindowDestination(catalogHref: "/app/sources/email") == JournalWindowDestination(path: "/app/sources/email"))
        #expect(JournalWindowDestination(catalogHref: "/app/import/") == JournalWindowDestination(path: "/app/import/"))
        #expect(JournalWindowDestination(catalogHref: "/app/import/?action=drop") == JournalWindowDestination(path: "/app/import/", query: "action=drop"))
        #expect(JournalWindowDestination(catalogHref: "/app/import/?source=day_one") == JournalWindowDestination(path: "/app/import/", query: "source=day_one"))
        #expect(JournalWindowDestination(catalogHref: "/app/import/#guide/day_one") == JournalWindowDestination(path: "/app/import/", fragment: "guide/day_one"))
        #expect(JournalWindowDestination(catalogHref: "/app/import/20261204_120000") == JournalWindowDestination(path: "/app/import/20261204_120000"))

        let rejected = [
            "",
            "https://evil.example/app/sources/",
            "//evil.example/app/sources/",
            "/app/sources/../settings",
            "/app/sources/%2e%2e/settings",
            "/app/settings/",
            "/app/sources/email?x=1",
            "/app/sources/email#frag",
            "/app/sources/BAD!",
            "/app/import/#guide/bad/nested",
            "/app/import/#other",
            "/app/import/?action=delete",
            "/app/import/not-an-id",
            "/app/import/20261204_120000#x",
            "/app/sources/#add#extra",
        ]
        for href in rejected {
            #expect(JournalWindowDestination(catalogHref: href) == nil, "should reject \(href)")
        }
    }

    @Test func warmSameDocumentFragmentLoadsSettleToLoadedAcrossAsyncSyncAndNilNavigation() async {
        let session = JournalWindowSession(resolveHomeBase: { .url("http://127.0.0.1:5015") })
        let seam = makeJournalWindowSeam(session: session)

        // Initial load of /app/import/
        let initial = await session.open(destination: JournalWindowDestination(path: "/app/import/")!)!
        completeJournalWindowLoad(initial, seam: seam)
        #expect(session.state == .loaded)

        // Case 1: async decideNavigationAction after registerAppInitiatedLoad
        let guide1 = await session.open(destination: JournalWindowDestination(catalogHref: "/app/import/#guide/day_one")!)!
        #expect(session.state == .loading)
        seam.registerAppInitiatedLoad(navigation: NSObject(), generation: guide1.generation, command: guide1)
        let action1 = seam.decideNavigationAction(
            requestURL: guide1.url,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: false
        )
        #expect(action1 == .allow)
        #expect(session.state == .loaded)
        #expect(session.destination == JournalWindowDestination(path: "/app/import/", fragment: "guide/day_one")!)
        #expect(seam.bindingCount == 0)

        // Case 2: synchronous decideNavigationAction BEFORE registerAppInitiatedLoad
        let guide2 = await session.open(destination: JournalWindowDestination(catalogHref: "/app/import/#guide/chatgpt")!)!
        #expect(session.state == .loading)
        let action2 = seam.decideNavigationAction(
            requestURL: guide2.url,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: false
        )
        seam.registerAppInitiatedLoad(navigation: NSObject(), generation: guide2.generation, command: guide2)
        #expect(action2 == .allow)
        #expect(session.state == .loaded)
        #expect(session.destination == JournalWindowDestination(path: "/app/import/", fragment: "guide/chatgpt")!)
        #expect(seam.bindingCount == 0)

        // Case 3: WKWebView returns nil navigation on identical #fragment no-op
        let repeatGuide = await session.open(destination: JournalWindowDestination(catalogHref: "/app/import/#guide/chatgpt")!)!
        #expect(session.state == .loading)
        seam.registerAppInitiatedLoad(navigation: nil, generation: repeatGuide.generation, command: repeatGuide)
        #expect(session.state == .loaded)
        #expect(seam.bindingCount == 0)

        // Case 4: fragment removal still performs a full cross-document load until didFinish
        let plainImport = await session.open(destination: JournalWindowDestination(path: "/app/import/")!)!
        let plainNav = NSObject()
        seam.registerAppInitiatedLoad(navigation: plainNav, generation: plainImport.generation, command: plainImport)
        let plainAction = seam.decideNavigationAction(
            requestURL: plainImport.url,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: false
        )
        #expect(plainAction == .allow)
        #expect(session.state == .loading)
        seam.didCommit(navigation: plainNav, committedDocumentURL: plainImport.url)
        seam.didFinish(navigation: plainNav)
        #expect(session.state == .loaded)
    }

    @Test func unrelatedSameDocumentAnchorDoesNotFalselySettleInFlightCrossDocumentOpen() async {
        let session = JournalWindowSession(resolveHomeBase: { .url("http://127.0.0.1:5015") })
        let seam = makeJournalWindowSeam(session: session)

        let sources = await session.open(destination: JournalWindowDestination(path: "/app/sources/")!)!
        completeJournalWindowLoad(sources, seam: seam)
        #expect(session.state == .loaded)

        // Cross-document open to /app/import/ begins loading
        let crossDoc = await session.open(destination: JournalWindowDestination(path: "/app/import/")!)!
        let crossNav = NSObject()
        seam.registerAppInitiatedLoad(navigation: crossNav, generation: crossDoc.generation, command: crossDoc)
        #expect(session.state == .loading)
        #expect(seam.bindingCount == 1)

        // An unrelated same-document anchor on /app/sources/#add arrives before /app/import/ commits
        let anchorAction = seam.decideNavigationAction(
            requestURL: URL(string: "http://127.0.0.1:5015/app/sources/#add")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: true
        )
        #expect(anchorAction == .allow)
        #expect(session.state == .loading)
        #expect(session.destination == JournalWindowDestination(path: "/app/import/")!)
        #expect(seam.bindingCount == 1)

        // Cross-document navigation still settles cleanly on didFinish
        seam.didCommit(navigation: crossNav, committedDocumentURL: crossDoc.url)
        seam.didFinish(navigation: crossNav)
        #expect(session.state == .loaded)
        #expect(seam.bindingCount == 0)
    }

    @Test func openJournalCatalogHrefRoutesDirectlyInWindowAndHonorsFallback() async {
        let probe = JournalURLOpenProbe()
        let sameMacState = AppState.forSnapshot(
            initialTunnelPairing: pairing(),
            journalURLOpener: { url in
                probe.opened.append(url)
                return true
            }
        )
        let observer = observeOpenJournalWindow(probe)
        defer { NotificationCenter.default.removeObserver(observer) }

        // Paired same-Mac journal still routes 1-hop through the app's journal window
        #expect(sameMacState.openJournalCatalogHref("/app/sources/granola"))
        #expect(probe.posted)
        #expect(probe.opened.isEmpty)
        #expect(sameMacState.journalOpenIntent?.destination == JournalWindowDestination(path: "/app/sources/granola")!)

        // Invalid href with no fallback returns false and does not bump intent
        let prevID = sameMacState.journalOpenIntent?.id
        #expect(!sameMacState.openJournalCatalogHref("https://evil.example/app/sources/"))
        #expect(sameMacState.journalOpenIntent?.id == prevID)

        // Invalid href with explicit fallback degrades cleanly to fallback destination
        let fallback = JournalWindowDestination(path: "/app/sources/")!
        #expect(sameMacState.openJournalCatalogHref("https://evil.example/app/sources/", fallback: fallback))
        #expect(sameMacState.journalOpenIntent?.destination == fallback)

        // Legacy `.noneHeld` + bundled serverURL falls back to browser
        let browserProbe = JournalURLOpenProbe()
        let legacyState = AppState.forSnapshot(
            config: AppConfig(serverURL: "http://localhost:\(JournalLocalEndpoint.defaultTCPPort)", serverKey: "k"),
            journalURLOpener: { url in
                browserProbe.opened.append(url)
                return true
            }
        )
        legacyState.sameMacBrowserLink = { target, _ in
            URL(string: "http://localhost:15915\(target)")!
        }
        #expect(legacyState.openJournalCatalogHref("/app/import/#guide/day_one"))
        await opened(browserProbe, count: 1)
        #expect(browserProbe.opened.map(\.absoluteString) == ["http://localhost:15915/app/import/#guide/day_one"])
        #expect(legacyState.journalOpenIntent == nil)
    }
}

@Suite("JournalWindow Containment")
@MainActor
struct JournalWindowContainmentTests {
    @Test func navigationPolicyContainsMainFrameAndLeavesSubframesAlone() {
        let base = URL(string: "https://journal.example/root")!
        let onOrigin = JournalWindowNavigationPolicyInput(
            requestURL: URL(string: "https://journal.example/root/app/chat")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            currentBaseURL: base
        )
        let offOrigin = JournalWindowNavigationPolicyInput(
            requestURL: URL(string: "https://outside.example/")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            currentBaseURL: base
        )
        let nonHTTP = JournalWindowNavigationPolicyInput(
            requestURL: URL(string: "mailto:owner@example.com")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            currentBaseURL: base
        )
        let nilTargetOffOrigin = JournalWindowNavigationPolicyInput(
            requestURL: URL(string: "https://outside.example/blank")!,
            targetFrameIsMainFrame: nil,
            targetFrameIsNil: true,
            shouldPerformDownload: false,
            currentBaseURL: base
        )
        let nilTargetOnOrigin = JournalWindowNavigationPolicyInput(
            requestURL: URL(string: "https://journal.example/root/popout")!,
            targetFrameIsMainFrame: nil,
            targetFrameIsNil: true,
            shouldPerformDownload: false,
            currentBaseURL: base
        )
        let offOriginSubframe = JournalWindowNavigationPolicyInput(
            requestURL: URL(string: "https://outside.example/embed")!,
            targetFrameIsMainFrame: false,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            currentBaseURL: base
        )

        #expect(JournalWindowPolicy.decideNavigationAction(onOrigin) == .allow)
        #expect(JournalWindowPolicy.decideNavigationAction(offOrigin) == .cancelAndOpenExternal(URL(string: "https://outside.example/")!))
        #expect(JournalWindowPolicy.decideNavigationAction(nonHTTP) == .cancelAndOpenExternal(URL(string: "mailto:owner@example.com")!))
        #expect(JournalWindowPolicy.decideNavigationAction(nilTargetOffOrigin) == .cancelAndOpenExternal(URL(string: "https://outside.example/blank")!))
        #expect(JournalWindowPolicy.decideNavigationAction(nilTargetOnOrigin) == .cancelAndLoadInWindow(URL(string: "https://journal.example/root/popout")!))
        #expect(JournalWindowPolicy.decideNavigationAction(offOriginSubframe) == .allow)
    }

    @Test func downloadPoliciesAllowJournalOriginAndCancelOtherOriginsWithoutExternalHandoff() {
        let base = URL(string: "https://journal.example")!
        let journalHTTPDownload = JournalWindowNavigationPolicyInput(
            requestURL: URL(string: "https://journal.example/file")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: true,
            currentBaseURL: base
        )
        let journalBlobDownload = JournalWindowNavigationPolicyInput(
            requestURL: URL(string: "blob:https://journal.example/550e8400-e29b-41d4-a716-446655440000")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: true,
            currentBaseURL: base
        )
        let foreignHTTPDownload = JournalWindowNavigationPolicyInput(
            requestURL: URL(string: "https://outside.example/file")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: true,
            currentBaseURL: base
        )
        let foreignBlobDownload = JournalWindowNavigationPolicyInput(
            requestURL: URL(string: "blob:https://outside.example/550e8400-e29b-41d4-a716-446655440000")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: true,
            currentBaseURL: base
        )

        #expect(JournalWindowPolicy.decideNavigationAction(journalHTTPDownload) == .download)
        #expect(JournalWindowPolicy.decideNavigationAction(journalBlobDownload) == .download)
        #expect(JournalWindowPolicy.decideNavigationAction(foreignHTTPDownload) == .cancel)
        #expect(JournalWindowPolicy.decideNavigationAction(foreignBlobDownload) == .cancel)
        #expect(JournalWindowPolicy.decideNavigationResponse(
            canShowMIMEType: true,
            responseURL: URL(string: "https://journal.example/page")!,
            currentBaseURL: base
        ) == .allow)
        #expect(JournalWindowPolicy.decideNavigationResponse(
            canShowMIMEType: false,
            responseURL: URL(string: "https://journal.example/app/agents/api/lan-door/ca.pem")!,
            currentBaseURL: base
        ) == .download)
        #expect(JournalWindowPolicy.decideNavigationResponse(
            canShowMIMEType: false,
            responseURL: URL(string: "https://outside.example/payload.bin")!,
            currentBaseURL: base
        ) == .cancel)
    }

    @Test func originComparisonDefaultsPortsAndLowercasesSchemeAndHost() {
        #expect(JournalWindowOrigin(url: URL(string: "HTTPS://JOURNAL.EXAMPLE/path")!)
            == JournalWindowOrigin(url: URL(string: "https://journal.example:443/other")!))
        #expect(JournalWindowOrigin(url: URL(string: "http://journal.example/path")!)
            == JournalWindowOrigin(url: URL(string: "http://journal.example:80/other")!))
    }
}

@Suite("JournalWindow Routing")
@MainActor
struct JournalWindowRoutingTests {
    @Test func journalSceneGateTracksOpenSceneMembershipWithoutLatch() {
        let state = AppState.forSnapshot()

        #expect(!shouldRenderJournalContent(journalWindowOpen: state.openSceneIds.contains(.journal)))

        state.openSceneIds.insert(.journal)
        #expect(shouldRenderJournalContent(journalWindowOpen: state.openSceneIds.contains(.journal)))

        state.openSceneIds.remove(.journal)
        #expect(!shouldRenderJournalContent(journalWindowOpen: state.openSceneIds.contains(.journal)))
    }

    @Test func openJournalWindowRoutesOpenThenDidOpenThenActivate() {
        let state = AppState.forSnapshot()
        state.dockMode = .alwaysAccessory
        var events: [String] = []

        routeOpenJournalWindow(
            appState: state,
            openWindow: { id in
                events.append("open:\(id)")
                #expect(!state.openSceneIds.contains(.journal))
            },
            activate: {
                events.append("activate")
                #expect(state.openSceneIds.contains(.journal))
            }
        )

        #expect(events == ["open:journal", "activate"])
        #expect(state.openSceneIds == [.journal])

        routeOpenJournalWindow(
            appState: state,
            openWindow: { id in events.append("open-again:\(id)") },
            activate: { events.append("activate-again") }
        )

        #expect(state.openSceneIds == [.journal])
        #expect(events.suffix(2) == ["open-again:journal", "activate-again"])
    }

    @Test func journalSceneIDDoesNotCollideWithExistingTrackedWindows() {
        #expect(SolstoneSceneID.journal.rawValue == "journal")
        #expect(!SolstoneSceneID.journal.rawValue.contains(SolstoneSceneID.settings.rawValue))
        #expect(!SolstoneSceneID.journal.rawValue.contains(SolstoneSceneID.about.rawValue))
        #expect(!SolstoneSceneID.settings.rawValue.contains(SolstoneSceneID.journal.rawValue))
        #expect(!SolstoneSceneID.about.rawValue.contains(SolstoneSceneID.journal.rawValue))
    }

    @Test func appStateRequestOpenJournalPublishesFreshIntentAndNotification() {
        let state = AppState.forSnapshot()
        var notifications = 0
        let observer = NotificationCenter.default.addObserver(
            forName: .openJournalWindow,
            object: nil,
            queue: nil
        ) { _ in
            notifications += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        state.requestOpenJournal(.root)
        let first = state.journalOpenIntent
        state.requestOpenJournal(.root)
        let second = state.journalOpenIntent

        #expect(first?.destination == .root)
        #expect(second?.destination == .root)
        #expect((second?.id ?? 0) > (first?.id ?? 0))
        #expect(notifications == 2)
    }

    @Test func appStateWindowCloseRemovesJournalSceneID() {
        let state = AppState.forSnapshot()
        state.openSceneIds.insert(.journal)

        state.handleWindowWillClose(identifier: "journal-AppWindow-1")

        #expect(!state.openSceneIds.contains(.journal))
    }
}

@Suite("JournalWindow WebKit")
@MainActor
struct JournalWindowWebKitTests {
    @Test func pageConfirmAndPromptDrawASheetAndAnswerWhatTheOwnerChose() async throws {
        let page = try await PanelPage.open()
        defer { page.close() }
        let panels = page.coordinator.panels

        let declined = Task { try await page.webView.evaluateJavaScript("confirm('unpair this device?')") as? Bool }
        let confirmSheet = try await page.waitForOpenSheet()
        #expect(confirmSheet.messageText == "unpair this device?")
        #expect(page.window.attachedSheet === confirmSheet.window)
        #expect(confirmSheet.buttons.map(\.title) == ["ok", "cancel"])
        panels.answer(accepted: false)
        #expect(try await declined.value == false)

        let accepted = Task { try await page.webView.evaluateJavaScript("confirm('unpair this device?')") as? Bool }
        _ = try await page.waitForOpenSheet()
        panels.answer(accepted: true)
        #expect(try await accepted.value == true)

        let renamed = Task { try await page.webView.evaluateJavaScript("prompt('rename this key', 'old name')") as? String }
        let promptSheet = try await page.waitForOpenSheet()
        let field = try #require(promptSheet.accessoryView as? NSTextField)
        #expect(field.stringValue == "old name")
        let lock = DashboardDeviceLock(enabled: true, save: { _ in }, capability: { (true, false) }, verify: { _, _ in true })
        let shield = DashboardSheetCover()
        lock.setActive(true)
        shield.update(window: page.window, lock: lock)
        #expect(promptSheet.window.contentView?.isHidden == true)
        #expect(page.window.attachedSheet === promptSheet.window)
        await lock.perform(.unlock)
        shield.update(window: page.window, lock: lock)
        #expect(promptSheet.window.contentView?.isHidden == false)
        field.stringValue = "laptop"
        panels.answer(accepted: true)
        #expect(try await renamed.value == "laptop")
    }

    @Test func theSheetShieldStaysThroughTheRevealHoldAndComesOffWhenItEnds() async throws {
        let page = try await PanelPage.open()
        defer { page.close() }
        let confirmed = Task { try await page.webView.evaluateJavaScript("confirm('unpair this device?')") as? Bool }
        let sheet = try await page.waitForOpenSheet()
        let lock = DashboardDeviceLock(enabled: true, save: { _ in }, capability: { (true, false) },
                                       verify: { _, _ in true }, schedule: { _, _ in })
        let shield = DashboardSheetCover()
        lock.policy(pinEnabled: false, seconds: 300)
        lock.setActive(true)
        shield.update(window: page.window, lock: lock)
        #expect(sheet.window.contentView?.isHidden == true)
        func shieldView() -> NSView? {
            sheet.window.contentView?.superview?.subviews.first { $0 is NSHostingView<DashboardLockCover> }
        }
        let firstShield = try #require(shieldView())
        await lock.perform(.unlock)
        shield.update(window: page.window, lock: lock)
        #expect(!lock.covered && lock.revealPending)
        #expect(sheet.window.contentView?.isHidden == true)
        // The same shield stays through the uncover, so the sheet's responder is restored once.
        #expect(shieldView() === firstShield)
        lock.pageRevealed()
        shield.update(window: page.window, lock: lock)
        #expect(sheet.window.contentView?.isHidden == false && shieldView() == nil)
        page.coordinator.panels.answer(accepted: true)
        #expect(try await confirmed.value == true)
    }

    @Test func aSheetAttachedDuringTheRevealHoldIsShieldedUntilTheHoldEnds() async throws {
        let page = try await PanelPage.open()
        defer { page.close() }
        let lock = DashboardDeviceLock(enabled: true, save: { _ in }, capability: { (true, false) },
                                       verify: { _, _ in true }, schedule: { _, _ in })
        let shield = DashboardSheetCover()
        lock.policy(pinEnabled: false, seconds: 300)
        lock.setActive(true)
        await lock.perform(.unlock)
        #expect(!lock.covered && lock.revealPending)
        let confirmed = Task { try await page.webView.evaluateJavaScript("confirm('unpair this device?')") as? Bool }
        let sheet = try await page.waitForOpenSheet()
        shield.update(window: page.window, lock: lock)
        #expect(sheet.window.contentView?.isHidden == true)
        lock.pageRevealed()
        shield.update(window: page.window, lock: lock)
        #expect(sheet.window.contentView?.isHidden == false)
        page.coordinator.panels.answer(accepted: true)
        #expect(try await confirmed.value == true)
    }

    @Test func aSheetOpenWhenTheWindowGoesAwayAnswersCancel() async throws {
        let page = try await PanelPage.open()
        defer { page.close() }

        let confirmed = Task { try await page.webView.evaluateJavaScript("confirm('unpair this device?')") as? Bool }
        _ = try await page.waitForOpenSheet()
        page.coordinator.tearDown()
        #expect(try await confirmed.value == false)
        #expect(page.coordinator.panels.openAlert == nil)
        #expect(page.window.attachedSheet == nil)
    }

    @Test func packagedHostContractSetsApplicationNameForUserAgent() throws {
        let sink = RecordingClassifiedLogSink()
        let product = JournalWebHostContract.userAgentProduct(
            from: JournalWebHostContract.packagedBytes(),
            logSink: sink
        )
        #expect(product != nil)
        #expect(sink.emissions.isEmpty)

        let configuration = JournalWebView.makeConfiguration(
            dataStore: JournalWindowWebsiteDataStore.sharedNonPersistent
        )
        #expect(configuration.applicationNameForUserAgent == product)
        #expect(configuration.websiteDataStore === JournalWindowWebsiteDataStore.sharedNonPersistent)
        #expect(configuration.websiteDataStore.isPersistent == false)
        #expect(configuration.preferences.javaScriptCanOpenWindowsAutomatically == false)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        #expect(webView.customUserAgent?.isEmpty ?? true)
    }

    @Test func installedHostContractLoadsFromBothPackagedLayoutsWithoutDevelopmentFallback() throws {
        let bytes = try #require(JournalWebHostContract.packagedBytes())
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for (layout, usesContents) in [("nested", true), ("flat", false)] {
            let appURL = root.appendingPathComponent(layout).appendingPathComponent("solstone.app")
            let contentsURL = appURL.appendingPathComponent("Contents")
            let nestedBundleURL = contentsURL.appendingPathComponent("Resources/solstone_solstone.bundle")
            let resourceRootURL = usesContents ? nestedBundleURL.appendingPathComponent("Contents") : nestedBundleURL
            let contractURL = resourceRootURL.appendingPathComponent(usesContents ? "Resources/Resources/host-contract.json" : "Resources/host-contract.json")
            try FileManager.default.createDirectory(at: contractURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let appInfo: [String: String] = ["CFBundleIdentifier": "app.solstone.navigationqualification.fixture", "CFBundlePackageType": "APPL"]
            let resourceInfo: [String: String] = ["CFBundleIdentifier": "app.solstone.navigationqualification.fixture.resources", "CFBundlePackageType": "BNDL"]
            try PropertyListSerialization.data(fromPropertyList: appInfo, format: .xml, options: 0).write(to: contentsURL.appendingPathComponent("Info.plist"))
            try PropertyListSerialization.data(fromPropertyList: resourceInfo, format: .xml, options: 0).write(to: resourceRootURL.appendingPathComponent("Info.plist"))
            try bytes.write(to: contractURL)
            let appBundle = try #require(Bundle(url: appURL))
            #expect(JournalWebHostContract.packagedBytes(appBundle: appBundle) == bytes)
            try FileManager.default.removeItem(at: contractURL)
            #expect(JournalWebHostContract.packagedBytes(appBundle: appBundle) == nil)
            let configuration = JournalWebView.makeConfiguration(
                dataStore: JournalWindowWebsiteDataStore.sharedNonPersistent,
                hostContractBytes: JournalWebHostContract.packagedBytes(appBundle: appBundle)
            )
            #expect(configuration.applicationNameForUserAgent == nil)
        }
    }

    @Test func invalidHostContractDoesNotAdvertiseAndEmitsReason() throws {
        func assertFailure(
            bytes: Data?,
            reason: String,
            sentinel: String? = nil
        ) throws {
            let sink = RecordingClassifiedLogSink()
            let configuration = JournalWebView.makeConfiguration(
                dataStore: JournalWindowWebsiteDataStore.sharedNonPersistent,
                hostContractBytes: bytes,
                logSink: sink
            )

            #expect(configuration.applicationNameForUserAgent == nil)
            #expect(sink.emissions.count == 1)
            let emission = try #require(sink.emissions.first)
            #expect(emission.level == .error)
            #expect(emission.classification == "journal-web-host-contract")
            #expect(emission.publicFields == ["reason": reason])

            let fields = emission.publicFields.keys.sorted().map { key in
                "\(key)=\(emission.publicFields[key, default: ""])"
            }
            let text = ([emission.classification, emission.level.rawValue] + fields).joined(separator: " ")
            if let sentinel {
                #expect(!text.contains(sentinel))
            }
        }

        try assertFailure(bytes: nil, reason: "missing")
        try assertFailure(
            bytes: Data("not-json SENTINEL-MALFORMED-9f3c".utf8),
            reason: "malformed",
            sentinel: "SENTINEL-MALFORMED-9f3c"
        )
        try assertFailure(
            bytes: Data("{\"version\":2,\"user_agent_product\":\"SENTINEL-UNSUPPORTED-9f3c\"}".utf8),
            reason: "unsupported",
            sentinel: "SENTINEL-UNSUPPORTED-9f3c"
        )
    }

    @Test func sharedWebsiteDataStoreIsNonPersistentAndReused() {
        let first = JournalWindowWebsiteDataStore.sharedNonPersistent
        let second = JournalWindowWebsiteDataStore.sharedNonPersistent

        #expect(!first.isPersistent)
        #expect(first === second)
    }

    @Test func journalWindowSourceDefinesTeardownAndTrustSettings() throws {
        let source = try readWireUpSource("Sources/solstone/JournalWindow.swift")

        #expect(wireUpContains(source, "webView.stopLoading()"))
        #expect(wireUpContains(source, "configuration.websiteDataStore = dataStore"))
        #expect(wireUpContains(source, "configuration.userContentController.removeAllUserScripts()"))
        #expect(wireUpContains(source, "configuration.preferences.javaScriptCanOpenWindowsAutomatically = false"))
        #expect(wireUpContains(source, "configuration.defaultWebpagePreferences.allowsContentJavaScript = true"))
        #expect(wireUpContains(source, "configuration.allowsAirPlayForMediaPlayback = false"))
        #expect(wireUpContains(source, "configuration.mediaTypesRequiringUserActionForPlayback = .all"))
        #expect(wireUpContains(source, "webView.isInspectable = true"))
        #expect(wireUpContains(source, "webView.isInspectable = false"))
        #expect(wireUpContains(source, "decisionHandler(.deny)"))
        #expect(wireUpContains(source, "createWebViewWith configuration"))
        #expect(wireUpContains(source, "decidePolicyFor navigationResponse"))
        #expect(!source.contains("customUserAgent"))
    }
}

@Suite("JournalWindow WireUp")
struct JournalWindowWireUpTests {
    @Test func journalWindowReferencesExpectedAXIDsAndCopy() throws {
        let source = try readWireUpSource("Sources/solstone/JournalWindow.swift")
        let appSource = try readWireUpSource("Sources/solstone/SolstoneCaptureApp.swift")
        let references = [
            "AXID.Journal.Browser.webView",
            "AXID.Journal.Browser.navigationState",
            "AXID.Journal.Browser.retry",
            "AXID.Journal.Browser.openSettings",
            "AXID.Journal.Browser.connectJournal",
            "AXID.Journal.Browser.confirmMark",
            "UICopy.JOURNAL_WINDOW_LOADING",
            "UICopy.JOURNAL_WINDOW_ERROR",
            "UICopy.JOURNAL_WINDOW_RETRY",
            "UICopy.SETTINGS_SETUP_JOURNAL_APP_ACTION",
            "UICopy.SETTINGS_SETUP_JOURNAL_LINK_ACTION"
        ]

        for reference in references {
            #expect(wireUpContains(source, reference))
        }
        #expect(wireUpContains(source, "appState.tunnelLifecycleOwner.connectionVerdict"))
        #expect(!source.contains("let connectionVerdict = appState.tunnelLifecycleOwner.connectionVerdict"))
        #expect(wireUpContains(appSource, "Window(UICopy.JOURNAL_WINDOW_TITLE, id: SolstoneSceneID.journal.rawValue)"))
        #expect(wireUpContains(appSource, ".onReceive(NotificationCenter.default.publisher(for: .openJournalWindow))"))
    }

    @Test func formerJournalCallSitesDoNotUseNSWorkspaceOpen() throws {
        let menuSource = try readWireUpSource("Sources/solstone/MenuContent.swift")

        #expect(!menuSource.contains("NSWorkspace.shared.open"))
        #expect(wireUpContains(menuSource, "appState.requestOpenJournal(.root)"))
    }

    @Test func legitimateNonJournalNSWorkspaceOpenSitesRemain() throws {
        let repairSource = try readWireUpSource("Sources/solstone/AppPlacementRepair.swift")

        #expect(repairSource.components(separatedBy: "NSWorkspace.shared.open").count - 1 == 1)
    }
}

@Suite("JournalWindow Honesty")
@MainActor
struct JournalWindowHonestyTests {
    @Test func heldHeadlineAndCaptionMatchReducerVerdicts() {
        let rows: [(JournalConnectionVerdict, String, String?)] = [
            (journalWindowNoRouteVerdict(), journalWindowNoRouteVerdict().message, journalWindowNoRouteVerdict().caption),
            (journalWindowUnreachableVerdict(), journalWindowUnreachableVerdict().message, journalWindowUnreachableVerdict().caption),
            (journalWindowLoopbackVerdict(), journalWindowLoopbackVerdict().message, journalWindowLoopbackVerdict().caption),
            (journalWindowRevokedVerdict(), journalWindowRevokedVerdict().message, journalWindowRevokedVerdict().caption),
            (journalWindowKeychainVerdict(), journalWindowKeychainVerdict().message, journalWindowKeychainVerdict().caption),
            (journalWindowNotEntitledVerdict(), journalWindowNotEntitledVerdict().message, journalWindowNotEntitledVerdict().caption),
            (journalWindowConnectingVerdict(), journalWindowConnectingVerdict().message, journalWindowConnectingVerdict().caption),
            (journalWindowDisconnectedVerdict(), journalWindowDisconnectedVerdict().message, journalWindowDisconnectedVerdict().caption)
        ]

        for row in rows {
            let session = JournalWindowSession(
                resolveHomeBase: { .held },
                connectionVerdict: { row.0 }
            )
            #expect(session.headline == row.1)
            #expect(session.caption == row.2)
        }
    }

    @Test func overlayActionIsExhaustiveOverFailureCausesAndNilTokens() {
        func expectedAction(for cause: JournalConnectionFailureCause) -> JournalWindowOverlayAction {
            switch cause {
            case .noRoute, .unreachable, .loopbackUnavailable:
                return .retry
            case .revoked, .keychainUnavailable, .mismatch, .notServing:
                return .openSettings
            case .notEntitled:
                return .none
            }
        }

        func expectedTitle(_ action: JournalWindowOverlayAction) -> String? {
            switch action {
            case .none:
                return nil
            case .retry:
                return UICopy.JOURNAL_WINDOW_RETRY
            case .openSettings:
                return UICopy.SETTINGS_SETUP_JOURNAL_APP_ACTION
            case .connectJournal:
                return UICopy.SETTINGS_SETUP_JOURNAL_LINK_ACTION
            case .confirmMark:
                return MacStrings.macos_desktopstatuspane_confirmthemark()
            }
        }

        let causes: [JournalConnectionFailureCause] = [
            .noRoute,
            .unreachable(nil),
            .unreachable("timeout"),
            .loopbackUnavailable,
            .revoked,
            .keychainUnavailable,
            .mismatch,
            .notServing,
            .notEntitled
        ]

        for cause in causes {
            let verdict = journalWindowVerdict(for: cause)
            let session = JournalWindowSession(
                resolveHomeBase: { .held },
                connectionVerdict: { verdict }
            )
            let action = expectedAction(for: cause)
            #expect(session.overlayAction == action)
            #expect(session.overlayButtonTitle == expectedTitle(action))
        }

        let connecting = JournalWindowSession(
            resolveHomeBase: { .held },
            connectionVerdict: { journalWindowConnectingVerdict() }
        )
        #expect(connecting.overlayAction == .none)
        #expect(connecting.overlayButtonTitle == nil)

        let disconnected = JournalWindowSession(
            resolveHomeBase: { .held },
            connectionVerdict: { journalWindowDisconnectedVerdict() }
        )
        #expect(disconnected.overlayAction == .connectJournal)
        #expect(disconnected.overlayButtonTitle == UICopy.SETTINGS_SETUP_JOURNAL_LINK_ACTION)

        let gap = JournalWindowSession(
            resolveHomeBase: { .held },
            connectionVerdict: { journalWindowConnectedVerdict() }
        )
        #expect(gap.overlayAction == .none)
        #expect(gap.overlayButtonTitle == nil)
    }

    @Test func revokedTransientRouteOpensSettingsUnlessTheMarkIsHeld() async {
        for verdict in [journalWindowConnectingVerdict(), journalWindowConnectedVerdict()] {
            var settings = 0
            var confirmations = 0
            var held = false
            let session = JournalWindowSession(
                resolveHomeBase: { .held },
                connectionVerdict: { verdict },
                openSettings: { settings += 1 },
                markHeld: { held },
                confirmMark: { confirmations += 1 }
            )
            session.performHonestyRoute(routeRevoked: false)
            #expect(settings == 0)
            #expect(session.overlayAction(routeRevoked: true) == .openSettings)
            session.performHonestyRoute(routeRevoked: true)
            #expect(settings == 1)
            held = true
            #expect(session.overlayAction(routeRevoked: true) == .confirmMark)
            session.performHonestyRoute(routeRevoked: true)
            #expect(confirmations == 1)
            #expect(settings == 1)
        }
    }

    @Test func markHeldOverlayOffersConfirmMarkEvenWhenConnectionIsConnected() {
        var confirmed = 0
        let session = JournalWindowSession(
            resolveHomeBase: { .held },
            connectionVerdict: { journalWindowConnectedVerdict() },
            markHeld: { true },
            confirmMark: { confirmed += 1 }
        )
        #expect(session.headline == MacStrings.macos_copy_journalmarkheld())
        #expect(session.caption == MacStrings.macos_copy_journalmarkheldcaption())
        #expect(session.overlayAction == .confirmMark)
        #expect(session.overlayButtonTitle == MacStrings.macos_desktopstatuspane_confirmthemark())
        session.performHonestyRoute(routeRevoked: false)
        #expect(confirmed == 1)
    }

    @Test func openJournalImportDeepLinksValidASCIIAndRejectsMalformedIDs() {
        let state = AppState.forSnapshot()
        let probe = JournalURLOpenProbe()
        let observer = observeOpenJournalWindow(probe)
        defer { NotificationCenter.default.removeObserver(observer) }

        #expect(!state.openJournalImport(id: "../etc/passwd"))
        #expect(!state.openJournalImport(id: "٢٠٢٦١١٢٢_١٤٠٠٠٠"))
        #expect(!state.openJournalImport(id: "20261122_140000/extra"))
        #expect(state.journalOpenIntent == nil)
        #expect(!probe.posted)

        #expect(state.openJournalImport(id: "20261122_140000"))
        #expect(state.journalOpenIntent?.destination.path == "/app/import/20261122_140000")
        #expect(probe.posted)
    }

    @Test func findJournalWindowMatchesSceneIDAndExcludesSheets() {
        _ = NSApplication.shared
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        other.identifier = NSUserInterfaceItemIdentifier("settings-AppWindow-1")

        let journal = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        journal.identifier = NSUserInterfaceItemIdentifier("journal-AppWindow-2")

        #expect(findJournalWindow(in: [other, journal]) === journal)
        #expect(findJournalWindow(in: [other]) == nil)
    }

    @Test func routeOpenJournalWindowInvokesBringFrontBeforeActivate() {
        let state = AppState.forSnapshot()
        state.dockMode = .alwaysAccessory
        var events: [String] = []
        routeOpenJournalWindow(
            appState: state,
            openWindow: { id in events.append("open:\(id)") },
            bringFront: { events.append("bringFront") },
            activate: { events.append("activate") }
        )
        #expect(events == ["open:journal", "bringFront", "activate"])
    }

    @Test func requestConfirmJournalMarkQueuesMarkConfirmationWhenSettingsClosed() {
        let state = AppState.forSnapshot()
        var opened: [String] = []
        var activated = 0
        state.requestConfirmJournalMark(
            openWindow: { opened.append($0) },
            activate: { activated += 1 }
        )
        #expect(state.pendingSettingsTab == "journal")
        #expect(state.pendingReaskJournalMark)
        #expect(opened == [SolstoneSceneID.settings.rawValue])
        #expect(activated == 1)
    }

    @Test func verdictClassIsExhaustiveOverFailureCausesAndNilTokens() {
        func expectedClass(for cause: JournalConnectionFailureCause) -> JournalWindowVerdictClass {
            switch cause {
            case .noRoute, .unreachable, .loopbackUnavailable:
                return .transient
            case .revoked, .keychainUnavailable, .mismatch, .notServing, .notEntitled:
                return .nonTransient
            }
        }

        let causes: [JournalConnectionFailureCause] = [
            .noRoute,
            .unreachable(nil),
            .unreachable("timeout"),
            .loopbackUnavailable,
            .revoked,
            .keychainUnavailable,
            .mismatch,
            .notServing,
            .notEntitled
        ]

        for cause in causes {
            let verdict = journalWindowVerdict(for: cause)
            #expect(
                journalWindowVerdictClass(failureCause: cause, axToken: verdict.axToken)
                    == expectedClass(for: cause)
            )
        }

        let connecting = journalWindowConnectingVerdict()
        #expect(
            journalWindowVerdictClass(failureCause: nil, axToken: connecting.axToken) == .transient
        )
        let connected = journalWindowConnectedVerdict()
        #expect(
            journalWindowVerdictClass(failureCause: nil, axToken: connected.axToken) == .transient
        )
        let disconnected = journalWindowDisconnectedVerdict()
        #expect(
            journalWindowVerdictClass(failureCause: nil, axToken: disconnected.axToken) == .nonTransient
        )
    }

    @Test func retryDispatchMatchesRecoveryActionAndRouteDoesNotDispatch() async {
        let retryCauses: [JournalConnectionFailureCause] = [
            .noRoute,
            .unreachable(nil),
            .loopbackUnavailable
        ]

        for cause in retryCauses {
            var recorded: [JournalConnectionRecoveryAction] = []
            var routed = 0
            let verdict = journalWindowVerdict(for: cause)
            let session = JournalWindowSession(
                resolveHomeBase: { .held },
                connectionVerdict: { verdict },
                recover: { recorded.append($0) },
                openSettings: { routed += 1 }
            )
            await session.performHonestyRetry()
            #expect(recorded == [journalConnectionRecoveryAction(for: cause)])
            #expect(routed == 0)
        }

        let routeCauses: [JournalConnectionFailureCause] = [
            .revoked,
            .keychainUnavailable,
            .mismatch,
            .notServing
        ]
        for cause in routeCauses {
            var recorded: [JournalConnectionRecoveryAction] = []
            var routed = 0
            let verdict = journalWindowVerdict(for: cause)
            let session = JournalWindowSession(
                resolveHomeBase: { .held },
                connectionVerdict: { verdict },
                recover: { recorded.append($0) },
                openSettings: { routed += 1 }
            )
            await session.performHonestyRetry()
            session.performHonestyRoute(routeRevoked: false)
            #expect(recorded.isEmpty)
            #expect(routed == 1)
        }

        var recorded: [JournalConnectionRecoveryAction] = []
        var routed = 0
        let disconnected = JournalWindowSession(
            resolveHomeBase: { .held },
            connectionVerdict: { journalWindowDisconnectedVerdict() },
            recover: { recorded.append($0) },
            openSettings: { routed += 1 }
        )
        await disconnected.performHonestyRetry()
        disconnected.performHonestyRoute(routeRevoked: false)
        #expect(recorded.isEmpty)
        #expect(routed == 1)
    }

    @Test func retryDisabledWhilePairingCoordinatorBusy() async {
        var recoveries = 0
        var busy = true
        let session = JournalWindowSession(
            resolveHomeBase: { .held },
            connectionVerdict: { journalWindowUnreachableVerdict() },
            pairingBusy: { busy },
            recover: { _ in recoveries += 1 }
        )
        await session.performHonestyRetry()
        #expect(recoveries == 0)
        #expect(session.isPairingBusy)
        #expect(!session.retryEnabled)
        busy = false
        #expect(!session.isPairingBusy)
        #expect(session.retryEnabled)
    }

    @Test func connectingToUnreachableFollowsLiveVerdictWithoutTokenBump() async {
        let box = JournalWindowLiveVerdict(journalWindowConnectingVerdict())
        let session = JournalWindowSession(
            resolveHomeBase: { .held },
            connectionVerdict: { box.value }
        )
        _ = await session.open(destination: .root)
        #expect(session.state == .held)
        #expect(session.headline == journalWindowConnectingVerdict().message)
        #expect(session.overlayAction == .none)

        box.value = journalWindowUnreachableVerdict()
        #expect(session.headline == journalWindowUnreachableVerdict().message)
        #expect(session.caption == journalWindowUnreachableVerdict().caption)
        #expect(session.overlayAction == .retry)
        #expect(session.overlayButtonTitle == UICopy.JOURNAL_WINDOW_RETRY)
    }

    @Test func latchPlusTransientHeldResolveEntersLinkDownFromLoadedLoadingAndError() {
        for phase in ["loaded", "loading", "error"] {
            var composition = JournalWindowComposition()
            let command = composition.open(
                destination: .root,
                resolvedBase: .url("https://journal.example"),
                verdictClass: .transient
            )!
            composition.noteMainFrameCommit(committedURL: command.url)
            switch phase {
            case "loaded":
                composition.handle(.finished(generation: command.generation))
            case "error":
                composition.handle(.failed(generation: command.generation, failure: .other))
            default:
                break
            }
            let dropped = composition.reload(resolvedBase: .held, verdictClass: .transient)
            #expect(dropped == nil)
            #expect(composition.state == .linkDown)
            #expect(composition.showsWebView)
            #expect(composition.state.axToken == "link_down")
        }

        var noLatch = JournalWindowComposition()
        _ = noLatch.open(
            destination: .root,
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )
        let held = noLatch.reload(resolvedBase: .held, verdictClass: .transient)
        #expect(held == nil)
        #expect(noLatch.state == .held)
        #expect(!noLatch.showsWebView)
    }

    @Test func nonTransientHeldResolveUnmountsFromLoadedLoadingErrorAndLinkDown() {
        for phase in ["loaded", "loading", "error", "linkDown"] {
            var composition = JournalWindowComposition()
            let command = composition.open(
                destination: .root,
                resolvedBase: .url("https://journal.example"),
                verdictClass: .transient
            )!
            composition.noteMainFrameCommit(committedURL: command.url)
            switch phase {
            case "loaded":
                composition.handle(.finished(generation: command.generation))
            case "error":
                composition.handle(.failed(generation: command.generation, failure: .other))
            case "linkDown":
                _ = composition.reload(resolvedBase: .held, verdictClass: .transient)
                #expect(composition.state == .linkDown)
            default:
                break
            }
            let dropped = composition.reload(resolvedBase: .held, verdictClass: .nonTransient)
            #expect(dropped == nil)
            #expect(composition.state == .held)
            #expect(!composition.showsWebView)
            #expect(!composition.hasDisplayedContent)
        }

        var composition = JournalWindowComposition()
        let command = composition.open(
            destination: .root,
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )!
        composition.noteMainFrameCommit(committedURL: command.url)
        _ = composition.reload(resolvedBase: .held, verdictClass: .transient)
        #expect(composition.state == .linkDown)
        let further = composition.reload(resolvedBase: .held, verdictClass: .transient)
        #expect(further == nil)
        #expect(composition.state == .linkDown)
        #expect(composition.showsWebView)
    }

    @Test func sessionNonTransientVerdictsUnmountFromLoadedAndFromLinkDown() async {
        let cases: [JournalConnectionVerdict] = [
            journalWindowRevokedVerdict(),
            journalWindowKeychainVerdict(),
            journalWindowDisconnectedVerdict(),
            journalWindowNotEntitledVerdict()
        ]

        for verdict in cases {
            let base = JournalWindowLiveBase(.url("https://journal.example"))
            let liveVerdict = JournalWindowLiveVerdict(verdict)
            let session = JournalWindowSession(
                resolveHomeBase: { base.value },
                connectionVerdict: { liveVerdict.value }
            )
            let seam = makeJournalWindowSeam(session: session)
            let command = await session.open(destination: .root)!
            completeJournalWindowLoad(command, seam: seam)
            #expect(session.state == .loaded)
            #expect(session.hasDisplayedContent)

            base.value = .held
            let dropped = await session.reloadRetainedDestination()
            #expect(dropped == nil)
            #expect(session.state == .held)
            #expect(!session.showsWebView)
            #expect(!session.hasDisplayedContent)
        }

        for verdict in cases {
            let base = JournalWindowLiveBase(.url("https://journal.example"))
            let liveVerdict = JournalWindowLiveVerdict(journalWindowUnreachableVerdict())
            let session = JournalWindowSession(
                resolveHomeBase: { base.value },
                connectionVerdict: { liveVerdict.value }
            )
            let seam = makeJournalWindowSeam(session: session)
            let command = await session.open(destination: .root)!
            completeJournalWindowLoad(command, seam: seam)
            base.value = .held
            let linkDown = await session.reloadRetainedDestination()
            #expect(linkDown == nil)
            #expect(session.state == .linkDown)
            #expect(session.showsWebView)
            #expect(session.hasDisplayedContent)

            liveVerdict.value = verdict
            let dropped = await session.reloadRetainedDestination()
            #expect(dropped == nil)
            #expect(session.state == .held)
            #expect(!session.showsWebView)
            #expect(!session.hasDisplayedContent)
        }
    }

    @Test func linkDownReturnComparesCommittedBaseAndDestination() {
        var composition = JournalWindowComposition()
        let destination = JournalWindowDestination(path: "/app/home", fragment: "event-1")!
        let command = composition.open(
            destination: destination,
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )!
        composition.noteMainFrameCommit(committedURL: command.url)
        composition.handle(.failed(generation: command.generation, failure: .other))
        #expect(composition.state == .error)
        _ = composition.reload(resolvedBase: .held, verdictClass: .transient)
        let preReturnGeneration = composition.generation
        let recovered = composition.reload(
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )
        #expect(recovered == nil)
        #expect(composition.state == .loaded)
        #expect(composition.generation == preReturnGeneration + 1)
        composition.handle(.failed(generation: command.generation, failure: .other))
        #expect(composition.state == .loaded)

        var fragmentComposition = JournalWindowComposition()
        let root = fragmentComposition.open(
            destination: .root,
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )!
        fragmentComposition.handle(.finished(generation: root.generation))
        fragmentComposition.noteMainFrameCommit(committedURL: root.url)
        fragmentComposition.applySameDocumentNavigation(
            url: URL(string: "https://journal.example/#section")!,
            baseURL: root.baseURL
        )
        _ = fragmentComposition.reload(resolvedBase: .held, verdictClass: .transient)
        let fragmentRecovered = fragmentComposition.reload(
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )
        #expect(fragmentRecovered == nil)
        #expect(fragmentComposition.state == .loaded)

        var destChange = JournalWindowComposition()
        let first = destChange.open(
            destination: .root,
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )!
        destChange.noteMainFrameCommit(committedURL: first.url)
        _ = destChange.reload(resolvedBase: .held, verdictClass: .transient)
        _ = destChange.open(
            destination: JournalWindowDestination(path: "/app/home")!,
            resolvedBase: .held,
            verdictClass: .transient
        )
        #expect(destChange.state == .linkDown)
        let loadedDifferentDest = destChange.reload(
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )
        #expect(loadedDifferentDest != nil)
        #expect(destChange.state == .loading)
        #expect(destChange.showsWebView)

        let furtherDrop = destChange.reload(resolvedBase: .held, verdictClass: .transient)
        #expect(furtherDrop == nil)
        #expect(destChange.state == .linkDown)
        #expect(destChange.state != .held)

        var differentBase = JournalWindowComposition()
        let original = differentBase.open(
            destination: .root,
            resolvedBase: .url("http://127.0.0.1:41000"),
            verdictClass: .transient
        )!
        differentBase.noteMainFrameCommit(committedURL: original.url)
        _ = differentBase.reload(resolvedBase: .held, verdictClass: .transient)
        let rebound = differentBase.reload(
            resolvedBase: .url("http://127.0.0.1:42000"),
            verdictClass: .transient
        )
        #expect(rebound != nil)
        #expect(differentBase.state == .loading)
        #expect(rebound?.url.absoluteString == "http://127.0.0.1:42000/")
    }

    @Test func automaticNavigationStaysQuietButTheFirstBlockedPressWakesTheRoute() async {
        var resolved: ResolvedHomeBase = .url("http://127.0.0.1:41000")
        var wakes = 0
        let session = JournalWindowSession(
            resolveHomeBase: { resolved },
            connectionVerdict: { journalWindowConnectingVerdict() },
            recover: { action in
                if case .coalescedReconnect = action { wakes += 1 }
            }
        )
        let seam = JournalWindowWebViewSeam(session: session, openExternalURL: { _ in true })
        let command = await session.open(destination: .root)!
        completeJournalWindowLoad(command, seam: seam)
        let address = URL(string: "http://127.0.0.1:41000/app/home#today")!
        session.rememberReadingPlace(address)
        session.rememberReadingPlace(URL(string: "https://outside.example/app/settings"))
        #expect(session.destination.fragment == "today")
        resolved = .held
        await session.reloadRetainedDestination()
        for user in [false, true, true] {
            let action = seam.decideNavigationAction(
                requestURL: address, targetFrameIsMainFrame: true, targetFrameIsNil: false,
                shouldPerformDownload: false, isUserInitiated: user
            )
            #expect(action == .cancel)
            #expect(session.showsHonestyOverlay(routeRevoked: false) == user)
        }
        await session.blockedReconnect?.value
        #expect(wakes == 1)
        resolved = .url("http://127.0.0.1:41000")
        let repeated = await session.reloadRetainedDestination()
        #expect(repeated == nil)
        #expect(session.state == .loaded)
    }

    @Test func linkDownPolicyCancelsMainFrameAndKeepsOffOriginExternal() async {
        var opened: [URL] = []
        var resolved: ResolvedHomeBase = .url("https://journal.example")
        let session = JournalWindowSession(
            resolveHomeBase: { resolved },
            connectionVerdict: { journalWindowUnreachableVerdict() }
        )
        let seam = JournalWindowWebViewSeam(session: session, openExternalURL: { opened.append($0); return true })
        let command = await session.open(destination: .root)!
        completeJournalWindowLoad(command, seam: seam)
        resolved = .held
        _ = await session.reloadRetainedDestination()
        #expect(session.state == .linkDown)
        let linkDownGeneration = session.generation

        let userInitiated = seam.decideNavigationAction(
            requestURL: URL(string: "https://journal.example/app/home")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: true
        )
        let continuation = seam.decideNavigationAction(
            requestURL: URL(string: "https://journal.example/app/home")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: false
        )
        let newWindow = seam.decideNewWindowNavigationAction(
            requestURL: URL(string: "https://journal.example/popout")!,
            targetFrameIsMainFrame: nil,
            targetFrameIsNil: true,
            shouldPerformDownload: false
        )
        let offOrigin = seam.decideNavigationAction(
            requestURL: URL(string: "https://outside.example/")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: true
        )
        let subframe = seam.decideNavigationAction(
            requestURL: URL(string: "https://outside.example/embed")!,
            targetFrameIsMainFrame: false,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: false
        )

        #expect(userInitiated == .cancel)
        #expect(continuation == .cancel)
        #expect(newWindow == .cancel)
        #expect(offOrigin == .cancel)
        #expect(opened == [URL(string: "https://outside.example/")!])
        #expect(subframe == .allow)
        #expect(session.state == .linkDown)
        #expect(session.loadCommand == nil)

        session.handle(.started(generation: linkDownGeneration))
        session.handle(.finished(generation: linkDownGeneration))
        session.handle(.failed(generation: linkDownGeneration, failure: .other))
        session.handle(.failed(generation: linkDownGeneration, failure: .selfInflictedCancellation))
        session.noteMainFrameCommit(committedURL: command.url)
        #expect(session.state == .linkDown)
        #expect(session.committedBaseURL == command.baseURL)

        session.handle(.contentProcessTerminated(generation: linkDownGeneration))
        #expect(session.state == .held)
        #expect(!session.hasDisplayedContent)
        #expect(!session.showsWebView)

        resolved = .url("https://journal.example")
        let afterDeath = await session.reloadRetainedDestination()
        #expect(afterDeath != nil)
        #expect(session.state == .loading)
    }

    @Test func inFlightCrossDocumentClickReloadsClickTargetOnReturn() {
        var composition = JournalWindowComposition()
        let command = composition.open(
            destination: .root,
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )!
        composition.noteMainFrameCommit(committedURL: command.url)
        composition.handle(.finished(generation: command.generation))
        _ = composition.beginUserInitiatedNavigation(
            url: URL(string: "https://journal.example/app/home")!,
            baseURL: command.baseURL
        )
        _ = composition.reload(resolvedBase: .held, verdictClass: .transient)
        #expect(composition.state == .linkDown)
        #expect(composition.destination == JournalWindowDestination(path: "/app/home")!)
        let returned = composition.reload(
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )
        #expect(returned?.url.absoluteString == "https://journal.example/app/home")
        #expect(composition.state == .loading)
    }

    @Test func samePortStormIssuesZeroLoadsAfterInitialCommit() {
        var connected = true
        let port = 41000
        func resolve() -> ResolvedHomeBase {
            connected ? .url("http://127.0.0.1:\(port)") : .held
        }

        var composition = JournalWindowComposition()
        let first = composition.open(destination: .root, resolvedBase: resolve(), verdictClass: .transient)!
        composition.noteMainFrameCommit(committedURL: first.url)
        var extraLoads = 0
        var sawHeld = false
        for _ in 0..<10 {
            connected = false
            let drop = composition.reload(resolvedBase: resolve(), verdictClass: .transient)
            #expect(drop == nil)
            if composition.state == .held {
                sawHeld = true
            }
            #expect(composition.state == .linkDown)
            connected = true
            let returned = composition.reload(resolvedBase: resolve(), verdictClass: .transient)
            if returned != nil {
                extraLoads += 1
            }
            #expect(composition.state != .held)
            #expect(composition.showsWebView)
        }
        #expect(extraLoads == 0)
        #expect(!sawHeld)
    }

    @Test func rebuiltListenerStormLoadsOncePerNewPortAndNeverUnmounts() {
        var connected = true
        var port = 41000
        func resolve() -> ResolvedHomeBase {
            connected ? .url("http://127.0.0.1:\(port)") : .held
        }

        var composition = JournalWindowComposition()
        let first = composition.open(destination: .root, resolvedBase: resolve(), verdictClass: .transient)!
        composition.noteMainFrameCommit(committedURL: first.url)
        var loads = 0
        var sawHeld = false
        var committedPort: Int?
        for index in 0..<10 {
            connected = false
            let drop = composition.reload(resolvedBase: resolve(), verdictClass: .transient)
            #expect(drop == nil)
            if composition.state == .held {
                sawHeld = true
            }
            #expect(composition.state == .linkDown)
            #expect(composition.showsWebView)
            connected = true
            port = 41001 + index
            let returned = composition.reload(resolvedBase: resolve(), verdictClass: .transient)
            if returned != nil {
                loads += 1
            }
            #expect(returned != nil)
            #expect(composition.state == .loading)
            #expect(composition.showsWebView)
            if index == 3, let returned {
                composition.noteMainFrameCommit(committedURL: returned.url)
                committedPort = port
            }
        }
        #expect(loads == 10)
        #expect(!sawHeld)

        connected = false
        _ = composition.reload(resolvedBase: resolve(), verdictClass: .transient)
        connected = true
        port = committedPort!
        let backToCommitted = composition.reload(resolvedBase: resolve(), verdictClass: .transient)
        #expect(backToCommitted == nil)
        #expect(composition.state == .loaded)
    }

    @Test func unboundCommitLatchesForTransientDrop() async {
        let latchedBase = JournalWindowLiveBase(.url("https://journal.example"))
        let latchedSession = JournalWindowSession(
            resolveHomeBase: { latchedBase.value },
            connectionVerdict: { journalWindowUnreachableVerdict() }
        )
        let latchedSeam = makeJournalWindowSeam(session: latchedSession)
        _ = await latchedSession.open(destination: .root)!
        latchedSeam.didCommit(
            navigation: NSObject(),
            committedDocumentURL: URL(string: "https://journal.example/")!
        )
        latchedBase.value = .held
        let latchedDrop = await latchedSession.reloadRetainedDestination()
        #expect(latchedDrop == nil)
        #expect(latchedSession.state == .linkDown)
        #expect(latchedSession.hasDisplayedContent)

        let unlatchedBase = JournalWindowLiveBase(.url("https://journal.example"))
        let unlatchedSession = JournalWindowSession(
            resolveHomeBase: { unlatchedBase.value },
            connectionVerdict: { journalWindowUnreachableVerdict() }
        )
        _ = await unlatchedSession.open(destination: .root)!
        unlatchedBase.value = .held
        let unlatchedDrop = await unlatchedSession.reloadRetainedDestination()
        #expect(unlatchedDrop == nil)
        #expect(unlatchedSession.state == .held)
        #expect(!unlatchedSession.hasDisplayedContent)
    }

    @Test func axLinkDownTokenAndRoutingIDs() {
        #expect(JournalWindowAXState.linkDown.axToken == "link_down")
        #expect(AXID.Journal.Browser.retry == "journal.browser.retry")
        #expect(AXID.Journal.Browser.openSettings == "journal.browser.openSettings")
        #expect(AXID.Journal.Browser.connectJournal == "journal.browser.connectJournal")
        #expect(AXContract.staticIDs.contains(AXID.Journal.Browser.openSettings))
        #expect(AXContract.staticIDs.contains(AXID.Journal.Browser.connectJournal))
        #expect(AXContract.vocabularies["JournalWindowAXState"]?.contains("link_down") == true)
    }

    @Test func unregisteredFailureBecomesErrorOnlyForCurrentLoadWithoutBindings() async {
        var composition = JournalWindowComposition()
        let command = composition.open(
            destination: .root,
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )!
        composition.handleUnregisteredFailure(isSelfInflictedCancellation: false)
        #expect(composition.state == .error)

        var loaded = JournalWindowComposition()
        let loadedCommand = loaded.open(
            destination: .root,
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )!
        loaded.noteMainFrameCommit(committedURL: loadedCommand.url)
        loaded.handle(.finished(generation: loadedCommand.generation))
        loaded.handleUnregisteredFailure(isSelfInflictedCancellation: false)
        #expect(loaded.state == .loaded)

        var userNav = JournalWindowComposition()
        let userCommand = userNav.open(
            destination: .root,
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )!
        userNav.handle(.finished(generation: userCommand.generation))
        userNav.noteMainFrameCommit(committedURL: userCommand.url)
        _ = userNav.beginUserInitiatedNavigation(
            url: URL(string: "https://journal.example/app/home")!,
            baseURL: userCommand.baseURL
        )
        #expect(userNav.loadCommand == nil)
        userNav.handleUnregisteredFailure(isSelfInflictedCancellation: false)
        #expect(userNav.state == .loading)

        let session = JournalWindowSession(resolveHomeBase: { .url("https://journal.example") })
        let seam = makeJournalWindowSeam(session: session)
        let load = await session.open(destination: .root)!
        seam.registerAppInitiatedLoad(navigation: NSObject(), generation: load.generation)
        seam.didFail(
            navigation: NSObject(),
            error: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        )
        #expect(session.state == .loading)

        var cancelled = JournalWindowComposition()
        _ = cancelled.open(
            destination: .root,
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )
        cancelled.handleUnregisteredFailure(isSelfInflictedCancellation: true)
        #expect(cancelled.state == .loading)

        var linkDown = JournalWindowComposition()
        let linkCommand = linkDown.open(
            destination: .root,
            resolvedBase: .url("https://journal.example"),
            verdictClass: .transient
        )!
        linkDown.noteMainFrameCommit(committedURL: linkCommand.url)
        _ = linkDown.reload(resolvedBase: .held, verdictClass: .transient)
        linkDown.handleUnregisteredFailure(isSelfInflictedCancellation: false)
        #expect(linkDown.state == .linkDown)

        _ = command
    }

    @Test func transientTunnelTransitionsPreserveDashboardLockWhileJournalChangesResetIt() async throws {
        for journalWindowOpen in [true, false] {
            let pairingA = pairing(instanceID: "journal-a", clientCertPEM: "cert-a-1", fingerprint: "fp-a")
            let pairingA2 = pairing(instanceID: "journal-a", clientCertPEM: "cert-a-2", fingerprint: "fp-a")
            let pairingB = pairing(instanceID: "journal-b", clientCertPEM: "cert-b-1", fingerprint: "fp-b")
            let store = PairingStore(pairing: pairingA)
            let lock = DashboardDeviceLock(
                enabled: true,
                save: { _ in },
                capability: { (true, true) },
                verify: { _, _ in true }
            )
            var closeTilesCount = 0
            lock.closeTiles = { closeTilesCount += 1 }

            let state = AppState.forSnapshot(
                triggerTunnelConnectedSync: { _ in },
                pairingStoring: store,
                pairingLoad: { try store.load() },
                dashboardLock: lock
            )
            if journalWindowOpen {
                state.didOpenWindow(.journal)
            }
            await state.reevaluateTunnelPairing()

            func seedAdmittedPolicy() async {
                lock.setActive(true)
                await lock.perform(.unlock)
                lock.policy(pinEnabled: true, seconds: 60)
                #expect(lock.admitted)
                #expect(lock.pinEnabled)
                #expect(lock.journalTimeoutSeconds == 60)
                #expect(lock.interval == 60)
            }

            await seedAdmittedPolicy()
            let baselineCloseTiles = closeTilesCount

            // Transient tunnel blips and route changes bump journalHomeBaseChangeToken but keep admission and tiles.
            state.handleTunnelLifecycleState(.connected(localPort: 41000, via: .lan))
            state.handleTunnelLifecycleState(.connecting)
            state.handleTunnelLifecycleState(.connected(localPort: 41000, via: .relay))
            state.handleTunnelLifecycleState(.connected(localPort: 42000, via: .lan))
            #expect(lock.admitted)
            #expect(lock.pinEnabled)
            #expect(lock.journalTimeoutSeconds == 60)
            #expect(lock.interval == 60)
            #expect(closeTilesCount == baselineCloseTiles)

            // Switch to Journal B resets admission, PIN policy, interval, and closes tiles.
            try store.save(pairingB)
            await state.reevaluateTunnelPairing()
            #expect(!lock.admitted)
            #expect(!lock.pinEnabled)
            #expect(lock.journalTimeoutSeconds == nil)
            #expect(lock.interval == 300)
            #expect(closeTilesCount == baselineCloseTiles + 1)

            // Direct re-pair with a new credential to Journal A resets lock state too.
            try store.save(pairingA)
            await state.reevaluateTunnelPairing()
            await seedAdmittedPolicy()
            let beforeDirectRepair = closeTilesCount
            try store.save(pairingA2)
            await state.reevaluateTunnelPairing()
            #expect(!lock.admitted)
            #expect(!lock.pinEnabled)
            #expect(lock.journalTimeoutSeconds == nil)
            #expect(lock.interval == 300)
            #expect(closeTilesCount == beforeDirectRepair + 1)

            // Unpair (store deleted) resets lock state.
            await seedAdmittedPolicy()
            let beforeUnpair = closeTilesCount
            try store.delete()
            await state.reevaluateTunnelPairing()
            #expect(!lock.admitted)
            #expect(!lock.pinEnabled)
            #expect(lock.journalTimeoutSeconds == nil)
            #expect(lock.interval == 300)
            #expect(closeTilesCount == beforeUnpair + 1)

            // Revocation resets lock state.
            try store.save(pairingA)
            await state.reevaluateTunnelPairing()
            await seedAdmittedPolicy()
            let beforeRevoke = closeTilesCount
            state.handleTunnelLifecycleState(.error(.revoked))
            #expect(!lock.admitted)
            #expect(!lock.pinEnabled)
            #expect(lock.journalTimeoutSeconds == nil)
            #expect(lock.interval == 300)
            #expect(closeTilesCount == beforeRevoke + 1)

            // Clearing journal mark confirmation resets lock state.
            state.handleTunnelLifecycleState(.connected(localPort: 41000, via: .lan))
            await seedAdmittedPolicy()
            let beforeMarkClear = closeTilesCount
            state.clearJournalMarkConfirmation()
            #expect(!lock.admitted)
            #expect(!lock.pinEnabled)
            #expect(lock.journalTimeoutSeconds == nil)
            #expect(lock.interval == 300)
            #expect(closeTilesCount == beforeMarkClear + 1)
        }
    }

    @Test func honestyAndLoadingOverlaysStayQuietAcrossBriefReconnectsAndInWindowNavigation() async throws {
        let base = JournalWindowLiveBase(.held)
        let verdict = JournalWindowLiveVerdict(journalWindowConnectingVerdict())
        final class LiveBool: @unchecked Sendable { var value = false }
        let markHeld = LiveBool()
        let session = JournalWindowSession(
            resolveHomeBase: { base.value },
            connectionVerdict: { verdict.value },
            markHeld: { markHeld.value }
        )
        let seam = makeJournalWindowSeam(session: session)

        // Cold held state shows honesty overlay even while connecting.
        _ = await session.open(destination: .root)
        #expect(session.state == .held)
        #expect(session.showsHonestyOverlay(routeRevoked: false))
        #expect(!session.showsLoadingOverlay)

        // Cold load shows loading overlay until content commits.
        base.value = .url("http://127.0.0.1:41000")
        verdict.value = journalWindowConnectedVerdict()
        let initial = try #require(await session.reloadRetainedDestination())
        #expect(session.state == .loading)
        #expect(!session.hasDisplayedContent)
        #expect(session.showsLoadingOverlay)
        #expect(!session.showsHonestyOverlay(routeRevoked: false))

        completeJournalWindowLoad(initial, seam: seam)
        #expect(session.state == .loaded)
        #expect(session.hasDisplayedContent)
        #expect(!session.showsLoadingOverlay)
        #expect(!session.showsHonestyOverlay(routeRevoked: false))

        // Ordinary in-window cross-document navigation does not flash loading overlay over displayed content.
        _ = session.beginUserInitiatedNavigation(
            url: URL(string: "http://127.0.0.1:41000/app/agents")!,
            baseURL: initial.baseURL
        )
        #expect(session.state == .loading)
        #expect(session.hasDisplayedContent)
        #expect(!session.showsLoadingOverlay)
        let navToken = NSObject()
        seam.didStartProvisionalNavigation(navToken)
        seam.didCommit(navigation: navToken, committedDocumentURL: URL(string: "http://127.0.0.1:41000/app/agents")!)
        seam.didFinish(navigation: navToken)
        #expect(session.state == .loaded)

        // Brief transient .connecting linkDown stays quiet while loaded.
        base.value = .held
        verdict.value = journalWindowConnectingVerdict()
        _ = await session.reloadRetainedDestination()
        #expect(session.state == .linkDown)
        #expect(session.isTransientConnectingVerdict)
        #expect(!session.showsHonestyOverlay(routeRevoked: false))

        // Connected axToken with nil failureCause also stays quiet during linkDown.
        verdict.value = journalWindowConnectedVerdict()
        #expect(!session.showsHonestyOverlay(routeRevoked: false))

        // Non-transient verdicts, mark held, and unpaired disconnected all surface honesty overlay during linkDown.
        let overlayVerdicts: [JournalConnectionVerdict] = [
            journalWindowUnreachableVerdict(),
            journalWindowNoRouteVerdict(),
            journalWindowLoopbackVerdict(),
            journalWindowNotEntitledVerdict(),
            journalWindowRevokedVerdict(),
            journalWindowKeychainVerdict(),
            journalWindowVerdict(for: .mismatch),
            journalWindowVerdict(for: .notServing),
            journalWindowDisconnectedVerdict(),
        ]
        for v in overlayVerdicts {
            verdict.value = v
            #expect(session.showsHonestyOverlay(routeRevoked: false), "expected honesty overlay for verdict \(v.axToken) cause=\(String(describing: v.failureCause))")
        }

        verdict.value = journalWindowConnectingVerdict()
        markHeld.value = true
        #expect(session.showsHonestyOverlay(routeRevoked: false))
        markHeld.value = false
        #expect(!session.showsHonestyOverlay(routeRevoked: false))

        // Owner clicking a blocked same-origin link during quiet linkDown surfaces honesty overlay immediately.
        let blocked = seam.decideNavigationAction(
            requestURL: URL(string: "http://127.0.0.1:41000/app/settings")!,
            targetFrameIsMainFrame: true,
            targetFrameIsNil: false,
            shouldPerformDownload: false,
            isUserInitiated: true
        )
        #expect(blocked == .cancel)
        #expect(session.linkDownInteractionAttempted)
        #expect(session.showsHonestyOverlay(routeRevoked: false))

        // Recovering on the same port clears linkDownInteractionAttempted so the next brief blip is quiet again.
        base.value = .url("http://127.0.0.1:41000")
        verdict.value = journalWindowConnectedVerdict()
        let recovered = await session.reloadRetainedDestination()
        #expect(recovered == nil)
        #expect(session.state == .loaded)
        #expect(!session.linkDownInteractionAttempted)

        base.value = .held
        verdict.value = journalWindowConnectingVerdict()
        _ = await session.reloadRetainedDestination()
        #expect(session.state == .linkDown)
        #expect(!session.showsHonestyOverlay(routeRevoked: false))

        // Same-Mac socialJoinHeldCard takes precedence over routeRevoked.
        let validSpaceRef = "at:space/did:plc:ewvi7nxzyoun6zhxrhs64oiz/app.solstone.memory.shared/3lbkxqpbsmt2c"
        session.presentSameMacHeldSocialJoin(
            SameMacHeldSocialJoinIntent(spaceRef: validSpaceRef, reason: .needsUpdate),
            destination: .root
        )
        #expect(session.state == .socialJoinHeld)
        #expect(!session.showsHonestyOverlay(routeRevoked: true))

        // Active social-join probe shows loading overlay even after prior displayed content.
        let store = InMemoryHeldSocialJoinStore()
        store.save(validSpaceRef)
        #expect(store.load() == validSpaceRef)
        actor ProbeHold {
            var continuation: CheckedContinuation<SocialStatusProbeResult, Never>?
            var startedWaiters: [CheckedContinuation<Void, Never>] = []
            func wait() async -> SocialStatusProbeResult {
                await withCheckedContinuation { cont in
                    continuation = cont
                    let waiters = startedWaiters
                    startedWaiters.removeAll()
                    for waiter in waiters {
                        waiter.resume()
                    }
                }
            }
            func waitUntilStarted() async {
                if continuation != nil { return }
                await withCheckedContinuation { startedWaiters.append($0) }
            }
            func release(_ result: SocialStatusProbeResult) {
                continuation?.resume(returning: result)
                continuation = nil
            }
        }
        let probeHold = ProbeHold()
        let probeSession = JournalWindowSession(
            resolveHomeBase: { .url("http://127.0.0.1:41000") },
            heldSocialJoinStore: store,
            probeSocialStatus: { _ in
                await probeHold.wait()
            }
        )
        let probeSeam = makeJournalWindowSeam(session: probeSession)
        let agentsDest = try #require(JournalWindowDestination(path: "/app/agents"))
        let agentsCmd = try #require(await probeSession.open(destination: agentsDest))
        completeJournalWindowLoad(agentsCmd, seam: probeSeam)
        let probeTask = Task { @MainActor in
            await probeSession.open(destination: .root)
        }
        await probeHold.waitUntilStarted()
        #expect(probeSession.state == .loading)
        #expect(probeSession.hasDisplayedContent)
        #expect(probeSession.showsLoadingOverlay)
        await probeHold.release(.needsUpdate)
        let afterProbe = await probeTask.value
        #expect(afterProbe == nil)
        #expect(probeSession.state == .loaded)
        #expect(probeSession.destination == agentsDest)
        #expect(!probeSession.showsLoadingOverlay)

        // Wire-up check on JournalWindow.swift.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let windowSource = try String(contentsOf: root.appendingPathComponent("Sources/solstone/JournalWindow.swift"), encoding: .utf8)
        #expect(windowSource.contains("session.showsHonestyOverlay(routeRevoked: routeRevoked)"))
        #expect(windowSource.contains("session.showsLoadingOverlay"))
        #expect(!windowSource.contains(".onChange(of: appState.journalHomeBaseChangeToken) { _, _ in appState.dashboardLock.changeJournal() }"))
    }

    @Test func refocusingLoadedJournalWithRootPreservesCurrentPageAcrossLoadedLoadingAndLinkDown() async throws {
        let base = JournalWindowLiveBase(.url("http://127.0.0.1:41000"))
        let verdict = JournalWindowLiveVerdict(journalWindowConnectedVerdict())
        let session = JournalWindowSession(
            resolveHomeBase: { base.value },
            connectionVerdict: { verdict.value }
        )
        let seam = makeJournalWindowSeam(session: session)
        let agents = try #require(JournalWindowDestination(path: "/app/agents"))

        let first = try #require(await session.open(destination: agents))
        completeJournalWindowLoad(first, seam: seam)
        let genAfterLoad = session.generation

        // 1. .loaded + same port: refocusing via .root is a no-op and preserves /app/agents.
        let refocusLoaded = await session.open(destination: .root)
        #expect(refocusLoaded == nil)
        #expect(session.destination == agents)
        #expect(session.generation == genAfterLoad)
        #expect(session.state == .loaded)

        // 2. .loading (with displayed content) + same port: preserves /app/agents without clobbering to /.
        _ = session.beginUserInitiatedNavigation(
            url: URL(string: "http://127.0.0.1:41000/app/agents")!,
            baseURL: first.baseURL
        )
        let genWhileLoading = session.generation
        #expect(session.state == .loading)
        let refocusLoading = await session.open(destination: .root)
        #expect(refocusLoading == nil)
        #expect(session.destination == agents)
        #expect(session.generation == genWhileLoading)

        let navToken = NSObject()
        seam.didStartProvisionalNavigation(navToken)
        seam.didCommit(navigation: navToken, committedDocumentURL: URL(string: "http://127.0.0.1:41000/app/agents")!)
        seam.didFinish(navigation: navToken)

        // 3. .linkDown + same port: refocusing recovers .linkDown -> .loaded on /app/agents without reload.
        base.value = .held
        verdict.value = journalWindowConnectingVerdict()
        _ = await session.reloadRetainedDestination()
        #expect(session.state == .linkDown)
        base.value = .url("http://127.0.0.1:41000")
        verdict.value = journalWindowConnectedVerdict()
        let refocusLinkDown = await session.open(destination: .root)
        #expect(refocusLinkDown == nil)
        #expect(session.state == .loaded)
        #expect(session.destination == agents)

        // 4. Rotated port: refocusing via .root reloads on the new port at /app/agents (not /).
        base.value = .url("http://127.0.0.1:42000")
        let rotated = try #require(await session.open(destination: .root))
        #expect(rotated.url.absoluteString == "http://127.0.0.1:42000/app/agents")
        completeJournalWindowLoad(rotated, seam: seam)

        // 5. Negative twin: explicit non-root deep link still navigates in place.
        let deepLink = try #require(JournalWindowDestination(path: "/app/home", fragment: "section"))
        let deepCmd = try #require(await session.open(destination: deepLink))
        #expect(deepCmd.url.absoluteString == "http://127.0.0.1:42000/app/home#section")
        #expect(session.destination == deepLink)

        // 6. Negative twin: errored state still reloads root cleanly when opened with .root.
        let errNav = NSObject()
        seam.registerAppInitiatedLoad(navigation: errNav, generation: deepCmd.generation)
        seam.didFail(navigation: errNav, isSelfInflictedCancellation: false)
        #expect(session.state == .error)
        let afterError = try #require(await session.open(destination: .root))
        #expect(afterError.url.absoluteString == "http://127.0.0.1:42000/")
    }

    @Test func processTerminationReattachesExportEmitterOnReloadAndDismantleLeavesZeroListeners() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let importData = try Data(contentsOf: root.appendingPathComponent("Sources/solstone/Resources/import-host-contract.json"))
        let exportData = try Data(contentsOf: root.appendingPathComponent("Sources/solstone/Resources/export-host-contract.json"))
        let importContract = try #require(JournalImportContract(data: importData))
        let exportContract = try #require(JournalExportContract(data: exportData))
        let manager = JournalExportTransferManager(prepareRequest: { _ in })
        let session = JournalWindowSession(resolveHomeBase: { .url("http://127.0.0.1:41000") })
        let coordinator = JournalWebView.Coordinator(
            session: session,
            openExternalURL: { _ in true },
            exportTransferManager: manager,
            importContract: importContract,
            authContract: nil,
            exportContract: exportContract
        )
        let importHost = try #require(coordinator.importHost)
        #expect(manager.statusListenerCount == 0, "must not attach listener before webView is mounted")

        let frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        let config = JournalWebView.makeConfiguration(dataStore: .nonPersistent(), importHost: importHost)
        let webView = WKWebView(frame: frame, configuration: config)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        importHost.webView = webView
        webView.navigationDelegate = coordinator
        defer {
            coordinator.tearDown()
            webView.navigationDelegate = nil
            window.contentView = nil
            window.close()
        }
        #expect(manager.statusListenerCount == 1)
        _ = await session.open(destination: .root)
        let baseURL = URL(string: "http://127.0.0.1:41000/")!

        func loadListenerHTML(title: String) async throws {
            let html = """
            <!doctype html><title>\(title)</title><script>
            window.__exportEvents = [];
            window.addEventListener('\(exportContract.event)', (e) => window.__exportEvents.push(e.detail.phase));
            </script>
            """
            webView.loadHTMLString(html, baseURL: baseURL)
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while ContinuousClock.now < deadline {
                if try await webView.evaluateJavaScript("document.title") as? String == title {
                    return
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            Issue.record("listener HTML \(title) did not finish loading")
        }

        try await loadListenerHTML(title: "export-ready-1")
        manager.publishStatusForTesting(JournalExportStatusSnapshot(phase: "downloading"))
        try await Task.sleep(for: .milliseconds(100))
        let beforeTermination = try await webView.evaluateJavaScript("window.__exportEvents") as? [String]
        #expect(beforeTermination == ["downloading"])

        // Content-process termination detaches the emitter, keeping webView reference for recovery.
        coordinator.webViewWebContentProcessDidTerminate(webView)
        #expect(manager.statusListenerCount == 0)
        #expect(importHost.webView === webView)

        // Reloading and committing on the retained WKWebView re-attaches the emitter and delivers events again.
        try await loadListenerHTML(title: "export-ready-2")
        coordinator.webView(webView, didCommit: nil)
        #expect(manager.statusListenerCount == 1)
        manager.publishStatusForTesting(JournalExportStatusSnapshot(phase: "verifying"))
        try await Task.sleep(for: .milliseconds(100))
        let afterRecovery = try await webView.evaluateJavaScript("window.__exportEvents") as? [String]
        #expect(afterRecovery == ["verifying"])

        // Negative twin: permanent dismantle tearDown clears webView, leaves zero listeners, and stays detached.
        coordinator.tearDown()
        #expect(importHost.webView == nil)
        #expect(manager.statusListenerCount == 0)
        coordinator.webView(webView, didCommit: nil)
        #expect(manager.statusListenerCount == 0)
    }
}

@MainActor
private final class JournalWindowLiveRouteAuthority {
    var authorized: Bool

    init(_ authorized: Bool) {
        self.authorized = authorized
    }
}

@MainActor
private final class JournalWindowLiveVerdict {
    var value: JournalConnectionVerdict

    init(_ value: JournalConnectionVerdict) {
        self.value = value
    }
}

@MainActor
private final class JournalWindowLiveBase {
    var value: ResolvedHomeBase

    init(_ value: ResolvedHomeBase) {
        self.value = value
    }
}

@MainActor
private func journalWindowReducerVerdict(
    state: TunnelLifecycleState,
    presented: PresentedJournalConnection = .offline,
    hasPersistedPairing: Bool = true,
    isTunnelManaged: Bool = true
) -> JournalConnectionVerdict {
    TunnelLifecycleOwner.reduceConnectionVerdict(
        state: state,
        presented: presented,
        hasPersistedPairing: hasPersistedPairing,
        isTunnelManaged: isTunnelManaged
    )
}

@MainActor
private func journalWindowConnectingVerdict() -> JournalConnectionVerdict {
    journalWindowReducerVerdict(state: .connecting, presented: .connecting)
}

@MainActor
private func journalWindowDisconnectedVerdict() -> JournalConnectionVerdict {
    journalWindowReducerVerdict(state: .disconnected, hasPersistedPairing: false)
}

@MainActor
private func journalWindowConnectedVerdict() -> JournalConnectionVerdict {
    journalWindowReducerVerdict(state: .connected(localPort: 41000, via: .relay), presented: .connected)
}

@MainActor
private func journalWindowNoRouteVerdict() -> JournalConnectionVerdict {
    journalWindowReducerVerdict(state: .disconnected, isTunnelManaged: false)
}

@MainActor
private func journalWindowUnreachableVerdict() -> JournalConnectionVerdict {
    journalWindowReducerVerdict(state: .disconnected, isTunnelManaged: true)
}

@MainActor
private func journalWindowLoopbackVerdict() -> JournalConnectionVerdict {
    journalWindowReducerVerdict(state: .error(.loopbackUnavailable))
}

@MainActor
private func journalWindowRevokedVerdict() -> JournalConnectionVerdict {
    journalWindowReducerVerdict(state: .error(.revoked))
}

@MainActor
private func journalWindowKeychainVerdict() -> JournalConnectionVerdict {
    journalWindowReducerVerdict(state: .error(.keychainUnavailable))
}

@MainActor
private func journalWindowNotEntitledVerdict() -> JournalConnectionVerdict {
    journalWindowReducerVerdict(state: .error(.notEntitled))
}

@MainActor
private func journalWindowVerdict(for cause: JournalConnectionFailureCause) -> JournalConnectionVerdict {
    switch cause {
    case .noRoute:
        return journalWindowNoRouteVerdict()
    case .unreachable:
        return journalWindowUnreachableVerdict()
    case .loopbackUnavailable:
        return journalWindowLoopbackVerdict()
    case .revoked:
        return journalWindowRevokedVerdict()
    case .keychainUnavailable:
        return journalWindowKeychainVerdict()
    case .notEntitled:
        return journalWindowNotEntitledVerdict()
    case .mismatch:
        return JournalConnectionVerdict(
            severity: .attention,
            message: journalWindowUnreachableVerdict().message,
            caption: nil,
            axToken: PairingConnectionAXState.mismatch.axToken,
            failureCause: .mismatch
        )
    case .notServing:
        return JournalConnectionVerdict(
            severity: .attention,
            message: journalWindowUnreachableVerdict().message,
            caption: nil,
            axToken: PairingConnectionAXState.notServing.axToken,
            failureCause: .notServing
        )
    }
}

@MainActor
private final class JournalURLOpenProbe {
    var opened: [URL] = []
    var posted = false
}

@MainActor
private func observeOpenJournalWindow(_ probe: JournalURLOpenProbe) -> NSObjectProtocol {
    NotificationCenter.default.addObserver(
        forName: .openJournalWindow,
        object: nil,
        queue: nil
    ) { _ in
        MainActor.assumeIsolated {
            probe.posted = true
        }
    }
}

@MainActor
private struct PanelPage {
    let webView: WKWebView
    let window: NSWindow
    let coordinator: JournalWebView.Coordinator

    static func open() async throws -> PanelPage {
        let coordinator = JournalWebView.Coordinator(
            session: JournalWindowSession(resolveHomeBase: { .held }),
            openExternalURL: { _ in true }
        )
        let frame = NSRect(x: 0, y: 0, width: 480, height: 360)
        let webView = WKWebView(frame: frame)
        webView.uiDelegate = coordinator
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        let page = PanelPage(webView: webView, window: window, coordinator: coordinator)
        webView.loadHTMLString("<!doctype html><title>ready</title>", baseURL: nil)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            if try await webView.evaluateJavaScript("document.title") as? String == "ready" { return page }
            try await Task.sleep(for: .milliseconds(50))
        }
        page.close()
        throw PanelPageError.notReady
    }

    func waitForOpenSheet() async throws -> NSAlert {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            if let alert = coordinator.panels.openAlert, window.attachedSheet === alert.window { return alert }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw PanelPageError.noSheet
    }

    func close() {
        coordinator.tearDown()
        webView.uiDelegate = nil
        window.close()
    }
}

private enum PanelPageError: Error {
    case notReady
    case noSheet
}

@MainActor
private func makeJournalWindowSeam(session: JournalWindowSession) -> JournalWindowWebViewSeam {
    JournalWindowWebViewSeam(session: session, openExternalURL: { _ in true })
}

@MainActor
private func completeJournalWindowLoad(
    _ command: JournalWindowLoadCommand,
    seam: JournalWindowWebViewSeam,
    committedURL: URL? = nil
) {
    let navigation = NSObject()
    seam.registerAppInitiatedLoad(navigation: navigation, generation: command.generation)
    seam.didCommit(navigation: navigation, committedDocumentURL: committedURL ?? command.url)
    seam.didFinish(navigation: navigation)
}

private actor JournalWindowResolvedBaseSequence {
    private var values: [ResolvedHomeBase]
    private(set) var callCount = 0

    init(_ values: [ResolvedHomeBase]) {
        self.values = values
    }

    func next() -> ResolvedHomeBase {
        callCount += 1
        if values.count > 1 {
            return values.removeFirst()
        }
        return values.first ?? .held
    }
}

@MainActor
private final class RefusalMessages {
    var messages: [String] = []
}

@MainActor
private final class AnchorLog {
    var anchors: [JournalLocalAnchor] = []
}

@MainActor
private final class TargetLog {
    var targets: [String] = []
}
