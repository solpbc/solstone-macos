import Testing
@testable import SolstoneCore
@testable import solstone

@Suite("FirstLaunchRoutingTests")
@MainActor
struct FirstLaunchRoutingTests {
    @Test func firstLaunchPermissionsMissingOpensPermissionsOnly() async {
        var openedPermissions = false
        var openedService = false
        var checkedPermissions = false

        await FirstLaunchRouting.route(
            config: AppConfig(),
            waitForPermissionCheck: { checkedPermissions = true },
            permissionsMissing: { true },
            openPermissions: { openedPermissions = true },
            openService: { openedService = true }
        )

        #expect(checkedPermissions)
        #expect(openedPermissions)
        #expect(!openedService)
    }

    @Test func firstLaunchUnconfiguredServiceOpensService() async {
        var openedPermissions = false
        var openedService = false

        await FirstLaunchRouting.route(
            config: AppConfig(),
            waitForPermissionCheck: {},
            permissionsMissing: { false },
            openPermissions: { openedPermissions = true },
            openService: { openedService = true }
        )

        #expect(!openedPermissions)
        #expect(openedService)
    }

    @Test func firstLaunchConfiguredExternalServiceNoops() async {
        var openedPermissions = false
        var openedService = false

        await FirstLaunchRouting.route(
            config: AppConfig(serverURL: "https://example.com", serverKey: "key", serviceMode: .external),
            waitForPermissionCheck: {},
            permissionsMissing: { false },
            openPermissions: { openedPermissions = true },
            openService: { openedService = true }
        )

        #expect(!openedPermissions)
        #expect(!openedService)
    }

    @Test func firstLaunchExternalLoopbackNoops() async {
        var openedService = false

        await FirstLaunchRouting.route(
            config: AppConfig(serverURL: ServiceMode.bundledServiceURL, serverKey: "key", serviceMode: .external),
            waitForPermissionCheck: {},
            permissionsMissing: { false },
            openPermissions: {},
            openService: { openedService = true }
        )

        #expect(!openedService)
    }

    @Test func firstLaunchBundledModeOpensService() async {
        var openedService = false

        await FirstLaunchRouting.route(
            config: AppConfig(serverURL: ServiceMode.bundledServiceURL, serverKey: "key", serviceMode: .bundled),
            waitForPermissionCheck: {},
            permissionsMissing: { false },
            openPermissions: {},
            openService: { openedService = true }
        )

        #expect(openedService)
    }

    @Test func firstLaunchBundledModeIsIdempotent() async {
        var permissionOpenCount = 0
        var serviceOpenCount = 0

        for _ in 0..<2 {
            await FirstLaunchRouting.route(
                config: AppConfig(serverURL: ServiceMode.bundledServiceURL, serverKey: "key", serviceMode: .bundled),
                waitForPermissionCheck: {},
                permissionsMissing: { false },
                openPermissions: { permissionOpenCount += 1 },
                openService: { serviceOpenCount += 1 }
            )
        }

        #expect(permissionOpenCount == 0)
        #expect(serviceOpenCount == 2)
    }

    @Test func launchSettingsRouteSelectsSetupWhenPhaseIsPresent() {
        for phase in SetupPhase.allCases {
            #expect(launchSettingsRoute(setupPhase: phase) == .setup)
        }
    }

    @Test func launchSettingsRouteSelectsEstablishedWhenPhaseIsNil() {
        #expect(launchSettingsRoute(setupPhase: nil) == .established)
    }

    @Test func cancelledWaitDoesNotOpenPermissionsOrService() async {
        var openedPermissions = false
        var openedService = false
        let task = Task { @MainActor in
            await FirstLaunchRouting.route(
                config: AppConfig(),
                waitForPermissionCheck: {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                },
                permissionsMissing: { true },
                openPermissions: { openedPermissions = true },
                openService: { openedService = true }
            )
        }
        try? await Task.sleep(for: .milliseconds(30))
        task.cancel()
        await task.value
        #expect(!openedPermissions)
        #expect(!openedService)
    }

    @Test func withTimeoutCancelsSleepOnCompletionCancelsOpOnImmediateTimeoutAndRunsTeardownWhenParentCancelled() async throws {
        // 1. Fast operation cancels the timeout sleeper immediately (does not linger until deadline).
        let sleepCancelled = LockedCounter()
        let sleepFinished = OneShotContinuationGate()
        let value = try await withTimeout(
            seconds: 60,
            sleep: { _ in
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch is CancellationError {
                    sleepCancelled.increment()
                    sleepFinished.release()
                    throw CancellationError()
                }
            },
            operation: { 42 }
        )
        #expect(value == 42)
        await sleepFinished.wait()
        #expect(sleepCancelled.count == 1)

        // 2. Immediate timeout (including racing installTasks) throws TimeoutError and still cancels operationTask.
        let opCancelled = LockedCounter()
        let opDone = OneShotContinuationGate()
        do {
            _ = try await withTimeout(
                seconds: 0,
                sleep: { _ in },
                operation: {
                    do {
                        try await Task.sleep(for: .seconds(60))
                        return 0
                    } catch is CancellationError {
                        opCancelled.increment()
                        opDone.release()
                        throw CancellationError()
                    }
                }
            )
            Issue.record("expected TimeoutError")
        } catch is TimeoutError {
            // expected
        }
        await opDone.wait()
        #expect(opCancelled.count == 1)

        // 3. Teardown callers running inside an already-cancelled parent Task still execute bounded cleanup
        //    and cancel the timeout sleeper on completion.
        let teardownRan = LockedCounter()
        let teardownSleepCancelled = LockedCounter()
        let teardownSleepDone = OneShotContinuationGate()
        let cancelledParent = Task<Int, any Error> {
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(Task.isCancelled)
            return try await withTimeout(
                seconds: 60,
                sleep: { _ in
                    do {
                        try await Task.sleep(for: .seconds(60))
                    } catch is CancellationError {
                        teardownSleepCancelled.increment()
                        teardownSleepDone.release()
                        throw CancellationError()
                    }
                },
                operation: {
                    teardownRan.increment()
                    return 7
                }
            )
        }
        let teardownResult = try await cancelledParent.value
        #expect(teardownResult == 7)
        #expect(teardownRan.count == 1)
        await teardownSleepDone.wait()
        #expect(teardownSleepCancelled.count == 1)
    }
}
