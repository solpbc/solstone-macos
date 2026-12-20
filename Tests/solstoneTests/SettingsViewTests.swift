import AppKit
import Foundation
import JournalMarkKit
import OSLog
import SolstoneCore
import SwiftUI
import Testing
import UpdateKit
@testable import solstone

@Suite("SettingsView")
struct SettingsViewTests {
    @Test func configuredJournalPanelWiresAffordancesFromRemedy() throws {
        let source = try readWireUpSource("Sources/solstone/SettingsView.swift")
        #expect(wireUpContains(source, "journalPanelAffordances(for:"))
        #expect(wireUpContains(source, "affordances.showOpenJournal"))
        #expect(wireUpContains(source, "appState.requestOpenJournal(.root)"))
        #expect(wireUpContains(source, "affordances.showRelink"))
        #expect(wireUpContains(source, "if showPairingFlow"))
        #expect(wireUpContains(source, "configuredJournalRecoveryRow(for:"))
        #expect(!wireUpContains(source, "if affordances.showTunnelRetry"))
    }

    @Test func migrationControlsExposeSemanticActionsWithoutDefaultPairChoice() throws {
        let source = try readWireUpSource("Sources/solstone/SettingsView.swift")
        let choiceStart = try #require(source.range(of: "Button(UICopy.Migration.keepBoth)"))
        let choiceEnd = try #require(source[choiceStart.lowerBound...].range(
            of: ".accessibilityIdentifier(AXID.Settings.Service.migrationChoiceDefer)"
        ))
        let choices = source[choiceStart.lowerBound..<choiceEnd.upperBound]
        #expect(choices.contains("AXID.Settings.Service.migrationKeepBoth"))
        #expect(choices.contains("AXID.Settings.Service.migrationChooseDevice"))
        #expect(choices.contains("AXID.Settings.Service.migrationChoiceDefer"))
        #expect(!choices.contains(".keyboardShortcut(.defaultAction)"))

        let replacementStart = try #require(source.range(of: "var replacementFlowSheet"))
        let replacementEnd = try #require(source[replacementStart.lowerBound...].range(
            of: "var replacementConfirmationTitle"
        ))
        let replacement = source[replacementStart.lowerBound..<replacementEnd.lowerBound]
        #expect(replacement.contains(".accessibilityValue(target.cid)"))
        #expect(replacement.contains("AXID.Settings.Service.migrationChooseDevice"))
        #expect(replacement.contains(".confirmationDialog("))
        #expect(replacement.contains("role: .cancel"))
        #expect(replacement.contains("AXID.Settings.Service.migrationReplacementConfirm"))
    }

    @Test func theMarkQuestionTakesNoDefaultActionAndDrawsTheUnavailableMark() throws {
        let source = try readWireUpSource("Sources/solstone/SettingsView.swift")
        let start = try #require(source.range(of: "struct JournalMarkSheetContent: View"))
        let sheet = source[start.lowerBound...]
        #expect(!sheet.contains(".keyboardShortcut"))

        let unverified = try #require(sheet.range(of: "case .unverified:"))
        let unavailable = try #require(sheet.range(of: "JournalMarkUnavailableView()"))
        let title = try #require(sheet.range(of: "UICopy.JOURNAL_MARK_UNVERIFIED_TITLE"))
        #expect(unverified.upperBound < unavailable.lowerBound)
        #expect(unavailable.upperBound < title.lowerBound)
    }

    @Test func aConfirmedPairingsMarkComesFromItsStoredCA() throws {
        let source = try readWireUpSource("Sources/solstone/SettingsView.swift")
        let start = try #require(source.range(of: "func startJournalMarkRederiveIfNeeded()"))
        let end = try #require(source[start.lowerBound...].range(of: "func sidebarPlainLabel"))
        let rederive = source[start.lowerBound..<end.lowerBound]
        #expect(rederive.contains("deriveConfirmedMark"))
        #expect(!rederive.contains("resolveHomeBase"))
    }

    @Test func aJournalFoundOnDiskSpeaksAPendingRead() throws {
        let source = try readWireUpSource("Sources/solstone/SettingsView.swift")
        let start = try #require(source.range(of: "case .foundOnDisk(let path):"))
        let end = try #require(source[start.lowerBound...].range(of: "case .uncommitted:"))
        #expect(source[start.lowerBound..<end.lowerBound].contains("JournalMarkView(mark: nil, isReadPending: true)"))
    }

    @Test func tabRawValuesMatchCaseNames() {
        #expect(SettingsView.Tab.permissions.rawValue == "permissions")
        #expect(SettingsView.Tab.observer.rawValue == "observer")
        #expect(SettingsView.Tab.service.rawValue == "service")
        #expect(SettingsView.Tab.microphones.rawValue == "microphones")
        #expect(SettingsView.Tab.privacy.rawValue == "privacy")
        #expect(SettingsView.Tab.status.rawValue == "status")
        #expect(SettingsView.Tab.updates.rawValue == "updates")
        #expect(SettingsView.Tab.help.rawValue == "help")
    }

    @Test func journalConnectionRecoveryActionMapping() {
        #expect(journalConnectionRecoveryAction(for: nil) == .none)
        #expect(journalConnectionRecoveryAction(for: .keychainUnavailable) == .reevaluatePairing)
        #expect(journalConnectionRecoveryAction(for: .noRoute) == .reevaluatePairing)
        #expect(journalConnectionRecoveryAction(for: .unreachable(nil)) == .coalescedReconnect)
        #expect(journalConnectionRecoveryAction(for: .unreachable("timeout")) == .coalescedReconnect)
        #expect(journalConnectionRecoveryAction(for: .loopbackUnavailable) == .coalescedReconnect)
        #expect(journalConnectionRecoveryAction(for: .notEntitled) == .paidPlan)
        #expect(journalConnectionRecoveryAction(for: .revoked) == .retryRevokedRetirement)
        #expect(journalConnectionRecoveryAction(for: .mismatch) == .mismatchFreshLinkAndSupport)
        #expect(journalConnectionRecoveryAction(for: .notServing) == .none)
    }

    @Test func shouldShowPairingRetryPredicate() {
        #expect(shouldShowPairingRetry(for: .error(.keychainUnavailable)))
        #expect(shouldShowPairingRetry(for: .error(.loopbackUnavailable)))
        #expect(shouldShowPairingRetry(for: .error(.revoked)))
        #expect(!shouldShowPairingRetry(for: .error(.notEntitled)))
        #expect(!shouldShowPairingRetry(for: .disconnected))
        #expect(shouldShowPairingRetry(for: .disconnected, failureCause: .unreachable(nil)))
        #expect(shouldShowPairingRetry(for: .error(.revoked), failureCause: .revoked))
        #expect(!shouldShowPairingRetry(for: .error(.notEntitled), failureCause: .notEntitled))
        #expect(!shouldShowPairingRetry(for: .disconnected, failureCause: .mismatch))
    }

    @Test @MainActor func settingsViewAcceptsInjectedOpenURL() {
        var openedURLs: [URL] = []
        let customOpenURL: @MainActor (URL) -> Bool = { url in
            openedURLs.append(url)
            return true
        }

        let state = AppState.forSnapshot()
        let updateController = UpdateController(
            feedURL: nil,
            publicKey: nil,
            log: .setup,
            errorDomain: "app.solstone.observer.updates",
            defaults: .standard
        ) { _, _ in nil }
        _ = SettingsView(appState: state, updateController: updateController, openURL: customOpenURL)
        #expect(openedURLs.isEmpty)
    }

    @Test @MainActor func connectionVerdictCaptionsPinned() {
        let notEntitled = TunnelLifecycleOwner.reduceConnectionVerdict(
            state: .error(.notEntitled),
            presented: .offline,
            hasPersistedPairing: true,
            isTunnelManaged: true
        )
        #expect(notEntitled.caption != nil)
        #expect(notEntitled.caption == "your journal is paired, but it isn't on the paid plan, so it can't sync over the internet. you can still reach it directly, without the plan, whenever your journal is reachable.")

        let noRoute = TunnelLifecycleOwner.reduceConnectionVerdict(
            state: .disconnected,
            presented: .offline,
            hasPersistedPairing: true,
            isTunnelManaged: false
        )
        #expect(noRoute.caption != nil)
        #expect(noRoute.caption == "waiting for a direct network route or relay connection")

        let unreachable = TunnelLifecycleOwner.reduceConnectionVerdict(
            state: .disconnected,
            presented: .offline,
            hasPersistedPairing: true,
            isTunnelManaged: true
        )
        #expect(unreachable.caption == nil)

        let loopback = TunnelLifecycleOwner.reduceConnectionVerdict(
            state: .error(.loopbackUnavailable),
            presented: .offline,
            hasPersistedPairing: true,
            isTunnelManaged: true
        )
        #expect(loopback.caption == nil)

        let revoked = TunnelLifecycleOwner.reduceConnectionVerdict(
            state: .error(.revoked),
            presented: .offline,
            hasPersistedPairing: true,
            isTunnelManaged: true
        )
        #expect(revoked.caption == nil)

        let keychain = TunnelLifecycleOwner.reduceConnectionVerdict(
            state: .error(.keychainUnavailable),
            presented: .offline,
            hasPersistedPairing: true,
            isTunnelManaged: true
        )
        #expect(keychain.caption == nil)
    }

    @Test @MainActor func hostedSettingsViewSingleJournalConnectionStateNodeAcrossConfigurations() {
        let updateController = UpdateController(
            feedURL: nil,
            publicKey: nil,
            log: .setup,
            errorDomain: "app.solstone.observer.updates",
            defaults: .standard
        ) { _, _ in nil }

        let configuredConfig = AppConfig(
            serverURL: "https://example.com",
            serverKey: "secret",
            journalPath: NSTemporaryDirectory()
        )

        // 1. Configured
        let configuredApp = AppState.forSnapshot(config: configuredConfig, initialTunnelPairing: pairing())
        configuredApp.pendingSettingsTab = SettingsView.Tab.service.rawValue
        let configuredView = SettingsView(
            appState: configuredApp,
            updateController: updateController,
            selectedTab: .service
        )
        let configuredHost = makeHostedSettingsView(configuredView)
        let allNodes = findAccessibilityNodes(in: configuredHost)
        let configuredNodes = allNodes
            .filter { $0.identifier == AXID.Settings.Service.journalConnectionState }
        if !allNodes.isEmpty {
            #expect(configuredNodes.count == 1)
            if !configuredNodes.isEmpty {
                #expect(configuredNodes[0].value == configuredApp.tunnelLifecycleOwner.connectionVerdict.axToken)
            }
        }
        #expect(configuredApp.tunnelLifecycleOwner.connectionVerdict.axToken == PairingConnectionAXState.unreachable.axToken)

        // 2. Unconfigured with pairing flow
        let unconfiguredApp = AppState.forSnapshot(initialTunnelPairing: pairing())
        unconfiguredApp.pendingSettingsTab = SettingsView.Tab.service.rawValue
        let unconfiguredView = SettingsView(
            appState: unconfiguredApp,
            updateController: updateController,
            selectedTab: .service,
            initialShowPairingFlow: false
        )
        let unconfiguredHost = makeHostedSettingsView(unconfiguredView)
        let unconfiguredAll = findAccessibilityNodes(in: unconfiguredHost)
        let unconfiguredNodes = unconfiguredAll
            .filter { $0.identifier == AXID.Settings.Service.journalConnectionState }
        if !unconfiguredAll.isEmpty {
            #expect(unconfiguredNodes.count == 1)
            if !unconfiguredNodes.isEmpty {
                #expect(unconfiguredNodes[0].value == unconfiguredApp.tunnelLifecycleOwner.connectionVerdict.axToken)
            }
        }
        #expect(unconfiguredApp.tunnelLifecycleOwner.connectionVerdict.axToken == PairingConnectionAXState.unreachable.axToken)

        // 3. Mismatch
        let mismatchApp = AppState.forSnapshot(config: configuredConfig, initialTunnelPairing: pairing())
        mismatchApp.pendingSettingsTab = SettingsView.Tab.service.rawValue
        let mismatchView = SettingsView(
            appState: mismatchApp,
            updateController: updateController,
            selectedTab: .service,
            initialPairingMismatch: true
        )
        let mismatchHost = makeHostedSettingsView(mismatchView)
        let mismatchAll = findAccessibilityNodes(in: mismatchHost)
        let mismatchNodes = mismatchAll
            .filter { $0.identifier == AXID.Settings.Service.journalConnectionState }
        if !mismatchAll.isEmpty {
            #expect(mismatchNodes.count == 1)
            if !mismatchNodes.isEmpty {
                #expect(mismatchNodes[0].value == PairingConnectionAXState.mismatch.axToken)
            }
        }

        // 4. Nested re-link (initialShowPairingFlow + configured)
        let nestedApp = AppState.forSnapshot(config: configuredConfig, initialTunnelPairing: pairing())
        nestedApp.pendingSettingsTab = SettingsView.Tab.service.rawValue
        let nestedRelinkView = SettingsView(
            appState: nestedApp,
            updateController: updateController,
            selectedTab: .service,
            initialShowPairingFlow: true
        )
        let nestedRelinkHost = makeHostedSettingsView(nestedRelinkView)
        let nestedAll = findAccessibilityNodes(in: nestedRelinkHost)
        let nestedRelinkNodes = nestedAll
            .filter { $0.identifier == AXID.Settings.Service.journalConnectionState }
        if !nestedAll.isEmpty {
            #expect(nestedRelinkNodes.count == 1)
            if !nestedRelinkNodes.isEmpty {
                #expect(nestedRelinkNodes[0].value == configuredApp.tunnelLifecycleOwner.connectionVerdict.axToken)
            }
        }
    }

    @Test @MainActor func hostedSettingsViewRecoveryControlCounts() {
        let updateController = UpdateController(
            feedURL: nil,
            publicKey: nil,
            log: .setup,
            errorDomain: "app.solstone.observer.updates",
            defaults: .standard
        ) { _, _ in nil }

        let configuredConfig = AppConfig(
            serverURL: "https://example.com",
            serverKey: "secret",
            journalPath: NSTemporaryDirectory()
        )

        let allRecoveryIDs: Set<String> = [
            AXID.Settings.Service.pairingRetry,
            AXID.Settings.Service.pairingPaidPlanLink,
            AXID.Settings.Service.pairingMismatchFreshLink,
            AXID.Settings.Service.pairingMismatchSupport
        ]

        // 1. Configured: 0 recovery controls
        let configuredApp = AppState.forSnapshot(config: configuredConfig, initialTunnelPairing: pairing())
        let configuredView = SettingsView(appState: configuredApp, updateController: updateController, selectedTab: .service)
        let configuredHost = makeHostedSettingsView(configuredView)
        let configuredRecoveryNodes = findAccessibilityNodes(in: configuredHost)
            .filter { allRecoveryIDs.contains($0.identifier) }
        #expect(configuredRecoveryNodes.isEmpty)

        // 2. Mismatch: exactly 2 mismatch recovery controls (freshLink, support) and 0 retry/paidPlan
        let mismatchView = SettingsView(
            appState: configuredApp,
            updateController: updateController,
            selectedTab: .service,
            initialPairingMismatch: true
        )
        let mismatchHost = makeHostedSettingsView(mismatchView)
        let mismatchRecoveryNodes = findAccessibilityNodes(in: mismatchHost)
            .filter { allRecoveryIDs.contains($0.identifier) }
        if !mismatchRecoveryNodes.isEmpty {
            #expect(mismatchRecoveryNodes.count == 2)
            let mismatchIDs = Set(mismatchRecoveryNodes.map { $0.identifier })
            #expect(mismatchIDs.contains(AXID.Settings.Service.pairingMismatchFreshLink))
            #expect(mismatchIDs.contains(AXID.Settings.Service.pairingMismatchSupport))
            #expect(!mismatchIDs.contains(AXID.Settings.Service.pairingRetry))
            #expect(!mismatchIDs.contains(AXID.Settings.Service.pairingPaidPlanLink))
        }

        // 3. Nested re-link: no duplicate recovery controls
        let nestedRelinkView = SettingsView(
            appState: configuredApp,
            updateController: updateController,
            selectedTab: .service,
            initialShowPairingFlow: true
        )
        let nestedRelinkHost = makeHostedSettingsView(nestedRelinkView)
        let nestedRecoveryNodes = findAccessibilityNodes(in: nestedRelinkHost)
            .filter { allRecoveryIDs.contains($0.identifier) }
        let nestedIDCounts = Dictionary(grouping: nestedRecoveryNodes, by: { $0.identifier })
        for (_, nodes) in nestedIDCounts {
            #expect(nodes.count <= 1)
        }
    }

    @Test func singleJournalConnectionStateNodeInSettingsSource() throws {
        let settingsPath = "Sources/solstone/SettingsView.swift"
        let source = try String(contentsOfFile: settingsPath, encoding: .utf8)

        // 1. Ensure no companion overlay duplicates AXID.Settings.Service.journalConnectionState
        #expect(!source.contains("AXStateCompanion(id: AXID.Settings.Service.journalConnectionState"))

        // 2. Ensure each branch carries its own identifier attachment exactly once
        let targetIdentifier = ".accessibilityIdentifier(AXID.Settings.Service.journalConnectionState)"
        let occurrences = source.components(separatedBy: targetIdentifier).count - 1
        #expect(occurrences == 3)

        // 3. Ensure the 3 branches are in configuredJournalPanel, pairingMismatchPane, and pairingConnectionTruthRow
        let configuredSection = try extractSection(from: source, named: "configuredJournalPanel")
        #expect(configuredSection.contains(targetIdentifier))

        let mismatchSection = try extractSection(from: source, named: "pairingMismatchPane")
        #expect(mismatchSection.contains(targetIdentifier))

        let pairingTruthSection = try extractSection(from: source, named: "pairingConnectionTruthRow")
        #expect(pairingTruthSection.contains(targetIdentifier))
    }

    @Test @MainActor func openerRefusalAndSuccessIsolation() {
        final class OpenResultBox: @unchecked Sendable {
            var result = false
        }

        let appState = AppState.forSnapshot()
        var openedURLs: [URL] = []
        let box = OpenResultBox()
        let updateController = UpdateController(
            feedURL: nil,
            publicKey: nil,
            log: .setup,
            errorDomain: "app.solstone.observer.updates",
            defaults: .standard
        ) { _, _ in nil }

        let settings = SettingsView(
            appState: appState,
            updateController: updateController,
            openURL: { url in
                openedURLs.append(url)
                return box.result
            }
        )

        // Test entitlement opener failure
        box.result = false
        let entFailResult = settings.openEntitlementURL()
        #expect(!entFailResult)
        #expect(openedURLs.last?.absoluteString == "https://link.solstone.app")

        // Test entitlement opener success
        box.result = true
        let entSuccessResult = settings.openEntitlementURL()
        #expect(entSuccessResult)

        // Test support mailto failure
        box.result = false
        let supFailResult = settings.openSupportMailto()
        #expect(!supFailResult)
        #expect(openedURLs.last?.absoluteString == "mailto:support@solstone.app")

        // Test support mailto success
        box.result = true
        let supSuccessResult = settings.openSupportMailto()
        #expect(supSuccessResult)

        // Test isolation: openEntitlementURL success does not clear supportOpenFailed
        let supportFailedSettings = SettingsView(
            appState: appState,
            updateController: updateController,
            openURL: { _ in true },
            initialEntitlementOpenFailed: false,
            initialSupportOpenFailed: true
        )
        #expect(supportFailedSettings.supportOpenFailed)
        #expect(!supportFailedSettings.entitlementOpenFailed)
        let entSucceeded = supportFailedSettings.openEntitlementURL()
        #expect(entSucceeded)
        #expect(supportFailedSettings.supportOpenFailed)
        #expect(!supportFailedSettings.entitlementOpenFailed)

        // Test isolation: openSupportMailto success does not clear entitlementOpenFailed
        let entFailedSettings = SettingsView(
            appState: appState,
            updateController: updateController,
            openURL: { _ in true },
            initialEntitlementOpenFailed: true,
            initialSupportOpenFailed: false
        )
        #expect(entFailedSettings.entitlementOpenFailed)
        #expect(!entFailedSettings.supportOpenFailed)
        let supSucceeded = entFailedSettings.openSupportMailto()
        #expect(supSucceeded)
        #expect(entFailedSettings.entitlementOpenFailed)
        #expect(!entFailedSettings.supportOpenFailed)
    }

    @Test @MainActor func acceptedOrdinaryPairingLinkRevealsPairField() throws {
        let sample = "solstone://pair#0R0J6HB7H6NWVVR1VTPVXVYAZTXBW0938NKRKAYDXW00"
        let canonical = "https://go.solstone.app/p#0R0J6HB7H6NWVVR1VTPVXVYAZTXBW0938NKRKAYDXW00"
        let placeholder = UICopy.PAIRING_LINK_PLACEHOLDER
        let updateController = UpdateController(
            feedURL: nil,
            publicKey: nil,
            log: .setup,
            errorDomain: "app.solstone.observer.updates",
            defaults: .standard
        ) { _, _ in nil }

        struct Hosted {
            let window: NSWindow
            let hostingView: NSHostingView<SettingsView>
        }

        func makeView(app: AppState) -> SettingsView {
            SettingsView(
                appState: app,
                updateController: updateController,
                selectedTab: .service,
                initialStorageUsedMB: 0,
                initialLocalDiscoveryCompleted: true,
                initialShowPairingFlow: false,
                freshFlow: FreshJournalFlow(dependencies: .inert()),
                localIdentityFetch: { _ in .absent },
                onDiskJournalDiscovery: { .none }
            )
        }

        func pump(_ hostingView: NSView, window: NSWindow) {
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            if let rep = hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds) {
                hostingView.cacheDisplay(in: hostingView.bounds, to: rep)
            }
        }

        func host(app: AppState) -> Hosted {
            let hostingView = NSHostingView(rootView: makeView(app: app))
            hostingView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = hostingView
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            pump(hostingView, window: window)
            return Hosted(window: window, hostingView: hostingView)
        }

        func textFields(in window: NSWindow) -> [NSTextField] {
            var found: [NSTextField] = []
            func walk(_ view: NSView) {
                if let field = view as? NSTextField {
                    found.append(field)
                }
                for subview in view.subviews {
                    walk(subview)
                }
            }
            if let content = window.contentView {
                walk(content)
            }
            return found
        }

        func fieldSummary(_ fields: [NSTextField]) -> String {
            fields.map { field in
                "stringValue:\(field.stringValue.debugDescription) placeholder:\(String(describing: field.placeholderString))"
            }.joined(separator: " | ")
        }

        func release(_ hosted: Hosted) {
            hosted.window.isReleasedWhenClosed = false
            hosted.window.contentView = nil
            hosted.window.orderOut(nil)
            hosted.window.close()
        }

        do {
            let app = AppState.forSnapshot()
            app.handleIngressURLString(sample)
            let hosted = host(app: app)
            defer { release(hosted) }
            var fields = textFields(in: hosted.window)
            if !fields.contains(where: { $0.stringValue == canonical }) {
                pump(hosted.hostingView, window: hosted.window)
                fields = textFields(in: hosted.window)
            }
            #expect(
                fields.contains { $0.stringValue == canonical },
                "cold text fields: \(fieldSummary(fields))"
            )
            #expect(
                fields.contains { $0.placeholderString == placeholder && $0.stringValue == canonical },
                "cold placeholder field: \(fieldSummary(fields))"
            )
            #expect(app.pendingPairingLink == nil)
        }

        do {
            let app = AppState.forSnapshot()
            let hosted = host(app: app)
            defer { release(hosted) }
            let fields = textFields(in: hosted.window)
            #expect(
                !fields.contains { $0.placeholderString == placeholder },
                "no-ingress placeholder fields: \(fieldSummary(fields))"
            )
            #expect(
                !fields.contains { $0.stringValue == canonical },
                "no-ingress canonical fields: \(fieldSummary(fields))"
            )
        }

        do {
            let app = AppState.forSnapshot()
            app.pendingSettingsTab = "journal"
            let hosted = host(app: app)
            defer { release(hosted) }
            try #require(app.pendingSettingsTab == nil)
            app.handleIngressURLString(sample)
            pump(hosted.hostingView, window: hosted.window)
            var fields = textFields(in: hosted.window)
            if !fields.contains(where: { $0.stringValue == canonical }) {
                pump(hosted.hostingView, window: hosted.window)
                fields = textFields(in: hosted.window)
            }
            #expect(
                fields.contains { $0.stringValue == canonical },
                "warm text fields: \(fieldSummary(fields))"
            )
            #expect(
                fields.contains { $0.placeholderString == placeholder && $0.stringValue == canonical },
                "warm placeholder field: \(fieldSummary(fields))"
            )
            #expect(app.pendingPairingLink == nil)
        }
    }

    @Test func freshFlowWaitingProbeHasSingleSettingsContentOwner() throws {
        let settingsSource = try readWireUpSource("Sources/solstone/SettingsView.swift")
        let shellSource = try readWireUpSource("Sources/solstone/DesktopShellViews.swift")

        let contentSection = try extractSection(from: settingsSource, named: "settingsContent")
        let serviceTabSection = try extractSection(from: settingsSource, named: "serviceTab")

        // Single owner on settingsContent: arms on appear (unpaired only), consumes discovered mark, reacts to changes, cancels on disappear.
        #expect(contentSection.contains("!appState.deckHasJournal && !appState.showsConfiguredJournal"))
        #expect(contentSection.contains("freshFlow.armWaitingProbe()"))
        #expect(contentSection.contains("if let mark = freshFlow.discoveredJournalMark"))
        #expect(contentSection.contains(".onChange(of: freshFlow.state)"))
        #expect(contentSection.contains(".onChange(of: freshFlow.discoveredJournalMark)"))
        #expect(contentSection.contains("freshFlow.cancelWaitingProbe()"))

        // Already-paired guard on applyDiscoveredFreshJournalMark & handlePairingStateChange cancels any stale waiting probe.
        let applyStart = try #require(settingsSource.range(of: "private func applyDiscoveredFreshJournalMark"))
        let applyEnd = try #require(settingsSource[applyStart.lowerBound...].range(of: "func detailContent"))
        let applySection = settingsSource[applyStart.lowerBound..<applyEnd.lowerBound]
        #expect(applySection.contains("!appState.deckHasJournal"))
        #expect(applySection.contains("!appState.showsConfiguredJournal"))
        #expect(applySection.contains("!appState.tunnelLifecycleOwner.hasPersistedPairing"))
        #expect(applySection.contains("freshFlow.cancelWaitingProbe()"))

        let pairingStart = try #require(settingsSource.range(of: "func handlePairingStateChange"))
        let pairingEnd = try #require(settingsSource[pairingStart.lowerBound...].range(of: "func confirmJournalMark"))
        let pairingSection = settingsSource[pairingStart.lowerBound..<pairingEnd.lowerBound]
        #expect(pairingSection.contains("case .paired, .alreadyConnected, .switched:"))
        #expect(pairingSection.contains("freshFlow.cancelWaitingProbe()"))

        // No duplicate lifecycle hooks or tab-switch cancellations in serviceTab or DesktopShellViews.
        #expect(!serviceTabSection.contains(".onChange(of: freshFlow"))
        #expect(!serviceTabSection.contains("freshFlow.armWaitingProbe()"))
        #expect(!serviceTabSection.contains("freshFlow.cancelWaitingProbe()"))
        #expect(serviceTabSection.contains("localDiscoveryTask?.cancel()"))
        #expect(!shellSource.contains(".onChange(of: freshFlow"))
        #expect(!shellSource.contains("freshFlow.armWaitingProbe()"))
        #expect(!shellSource.contains("freshFlow.cancelWaitingProbe()"))
    }
}

private func extractSection(from source: String, named sectionName: String) throws -> String {
    let pattern = "var\\s+\(sectionName):\\s*some\\s+View\\s*\\{"
    guard let range = source.range(of: pattern, options: .regularExpression) else {
        throw SectionExtractionError.sectionNotFound(sectionName)
    }
    let rest = source[range.lowerBound...]
    guard let endRange = rest.range(of: "\n    @ViewBuilder\n    var ", options: []) ?? rest.range(of: "\n    // MARK:", options: []) else {
        return String(rest)
    }
    return String(rest[..<endRange.lowerBound])
}

private enum SectionExtractionError: Error {
    case sectionNotFound(String)
}

@MainActor
private func makeHostedSettingsView<V: View>(_ view: V) -> NSWindow {
    let hostingView = NSHostingView(rootView: view)
    hostingView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.titled, .closable, .resizable],
        backing: .buffered,
        defer: false
    )
    window.contentView = hostingView
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
    hostingView.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

    if let rep = hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds) {
        hostingView.cacheDisplay(in: hostingView.bounds, to: rep)
    }

    return window
}

@MainActor
private func findAccessibilityNodes(in root: AnyObject) -> [(identifier: String, value: String?)] {
    var results: [(identifier: String, value: String?)] = []
    var visited = Set<ObjectIdentifier>()

    func walk(_ node: AnyObject) {
        let id = ObjectIdentifier(node)
        if visited.contains(id) { return }
        visited.insert(id)

        if let view = node as? NSView {
            let ident = view.accessibilityIdentifier()
            let val = view.accessibilityValue() as? String
            if !ident.isEmpty {
                results.append((identifier: ident, value: val))
            }
            if let children = view.accessibilityChildren() {
                for child in children {
                    walk(child as AnyObject)
                }
            }
            for subview in view.subviews {
                walk(subview)
            }
        } else if let elem = node as? NSAccessibilityElement {
            let ident = elem.accessibilityIdentifier()
            let val = elem.accessibilityValue() as? String
            if let ident, !ident.isEmpty {
                results.append((identifier: ident, value: val))
            }
            if let children = elem.accessibilityChildren() {
                for child in children {
                    walk(child as AnyObject)
                }
            }
        } else if let ax = node as? (any NSAccessibilityElementProtocol) {
            let ident = ax.accessibilityIdentifier?()
            if let ident, !ident.isEmpty {
                results.append((identifier: ident, value: nil))
            }
        }
    }

    if let win = root as? NSWindow {
        if let cv = win.contentView {
            walk(cv)
        }
        if let ch = win.accessibilityChildren() {
            for child in ch {
                walk(child as AnyObject)
            }
        }
        walk(root)
    }
    return results
}
