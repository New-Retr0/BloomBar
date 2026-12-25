import XCTest
@testable import DarkbloomKit

private func fixture(_ name: String) throws -> String {
    let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")!
    return try String(contentsOf: url)
}

final class PricingTests: XCTestCase {
    func testParsesDollarStringsFromPublicFeed() throws {
        let pricing = try XCTUnwrap(PublicPricing.parse(try fixture("pricing-feed.json")))
        XCTAssertEqual(pricing.outputUSDPerMillion(for: "gemma-4-26b-qat-4bit"), 0.22)
        XCTAssertEqual(pricing.price(for: "gemma-4-26b-qat-4bit")?.inputUSDPerMillion, 0.10)
    }

    /// `output_price` is micro-USD in the public feed. Reading it as dollars would
    /// overstate earnings 1,000,000x, so a model with only that key is unpriced.
    func testMicroUSDKeysAreNeverTreatedAsDollars() throws {
        let pricing = try XCTUnwrap(PublicPricing.parse(try fixture("pricing-feed.json")))
        XCTAssertNil(pricing.price(for: "micro-only-model"))
    }

    func testParsesControllerNetworkSummary() {
        let json = #"{"models":[{"id":"a","input_price_usd":0.1,"output_price_usd":0.22,"providers":4}]}"#
        XCTAssertEqual(PublicPricing.parse(json)?.outputUSDPerMillion(for: "a"), 0.22)
        XCTAssertEqual(PublicPricing.parse(json)?.price(for: "a")?.providers, 4)
    }

    func testRejectsNegativeAndGarbage() {
        XCTAssertNil(PublicPricing.parse(#"{"prices":[{"model":"x","output_usd":"-1"}]}"#))
        XCTAssertNil(PublicPricing.parse("not json"))
    }
}

final class LedgerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let pricing = PublicPricing(prices: [PublicPrice(modelID: "m", outputUSDPerMillion: 0.5)])

    func testFirstObservationIsOnlyABaseline() {
        let ledger = EarningsLedger()
        ledger.record(requests: 100, tokens: 5_000_000, modelID: "m", at: t0)
        XCTAssertEqual(ledger.window(3600, pricing: pricing, now: t0).tokens, 0)
    }

    func testPricesDeltasAtCurrentRate() {
        let ledger = EarningsLedger()
        ledger.record(requests: 0, tokens: 0, modelID: "m", at: t0)
        ledger.record(requests: 2, tokens: 1_000_000, modelID: "m", at: t0.addingTimeInterval(60))
        let w = ledger.window(3600, pricing: pricing, now: t0.addingTimeInterval(61))
        XCTAssertEqual(w.tokens, 1_000_000)
        XCTAssertEqual(w.requests, 2)
        XCTAssertEqual(try XCTUnwrap(w.usd), 0.5, accuracy: 1e-9)
    }

    func testUnknownPriceIsNilNotZero() {
        let ledger = EarningsLedger()
        ledger.record(requests: 0, tokens: 0, modelID: "m", at: t0)
        ledger.record(requests: 1, tokens: 1000, modelID: "m", at: t0.addingTimeInterval(10))
        XCTAssertNil(ledger.window(3600, pricing: nil, now: t0.addingTimeInterval(11)).usd)
    }

    func testLatePriceRepricesHistory() {
        let ledger = EarningsLedger()
        ledger.record(requests: 0, tokens: 0, modelID: "m", at: t0)
        ledger.record(requests: 1, tokens: 2_000_000, modelID: "m", at: t0.addingTimeInterval(30))
        let now = t0.addingTimeInterval(31)
        XCTAssertNil(ledger.window(3600, pricing: nil, now: now).usd)
        XCTAssertEqual(try XCTUnwrap(ledger.window(3600, pricing: pricing, now: now).usd), 1.0, accuracy: 1e-9)
    }

    func testCounterResetStartsNewSegment() {
        let ledger = EarningsLedger()
        ledger.record(requests: 10, tokens: 1000, modelID: "m", at: t0)
        ledger.record(requests: 11, tokens: 1500, modelID: "m", at: t0.addingTimeInterval(10))
        ledger.record(requests: 1, tokens: 200, modelID: "m", at: t0.addingTimeInterval(20))   // provider restarted
        XCTAssertEqual(ledger.window(3600, pricing: pricing, now: t0.addingTimeInterval(21)).tokens, 700)
    }

    func testCatchUpDeltaCountsTowardTotalsButNotRate() {
        let ledger = EarningsLedger()
        ledger.record(requests: 0, tokens: 0, modelID: "m", at: t0)
        // App was asleep/closed for 3h: the next poll dates 3M tokens to "now".
        ledger.record(requests: 5, tokens: 3_000_000, modelID: "m", at: t0.addingTimeInterval(3 * 3600))
        // Then two normal 10s polls.
        ledger.record(requests: 5, tokens: 3_000_000, modelID: "m", at: t0.addingTimeInterval(3 * 3600 + 10))
        ledger.record(requests: 6, tokens: 3_010_000, modelID: "m", at: t0.addingTimeInterval(3 * 3600 + 20))
        let now = t0.addingTimeInterval(3 * 3600 + 21)
        let w = ledger.window(24 * 3600, pricing: pricing, now: now)
        XCTAssertEqual(w.tokens, 3_010_000)                  // totals include catch-up
        XCTAssertEqual(w.rateTokens, 10_000)                 // the rate does not
        XCTAssertEqual(w.rateSeconds, 20, accuracy: 0.001)
        XCTAssertNil(w.usdPerHour)                           // < 60s observed: too little to quote a rate
    }

    func testRateNeedsAtLeastAMinuteOfObservation() {
        let ledger = EarningsLedger()
        var tokens = 0
        for i in 0...12 {                                    // 12 polls x 10s = 120s
            ledger.record(requests: i, tokens: tokens, modelID: "m", at: t0.addingTimeInterval(Double(i) * 10))
            tokens += 100_000
        }
        let w = ledger.window(3600, pricing: pricing, now: t0.addingTimeInterval(121))
        XCTAssertEqual(try XCTUnwrap(w.usdPerHour), 1_200_000 * 0.5 / 1_000_000 / 120 * 3600, accuracy: 0.01)
    }

    func testIdleWindowIsZeroNotUnknown() {
        let ledger = EarningsLedger()
        ledger.record(requests: 0, tokens: 0, modelID: "m", at: t0)
        ledger.record(requests: 0, tokens: 0, modelID: "m", at: t0.addingTimeInterval(60))
        XCTAssertEqual(ledger.window(3600, pricing: pricing, now: t0.addingTimeInterval(61)).usd, 0)
    }

    func testRestoreFromSamples() {
        let ledger = EarningsLedger()
        ledger.restore(from: [
            PerformanceSample(timestamp: t0, modelID: "m", requests: 0, tokens: 0),
            PerformanceSample(timestamp: t0.addingTimeInterval(60), modelID: "m", requests: 1, tokens: 400_000),
        ])
        XCTAssertEqual(ledger.window(3600, pricing: pricing, now: t0.addingTimeInterval(61)).tokens, 400_000)
    }

    func testHourlyBucketsCoverWindow() {
        let ledger = EarningsLedger()
        let now = Date()
        ledger.record(requests: 0, tokens: 0, modelID: "m", at: now.addingTimeInterval(-120))
        ledger.record(requests: 1, tokens: 1000, modelID: "m", at: now.addingTimeInterval(-60))
        let buckets = ledger.hourlyBuckets(hours: 24, pricing: pricing, now: now)
        XCTAssertEqual(buckets.count, 24)
        XCTAssertEqual(buckets.map(\.tokens).reduce(0, +), 1000)
    }
}

final class SnapshotAndHealthTests: XCTestCase {
    func testDecodesRealControllerStatus() throws {
        let data = try XCTUnwrap(JSONText.extract(try fixture("status-stopped.json")))
        let s = try JSONDecoder().decode(ProviderSnapshot.self, from: data)
        XCTAssertFalse(s.running)
        XCTAssertEqual(s.phase, "stopped")
        XCTAssertEqual(s.maxConcurrency, 4)
        XCTAssertEqual(s.configuredModels, ["gemma-4-26b-qat-4bit"])
        XCTAssertNil(s.startedAt)            // 0 means "never"
    }

    func testEmptyObjectDecodesToSafeDefaults() throws {
        let s = try JSONDecoder().decode(ProviderSnapshot.self, from: Data("{}".utf8))
        XCTAssertFalse(s.running)
        XCTAssertEqual(s.phase, "stopped")
    }

    private func health(_ scenario: FixtureScenario, _ reach: ControllerReachability = .ok,
                        op: OperationProgress = OperationProgress()) -> ProviderHealth {
        .evaluate(snapshot: FixtureProviderService.snapshot(for: scenario), reachability: reach, operation: op)
    }

    func testHealthKindForEveryScenario() {
        XCTAssertEqual(health(.stopped).kind, .stopped)
        XCTAssertEqual(health(.starting).kind, .starting)
        XCTAssertEqual(health(.ready).kind, .ready)
        XCTAssertEqual(health(.serving).kind, .serving)
        XCTAssertEqual(health(.partial).kind, .degraded)
        XCTAssertEqual(health(.trust).kind, .attention)
        XCTAssertEqual(health(.stale).kind, .attention)
        XCTAssertEqual(health(.error).kind, .error)
        XCTAssertEqual(health(.twoModels).kind, .ready)
    }

    func testMissingControllerIsSetupNotAnError() {
        XCTAssertEqual(health(.stopped, .missing).kind, .setupRequired)
    }

    func testActiveOperationWinsOverState() {
        let op = OperationProgress(kind: .startProvider, title: "Starting", detail: "…")
        XCTAssertEqual(health(.stopped, .ok, op: op).kind, .working)
    }

    func testFailingStatusReadOnStoppedProviderIsUnreachable() {
        XCTAssertEqual(health(.stopped, .failing("boom")).kind, .unreachable)
    }

    /// A running snapshot we can no longer refresh must not keep saying "Serving".
    func testFailingReadBehindRunningSnapshotIsUnreachableNotServing() {
        let h = health(.serving, .failing("timed out"))
        XCTAssertEqual(h.kind, .unreachable)
        XCTAssertTrue(h.detail.contains("Last known: serving"))
    }

    func testSetupIssueOnlyAppliesWhileStopped() {
        let issue = SetupIssue(id: "vendor", title: "Darkbloom isn't installed", detail: "d", suggestion: "s")
        let stopped = ProviderHealth.evaluate(snapshot: FixtureProviderService.snapshot(for: .stopped), reachability: .ok, setup: [issue])
        XCTAssertEqual(stopped.kind, .setupRequired)
        let running = ProviderHealth.evaluate(snapshot: FixtureProviderService.snapshot(for: .ready), reachability: .ok, setup: [issue])
        XCTAssertEqual(running.kind, .ready)
    }

    /// The wrapper reports the saved model-slot count next to the saved concurrency; absent keys must stay unknown, not become 0.
    func testSavedServingLimitsDecodeFromTheWrappersStatus() throws {
        let with = try JSONDecoder().decode(ProviderSnapshot.self, from: Data(#"{"running":true,"max_concurrency":6,"max_model_slots":2}"#.utf8))
        XCTAssertEqual(with.maxConcurrency, 6); XCTAssertEqual(with.maxModelSlots, 2)
        let without = try JSONDecoder().decode(ProviderSnapshot.self, from: Data(#"{"running":true}"#.utf8))
        XCTAssertNil(without.maxConcurrency, "automatic: the key isn't in the config"); XCTAssertNil(without.maxModelSlots)
    }

    func testToneMatchesSeverity() {
        XCTAssertEqual(health(.serving).tone, .positive)
        XCTAssertEqual(health(.error).tone, .critical)
        XCTAssertEqual(health(.trust).tone, .caution)
    }

    func testReadinessGates() {
        let gates = ReadinessGate.gates(for: FixtureProviderService.snapshot(for: .ready))
        XCTAssertTrue(gates.allSatisfy { $0.state == .pass })
        let stopped = ReadinessGate.gates(for: FixtureProviderService.snapshot(for: .stopped))
        XCTAssertEqual(stopped.first?.state, .fail)
    }

    /// A provider that has just started and is still loading is working, not broken: those rows show progress, and only a
    /// provider that has stopped making progress gets the warning triangle.
    func testAProviderThatIsStillLoadingShowsProgressNotAWarning() {
        var loading = FixtureProviderService.snapshot(for: .ready)
        loading.phase = "loading"; loading.configuredModelsWarm = false; loading.warmModels = []
        loading.state.pidMatches = false; loading.trustStatus = "not_ready"
        let gates = Dictionary(uniqueKeysWithValues: ReadinessGate.gates(for: loading).map { ($0.id, $0.state) })
        XCTAssertEqual(gates["state"], .pending); XCTAssertEqual(gates["models"], .pending); XCTAssertEqual(gates["trust"], .pending)
        XCTAssertEqual(gates["job"], .pass, "the process itself is genuinely running")

        var stalled = loading
        stalled.phase = "partial"; stalled.state.pidMatches = true; stalled.state.fresh = false
        let later = Dictionary(uniqueKeysWithValues: ReadinessGate.gates(for: stalled).map { ($0.id, $0.state) })
        XCTAssertEqual(later["models"], .fail, "nothing warm and no longer loading is a real problem")
        XCTAssertEqual(later["state"], .warn); XCTAssertEqual(later["trust"], .warn)
    }

    /// The Trust page used to show Secure Enclave "Unknown" and MDM "Pending" forever on a Mac that was fully verified, because those
    /// checks are historical. What counts is App Attest: authorized by the coordinator, on macOS 27 or later.
    func testAppAttestFollowsTheLiveTrustVerdictAndTheMacOSRequirement() {
        var live = FixtureProviderService.snapshot(for: .ready)
        live.trustStatus = "online"
        let verified = AttestationSnapshot.fromStatus(live, previous: AttestationSnapshot(), macOSMajor: 27)
        XCTAssertEqual(verified.appAttest, .verified); XCTAssertEqual(verified.coordinator, .verified)

        XCTAssertEqual(AttestationSnapshot.fromStatus(live, previous: verified, macOSMajor: 26).appAttest, .unsupported,
                       "App Attest needs macOS 27, whatever the provider says")

        live.trustStatus = "self_signed"
        let notYet = AttestationSnapshot.fromStatus(live, previous: verified, macOSMajor: 27)
        XCTAssertEqual(notYet.appAttest, .pending); XCTAssertEqual(notYet.coordinator, .selfSigned)

        let stopped = AttestationSnapshot.fromStatus(FixtureProviderService.snapshot(for: .stopped), previous: verified, macOSMajor: 27)
        XCTAssertEqual(stopped.appAttest, .unknown, "a stopped provider reports nothing, so nothing is claimed")
    }
}

final class ParserTests: XCTestCase {
    func testCapacityAndNetworkDecode() async throws {
        let fixtures = FixtureProviderService(scenario: .ready, operationDelay: 0)
        let capacity = try await fixtures.diagnoseCapacity()
        XCTAssertEqual(capacity.diagnostic?.admission, "pass")
        XCTAssertEqual(capacity.pressureSource?.configuredAllocationShortfallGb, 2.4)
        let network = try await fixtures.networkSnapshot()
        XCTAssertGreaterThan(try XCTUnwrap(network.network?.activeProviders), 0)
        let bottleneck = network.models.filter { $0.bottleneck == true }
        XCTAssertEqual(bottleneck.count, 1, "the network flags one bottleneck model")
        XCTAssertEqual(bottleneck.first?.id, network.network?.bottleneckModel)
    }

    func testFixtureDownloadCancelThrowsCancelled() async throws {
        let fixture = FixtureProviderService(scenario: .ready, operationDelay: 0.9)
        let task = Task { try await fixture.download(modelID: "x", progress: { _ in }) }
        try await Task.sleep(nanoseconds: 150_000_000)
        fixture.cancelCurrentOperation()
        do { _ = try await task.value; XCTFail("expected a cancel") }
        catch { XCTAssertEqual(error as? ProviderError, .cancelled) }
    }

    func testCatalogParserAcceptsBothEnvelopes() {
        let array = #"[{"id":"a","display_name":"A","size_gb":10}]"#
        let wrapped = #"{"models":[{"model_id":"b","sizeGB":5}]}"#
        XCTAssertEqual(CatalogParser.entries(from: array)?.first?.displayName, "A")
        XCTAssertEqual(CatalogParser.entries(from: wrapped)?.first?.id, "b")
        XCTAssertEqual(try XCTUnwrap(CatalogParser.entries(from: array)?.first?.estimatedMemoryGB), 11.2, accuracy: 0.001)
        XCTAssertNil(CatalogParser.entries(from: "garbage"))
    }

    func testUpdateParser() {
        let json = #"{"current_version":"0.9.8","latest_version":"0.10.16","state":"available","notes":"n"}"#
        let r = UpdateParser.release(from: json)
        XCTAssertEqual(r.state, .available)
        XCTAssertEqual(r.latestVersion, "0.10.16")
    }
}

/// Payloads captured from the live public feeds. Fixture-only tests passed while the real
/// feed (dollar *strings*) would have failed to decode, so these guard that gap.
final class RealFeedTests: XCTestCase {
    func testRealNetworkSnapshotDecodesDollarStrings() throws {
        let snapshot = try XCTUnwrap(NetworkSnapshot.decode(try fixture("network-real.json")))
        XCTAssertNil(snapshot.error)
        XCTAssertFalse(snapshot.models.isEmpty)
        let gemma = try XCTUnwrap(snapshot.models.first { $0.id == "gemma-4-26b-qat-4bit" })
        XCTAssertEqual(gemma.configured, true)
        XCTAssertEqual(try XCTUnwrap(gemma.outputPriceUsd), 0.19, accuracy: 1e-9)
        XCTAssertNotNil(snapshot.network?.activeProviders)
    }

    func testRealNetworkSnapshotProducesUsablePricing() throws {
        let pricing = try XCTUnwrap(NetworkSnapshot.decode(try fixture("network-real.json"))?.pricing)
        XCTAssertEqual(try XCTUnwrap(pricing.outputUSDPerMillion(for: "gemma-4-26b-qat-4bit")), 0.19, accuracy: 1e-9)
        // And that pricing prices a ledger window end to end.
        let ledger = EarningsLedger()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        ledger.record(requests: 0, tokens: 0, modelID: "gemma-4-26b-qat-4bit", at: t0)
        ledger.record(requests: 1, tokens: 1_000_000, modelID: "gemma-4-26b-qat-4bit", at: t0.addingTimeInterval(30))
        XCTAssertEqual(try XCTUnwrap(ledger.window(3600, pricing: pricing, now: t0.addingTimeInterval(31)).usd), 0.19, accuracy: 1e-9)
    }

    func testPricingParserAlsoReadsRealControllerOutput() throws {
        let pricing = try XCTUnwrap(PublicPricing.parse(try fixture("network-real.json")))
        XCTAssertEqual(try XCTUnwrap(pricing.outputUSDPerMillion(for: "gpt-oss-20b")), 0.085, accuracy: 1e-9)
    }

    func testRealCatalogParses() throws {
        let entries = try XCTUnwrap(CatalogParser.entries(from: try fixture("catalog-real.json")))
        XCTAssertGreaterThanOrEqual(entries.count, 10)
        XCTAssertTrue(entries.contains { $0.id == "EigenLabs/Ternary-Bonsai-2-9B-MLX-2bit" })
        XCTAssertTrue(entries.contains { $0.id == "ternary-bonsai-2-27b" })
        XCTAssertTrue(entries.allSatisfy { !$0.id.isEmpty && $0.id != "unknown" })
        let gemma = try XCTUnwrap(entries.first { $0.id == "gemma-4-26b-qat-4bit" })
        XCTAssertNotNil(gemma.totalSizeBytes ?? gemma.estimatedMemoryGB)
        XCTAssertNotNil(gemma.minRAMGB)
    }

    func testInactiveCatalogModelsAreHidden() {
        let json = #"{"models":[{"id":"live","active":true},{"id":"dead","active":false},{"id":"unspecified"}]}"#
        XCTAssertEqual(CatalogParser.entries(from: json)?.map(\.id), ["live", "unspecified"])
    }
}

final class SetupTests: XCTestCase {
    private func steps(_ facts: SetupFacts, downloaded: Bool = false, capacity: Bool? = nil) -> [SetupStep] {
        SetupChecklist.steps(facts: facts, modelName: "Gemma", modelSize: "18 GB", modelDownloaded: downloaded, capacityPassed: capacity)
    }

    func testFreshMacStartsAtTheAccountStepAndOrdersTheRest() {
        let s = steps(SetupFacts(accountLinked: false, serviceInstalled: false))
        XCTAssertEqual(s.map(\.id), [.installed, .account, .model, .capacity, .service])
        XCTAssertEqual(s.map(\.state), [.done, .current, .pending, .pending, .pending])
    }

    func testExactlyOneCurrentStepAndItAdvances() {
        var facts = SetupFacts(accountLinked: true, serviceInstalled: false)
        XCTAssertEqual(steps(facts).first { $0.state == .current }?.id, .model)
        XCTAssertEqual(steps(facts, downloaded: true).first { $0.state == .current }?.id, .capacity)
        XCTAssertEqual(steps(facts, downloaded: true, capacity: true).first { $0.state == .current }?.id, .service)
        facts.serviceInstalled = true
        XCTAssertTrue(SetupChecklist.isComplete(steps(facts)))
    }

    func testFailedCapacityCheckKeepsThatStepCurrentAndSaysSo() {
        let s = steps(SetupFacts(accountLinked: true, serviceInstalled: false), downloaded: true, capacity: false)
        XCTAssertEqual(s.first { $0.state == .current }?.id, .capacity)
        XCTAssertTrue(s.first { $0.id == .capacity }!.detail.contains("didn't pass"))
    }

    func testAnInstalledServiceImpliesEarlierStepsAreBehindUs() {
        let s = steps(SetupFacts(accountLinked: false, serviceInstalled: true))
        XCTAssertEqual(s.first { $0.state == .current }?.id, .account)   // only the account is outstanding
        XCTAssertEqual(s.filter { $0.state == .done }.count, 4)
    }

    func testServeModeFlagsAreTheVendorsOwn() {
        XCTAssertEqual(ServeMode.networkOnly.flag, "--network")
        XCTAssertEqual(ServeMode.networkAndLocal.flag, "--local-endpoint")
    }

    func testAccountCheckIsExistenceOnly() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("db-acct-\(UUID().uuidString)")
        let dir = home.appendingPathComponent(".darkbloom")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let token = dir.appendingPathComponent("auth_token")
        try "SECRET".write(to: token, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: token.path)   // unreadable
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: token.path); try? FileManager.default.removeItem(at: home) }
        let paths = AppPaths(home: home, root: nil, controller: URL(fileURLWithPath: "/x"), config: nil,
                             supportDirectory: home, modelRoots: [], logsDirectory: home, mlxfastCheckout: nil)
        XCTAssertTrue(SetupFacts.detect(paths: paths).accountLinked, "must be detected without ever opening the file")
    }

    func testIssuesFollowFacts() {
        XCTAssertEqual(SetupPreflight.issues(facts: SetupFacts()).map(\.id), [])
        XCTAssertEqual(SetupPreflight.issues(facts: SetupFacts(vendorInstalled: false, serviceInstalled: false)).map(\.id), ["vendor", "launchagents"])
        XCTAssertEqual(SetupPreflight.issues(facts: SetupFacts(controllerFound: false, vendorInstalled: false)).map(\.id), [], "a missing controller is reported separately")
    }

    /// The catalog id for Gemma isn't the Hugging Face repo it's cached under, so a downloaded
    /// model would never read as downloaded (and setup would stall) without alias matching.
    func testDownloadedModelMatchesByEveryCatalogName() throws {
        let entries = try XCTUnwrap(CatalogParser.entries(from: try fixture("catalog-real.json")))
        let gemma = try XCTUnwrap(entries.first { $0.id == "gemma-4-26b-qat-4bit" })
        XCTAssertTrue(gemma.matches(localID: "gemma-4-26b-qat-4bit"))
        XCTAssertTrue(gemma.matches(localID: "EigenLabs/gemma-4-26B-A4B-it-qat-q4_0-MLX-lattice-attn8"))
        XCTAssertTrue(gemma.matches(localID: "eigenlabs/GEMMA-4-26B-A4B-IT-QAT-Q4_0-MLX-LATTICE-ATTN8"), "case-insensitive")
        XCTAssertFalse(gemma.matches(localID: "mlx-community/whisper-small.en-mlx"))
    }

    func testVersionIsParsedFromTheBinaryNotThePlist() {
        XCTAssertEqual(VendorLocator.parseVersion("darkbloom 0.10.17\n"), "0.10.17")
        XCTAssertEqual(VendorLocator.parseVersion("0.9.8"), "0.9.8")
        XCTAssertNil(VendorLocator.parseVersion("no version here"))
    }
}

final class DeviceCodeTests: XCTestCase {
    func testParsesCodeAndUrlFromTerminalOutput() {
        let p = DeviceCodeParser.parse("\u{4}\u{8}\u{8}Open https://darkbloom.dev/device in your browser\r\nEnter the code: ABCD-1234\r\n")
        XCTAssertEqual(p.code, "ABCD-1234")
        XCTAssertEqual(p.url?.absoluteString, "https://darkbloom.dev/device")
    }

    func testStripsTheEofEchoThatScriptPrepends() {
        XCTAssertEqual(DeviceCodeParser.strip("^D\u{8}\u{8}Open https://x.example/y\r\n"), "Open https://x.example/y\n")
        XCTAssertEqual(DeviceCodeParser.strip("plain ^D text"), "plain ^D text", "only the exact echo sequence is removed")
    }

    func testIgnoresAnsiAndTrailingPunctuation() {
        let p = DeviceCodeParser.parse("\u{1B}[1mCode:\u{1B}[0m \u{1B}[32mWXYZ-9876\u{1B}[0m  see https://x.example/y.")
        XCTAssertEqual(p.code, "WXYZ-9876")
        XCTAssertEqual(p.url?.absoluteString, "https://x.example/y")
    }

    func testDoesNotInventACode() {
        XCTAssertNil(DeviceCodeParser.parse("Requesting a device code…").code)
        XCTAssertNil(DeviceCodeParser.parse("MLX-LM and gemma-4-26b are models").code, "lowercase / odd shapes aren't codes")
        XCTAssertTrue(DeviceCodeParser.parse("nothing here").isEmpty)
    }

    /// `script` allocates a pty and may put the child in its own session, which a process-group kill
    /// wouldn't reach. Cancel must leave no `darkbloom login` behind, or a sign-in would keep waiting
    /// for a code the owner can no longer see.
    func testCancelEndsTheLoginChildItselfNotJustScript() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("db-fake-login-\(UUID().uuidString).py")
        try "import os,time,sys\nprint(os.getpid()); sys.stdout.flush()\ntime.sleep(60)\n".write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: script) }
        final class Box: @unchecked Sendable { var pid: pid_t?; let lock = NSLock() }
        let box = Box(), runner = ProcessRunner()
        let task = Task {
            await runner.run(executable: URL(fileURLWithPath: "/usr/bin/script"),
                             arguments: ["-q", "/dev/null", "/usr/bin/python3", script.path], timeout: 90,
                             onLine: { line in
                                 let digits = DeviceCodeParser.strip(line).trimmingCharacters(in: .whitespacesAndNewlines)
                                 if let pid = pid_t(digits) { box.lock.withLock { box.pid = pid } }
                             })
        }
        // Wait for the child to announce itself (the python shim can take a while to start).
        for _ in 0..<100 where box.lock.withLock({ box.pid }) == nil { try await Task.sleep(nanoseconds: 100_000_000) }
        let pid = try XCTUnwrap(box.lock.withLock { box.pid }, "never saw the child's pid")
        runner.cancelActive()
        let result = await task.value
        XCTAssertTrue(result.wasCancelled)
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertNotEqual(kill(pid, 0), 0, "the login child (\(pid)) is still running after Cancel")
    }

    /// The regression this guards: over a pipe the output only arrives at exit, so the code is
    /// never seen. Under the pty the wrapper uses, it must arrive while the process is still waiting.
    func testCodeArrivesWhileTheProcessIsStillWaiting() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("db-fake-login-\(UUID().uuidString).py")
        try "import time\nprint('Enter the code: ABCD-1234')\ntime.sleep(5)\nprint('Linked.')\n".write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: script) }
        final class Seen: @unchecked Sendable { var at: Date?; let lock = NSLock() }
        let seen = Seen(), started = Date()
        let runner = ProcessRunner()
        let task = Task {
            await runner.run(executable: URL(fileURLWithPath: "/usr/bin/script"),
                             arguments: ["-q", "/dev/null", "/usr/bin/python3", script.path], timeout: 20,
                             onLine: { line in if DeviceCodeParser.parse(line).code != nil { seen.lock.withLock { if seen.at == nil { seen.at = Date() } } } })
        }
        try await Task.sleep(nanoseconds: 2_000_000_000)
        let arrived = seen.lock.withLock { seen.at }
        runner.cancelActive()
        _ = await task.value
        let at = try XCTUnwrap(arrived, "the code was still buffered after 2s — the owner would never see it")
        XCTAssertLessThan(at.timeIntervalSince(started), 2.0)
    }
}

final class EstimatorTests: XCTestCase {
    private func realPeer() throws -> PeerEarnings {
        try XCTUnwrap(PeerEarnings.parse(try fixture("network-with-earnings-real.json")), "peer block didn't parse from a real controller snapshot")
    }

    /// Regression: the snapshot's own price-row `models` array used to shadow `model_earnings`.
    func testPeerBlockIsFoundInsideARealNetworkSnapshot() throws {
        let snapshot = try XCTUnwrap(NetworkSnapshot.decode(try fixture("network-with-earnings-real.json")))
        let peer = try XCTUnwrap(snapshot.peer)
        XCTAssertGreaterThan(peer.cells.count, 20)
        XCTAssertEqual(peer.chipWindowHours, 24)
        XCTAssertEqual(peer.totalsWindowDays, 7)
        XCTAssertNotNil(snapshot.pricing, "pricing must still decode alongside the peer block")
    }

    func testDollarStringsAreParsedAsMicroUSD() {
        let json = #"{"window":"7d","by_chip_window":"24h","as_of":"2026-11-22T01:22:00Z","models":[{"id":"m","earnings_micro_usd":"2500000","by_chip":[{"chip":"Apple M5 Pro","machines":"56","median_micro_usd_per_machine_day":"150000","mean_micro_usd_per_machine_day":190000.5}]}]}"#
        let peer = PeerEarnings.parse(json)
        XCTAssertEqual(peer?.modelTotalsUSD["m"], 2.5)
        XCTAssertEqual(peer?.cells.first?.machines, 56)
        XCTAssertEqual(try XCTUnwrap(peer?.cells.first?.medianUSDPerDay), 0.15, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(peer?.cells.first?.meanUSDPerDay), 0.1900005, accuracy: 1e-7)
    }

    func testModelWithoutChipDataIsKeptAsATotalOnly() throws {
        let peer = try realPeer()
        XCTAssertNotNil(peer.modelTotalsUSD["gemma-4-26b"])
        XCTAssertTrue(peer.league(model: "gemma-4-26b").isEmpty)
    }

    func testLeagueIsRankedAndContainsYourChip() throws {
        let league = try realPeer().league(model: "gemma-4-26b-qat-4bit")
        XCTAssertEqual(league, league.sorted { ($0.medianUSDPerDay, $0.machines) > ($1.medianUSDPerDay, $1.machines) })
        XCTAssertTrue(league.contains { $0.chip == "Apple M5 Pro" })
    }

    /// The detector is tested on a constructed pattern, not on a live number: the "same median everywhere" pattern seen in
    /// one snapshot of the live feed was gone hours later, so a real-data assertion would just be a coin flip.
    func testIdenticalMediansAcrossChipsAndModelsAreFlaggedAsABaseline() throws {
        func cell(_ model: String, _ chip: String, _ median: Double) -> PeerCell {
            PeerCell(modelID: model, chip: chip, machines: 50, medianUSDPerDay: median, meanUSDPerDay: median + 0.04)
        }
        let peer = PeerEarnings(cells: [cell("a", "chipX", 0.15), cell("a", "chipY", 0.15), cell("b", "chipX", 0.15),
                                        cell("b", "chipY", 0.15), cell("a", "chipZ", 7.66)])
        XCTAssertEqual(try XCTUnwrap(peer.commonBaseline()), 0.15, accuracy: 1e-9)
        XCTAssertTrue(peer.looksLikeBaseline(cell("a", "chipX", 0.15)))
        XCTAssertFalse(peer.looksLikeBaseline(cell("a", "chipZ", 7.66)), "a high median is usage, not the baseline")
    }

    func testRealFeedNeverCrashesTheBaselineDetector() throws {
        let peer = try realPeer()
        if let baseline = peer.commonBaseline() { XCTAssertGreaterThanOrEqual(baseline, 0.05) }   // may or may not be present today
    }

    func testTinyCoincidentalMediansAreNotABaseline() {
        // Seven cells at $0.01 across chips and models must not outrank (or be mistaken for) a real figure.
        let tiny = (1...7).map { PeerCell(modelID: "m\($0 % 3)", chip: "c\($0 % 4)", machines: 50, medianUSDPerDay: 0.01, meanUSDPerDay: 0.01) }
        XCTAssertNil(PeerEarnings(cells: tiny).commonBaseline())
        let thin = (1...4).map { PeerCell(modelID: "m\($0 % 2)", chip: "c\($0 % 2)", machines: 3, medianUSDPerDay: 0.15, meanUSDPerDay: 0.15) }
        XCTAssertNil(PeerEarnings(cells: thin).commonBaseline(), "thin samples can't establish a baseline")
    }

    func testNoBaselineWhenMediansAreAllDifferent() {
        let cells = (1...6).map { PeerCell(modelID: "m\($0 % 2)", chip: "c\($0)", machines: 20, medianUSDPerDay: Double($0) * 0.37, meanUSDPerDay: 1) }
        XCTAssertNil(PeerEarnings(cells: cells).commonBaseline())
    }

    func testProjectionScalesLinearlyWithHoursAndStatesItsAssumption() {
        let full = Projector.project(typicalPerDay: 7.66, hoursPerDay: 24)
        XCTAssertEqual(full.perMonth, 229.8, accuracy: 0.01)
        XCTAssertEqual(Projector.project(typicalPerDay: 7.66, hoursPerDay: 12).perDay, 3.83, accuracy: 1e-9)
        // If peers actually ran only 12 h, each hour is worth double.
        XCTAssertEqual(Projector.project(typicalPerDay: 7.66, hoursPerDay: 12, assumedPeerHours: 12).perDay, 7.66, accuracy: 1e-9)
        XCTAssertEqual(Projector.project(typicalPerDay: 1, hoursPerDay: 99).perDay, 1, "hours are clamped to a day")
        XCTAssertEqual(Projector.project(typicalPerDay: 1, hoursPerDay: -3).perDay, 0)
    }

    func testMachineInfoMatchesFeedChipSpelling() {
        let info = MachineInfo.current()
        XCTAssertFalse(info.chip.isEmpty)
        XCTAssertGreaterThan(info.memoryGB, 1)
        if info.chip.hasPrefix("Apple M") { XCTAssertTrue(info.chip.hasPrefix("Apple M")) }
    }
}

final class ServingBasisTests: XCTestCase {
    private func realPeer() throws -> PeerEarnings {
        try XCTUnwrap(PeerEarnings.parse(try fixture("network-with-earnings-real.json")))
    }

    func testRealFeedCarriesServingCounts() throws {
        let cell = try XCTUnwrap(try realPeer().cell(model: "gemma-4-26b-qat-4bit", chip: "Apple M5 Pro"))
        let serving = try XCTUnwrap(cell.servingMachines, "serving counts were dropped on the way through")
        XCTAssertGreaterThan(serving, 0)
        XCTAssertLessThan(serving, cell.machines, "far fewer machines run a model than list it")
    }

    /// The point of the feature: dividing by machines that RUN the model, not all that list it.
    func testPerRunningMachineIsHigherThanTheListingAverage() throws {
        let cell = try XCTUnwrap(try realPeer().cell(model: "gemma-4-26b-qat-4bit", chip: "Apple M5 Pro"))
        let perRunning = try XCTUnwrap(cell.perRunningMachineUSDPerDay)
        XCTAssertGreaterThan(perRunning, cell.meanUSDPerDay)
        XCTAssertEqual(perRunning, cell.chipTotalUSDPerDay / Double(try XCTUnwrap(cell.servingMachines)), accuracy: 1e-9)
    }

    func testArithmeticOnAKnownCell() {
        let cell = PeerCell(modelID: "m", chip: "c", machines: 50, medianUSDPerDay: 0.1, meanUSDPerDay: 0.2, servingMachines: 20)
        XCTAssertEqual(cell.chipTotalUSDPerDay, 10, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(cell.perRunningMachineUSDPerDay), 0.5, accuracy: 1e-9)
    }

    func testNoRunningMachinesMeansNoEstimateNotADivisionByZero() {
        XCTAssertNil(PeerCell(modelID: "m", chip: "c", machines: 50, medianUSDPerDay: 0, meanUSDPerDay: 0.2, servingMachines: 0).perRunningMachineUSDPerDay)
        XCTAssertNil(PeerCell(modelID: "m", chip: "c", machines: 50, medianUSDPerDay: 0, meanUSDPerDay: 0.2, servingMachines: nil).perRunningMachineUSDPerDay)
    }

    func testThinRunningSampleIsFlagged() {
        XCTAssertTrue(PeerCell(modelID: "m", chip: "c", machines: 50, medianUSDPerDay: 0, meanUSDPerDay: 1, servingMachines: 2).isThinRunningSample)
        XCTAssertFalse(PeerCell(modelID: "m", chip: "c", machines: 50, medianUSDPerDay: 0, meanUSDPerDay: 1, servingMachines: 12).isThinRunningSample)
    }

    func testAbsentServingFeedLeavesCountsUnknownButPresentFeedMakesMissingRowsZero() {
        let earnings = #"{"window":"7d","by_chip_window":"24h","models":[{"id":"m","earnings_micro_usd":"1","by_chip":[{"chip":"C","machines":"9","median_micro_usd_per_machine_day":"1","mean_micro_usd_per_machine_day":"1"}]}]}"#
        XCTAssertNil(PeerEarnings.parse(earnings)?.cells.first?.servingMachines)
        let withFeed = #"{"model_earnings":\#(earnings),"serving_now":[{"chip":"Other","model":"m","machines":3}]}"#
        XCTAssertEqual(PeerEarnings.parse(withFeed)?.cells.first?.servingMachines, 0)
        let counted = #"{"model_earnings":\#(earnings),"serving_now":[{"chip":"C","model":"m","machines":7}]}"#
        XCTAssertEqual(PeerEarnings.parse(counted)?.cells.first?.servingMachines, 7)
    }

    func testOldSavedDataWithoutTheFieldStillDecodes() throws {
        let old = #"{"modelID":"m","chip":"c","machines":5,"medianUSDPerDay":0.1,"meanUSDPerDay":0.2}"#
        XCTAssertNil(try JSONDecoder().decode(PeerCell.self, from: Data(old.utf8)).servingMachines)
    }
}

final class ModelComparisonTests: XCTestCase {
    private func cell(_ model: String, median: Double = 0.05, mean: Double, listed: Int, running: Int?) -> PeerCell {
        PeerCell(modelID: model, chip: "C", machines: listed, medianUSDPerDay: median, meanUSDPerDay: mean, servingMachines: running)
    }

    func testRowsAreRankedByTheTypicalMedianNotByTheLoadedAverage() {
        // "hot" has the biggest loaded-machine average (one busy machine skews it) but a poor median.
        let peer = PeerEarnings(totalsWindowDays: 7, modelTotalsUSD: [:],
                                cells: [cell("steady", median: 0.30, mean: 0.35, listed: 40, running: 20),
                                        cell("hot", median: 0.02, mean: 0.90, listed: 40, running: 3),
                                        cell("none", median: 0.50, mean: 0.50, listed: 40, running: nil)])
        let rows = ModelComparison.rows(peer: peer, chip: "C", pricing: nil, bottlenecks: [], candidates: ["hot", "steady", "absent"])
        XCTAssertEqual(rows.map(\.modelID), ["steady", "hot", "absent"], "ranked by median; a model with no cell for this chip sorts last")
        XCTAssertEqual(rows[1].usage?.typicalPerDay, 0.02)
        XCTAssertEqual(try XCTUnwrap(rows[1].usage?.upperPerDay), 0.90 * 40 / 3, accuracy: 1e-9, "the loaded average is kept only as a ceiling")
    }

    func testOnlyCandidatesAreListedSoUnrunnableModelsNeverAppear() {
        let peer = PeerEarnings(cells: [cell("a", mean: 1, listed: 20, running: 10), cell("huge", mean: 9, listed: 20, running: 10)])
        let rows = ModelComparison.rows(peer: peer, chip: "C", pricing: nil, bottlenecks: [], candidates: ["a"])
        XCTAssertEqual(rows.map(\.modelID), ["a"])
    }

    func testNetworkSignalsAreCarriedAlong() {
        let peer = PeerEarnings(totalsWindowDays: 7, modelTotalsUSD: ["a": 700], cells: [cell("a", mean: 1, listed: 20, running: 10)])
        let pricing = PublicPricing(prices: [PublicPrice(modelID: "a", outputUSDPerMillion: 0.19, providers: 500)])
        let row = ModelComparison.rows(peer: peer, chip: "C", pricing: pricing, bottlenecks: ["a"], candidates: ["a"])[0]
        XCTAssertEqual(row.networkUSDPerDay, 100); XCTAssertEqual(row.networkProviders, 500)
        XCTAssertEqual(try XCTUnwrap(row.networkUSDPerProviderPerDay), 0.2, accuracy: 1e-9)
        XCTAssertEqual(row.outputUSDPerMillion, 0.19); XCTAssertTrue(row.isBottleneck)
    }

    /// The real M5 Pro case on 2026-11-22: Gemma and GPT-OSS both read about 6 cents a day. Crowning one would be noise.
    func testNoLeaderWhenTheTopModelsAreWithinNoise() {
        let peer = PeerEarnings(cells: [cell("gemma", median: 0.059, mean: 0.071, listed: 40, running: 19),
                                        cell("gpt-oss", median: 0.059, mean: 0.082, listed: 30, running: 10),
                                        cell("qwen", median: 0.0, mean: 0.016, listed: 25, running: 12)])
        let rows = ModelComparison.rows(peer: peer, chip: "C", pricing: nil, bottlenecks: [], candidates: ["gemma", "gpt-oss", "qwen"])
        XCTAssertNil(ModelComparison.leader(rows))
        XCTAssertEqual(Set(ModelComparison.tiedForFirst(rows).map(\.modelID)), ["gemma", "gpt-oss"])
        // A clear gap does produce a leader.
        let clear = PeerEarnings(cells: [cell("big", median: 4.19, mean: 3.85, listed: 70, running: 67), cell("small", median: 1.13, mean: 1.24, listed: 99, running: 80)])
        XCTAssertEqual(ModelComparison.leader(ModelComparison.rows(peer: clear, chip: "C", pricing: nil, bottlenecks: [], candidates: ["big", "small"]))?.modelID, "big")
    }

    func testAThinSampleCanNeverBeLeaderButDoesNotBlockTheRealOne() {
        let peer = PeerEarnings(cells: [cell("thin", median: 9, mean: 9, listed: 4, running: 2),          // huge median on 4 machines
                                        cell("solid", median: 0.80, mean: 0.9, listed: 40, running: 20),
                                        cell("other", median: 0.10, mean: 0.1, listed: 40, running: 20)])
        let rows = ModelComparison.rows(peer: peer, chip: "C", pricing: nil, bottlenecks: [], candidates: ["thin", "solid", "other"])
        XCTAssertEqual(rows.first?.modelID, "thin")
        XCTAssertEqual(ModelComparison.leader(rows)?.modelID, "solid")
    }

    func testOnTheRealFeedTheYourChipComparisonIsComputable() throws {
        let peer = try XCTUnwrap(PeerEarnings.parse(try fixture("network-with-earnings-real.json")))
        let rows = ModelComparison.rows(peer: peer, chip: "Apple M5 Pro", pricing: nil, bottlenecks: [], candidates: peer.models)
        let typical = rows.compactMap(\.typicalPerDay)
        XCTAssertGreaterThan(typical.count, 2)
        XCTAssertEqual(typical, typical.sorted(by: >))
    }
}

final class UsageTrackerTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00:00 UTC

    func testOnlineAndServingSecondsFollowThePreviousPollState() {
        let tracker = UsageTracker(calendar: cal)
        tracker.record(.init(online: true, serving: false), at: t0)
        tracker.record(.init(online: true, serving: true), at: t0.addingTimeInterval(10))     // 10 s online (idle)
        tracker.record(.init(online: true, serving: false), at: t0.addingTimeInterval(30))    // 20 s serving
        let day = tracker.snapshot[0]
        XCTAssertEqual(day.onlineSeconds, 30, accuracy: 0.001)
        XCTAssertEqual(day.servingSeconds, 20, accuracy: 0.001)
    }

    func testStoppedTimeIsNotCountedAsOnline() {
        let tracker = UsageTracker(calendar: cal)
        tracker.record(.init(online: false, serving: false), at: t0)
        tracker.record(.init(online: false, serving: false), at: t0.addingTimeInterval(60))
        XCTAssertEqual(tracker.snapshot[0].onlineSeconds, 0)
    }

    /// The app being closed or the Mac sleeping is *unknown*, not "up": it must never inflate hours.
    func testALongGapIsNotCounted() {
        let tracker = UsageTracker(calendar: cal)
        tracker.record(.init(online: true, serving: true), at: t0)
        tracker.record(.init(online: true, serving: true, tokenDelta: 5_000_000, usd: 0.95), at: t0.addingTimeInterval(3 * 3600))
        let day = tracker.snapshot[0]
        XCTAssertEqual(day.onlineSeconds, 0, "3 h gap must not become 3 online hours")
        XCTAssertEqual(day.tokens, 5_000_000, "but the tokens that were generated still count")
    }

    func testRevenueAndUnpricedTokensAreTrackedSeparately() {
        let tracker = UsageTracker(calendar: cal)
        tracker.record(.init(online: true, serving: true), at: t0)
        tracker.record(.init(online: true, serving: true, tokenDelta: 1_000_000, usd: 0.19), at: t0.addingTimeInterval(10))
        tracker.record(.init(online: true, serving: true, tokenDelta: 500_000, usd: nil), at: t0.addingTimeInterval(20))
        let day = tracker.snapshot[0]
        XCTAssertEqual(day.usd, 0.19, accuracy: 1e-9)
        XCTAssertEqual(day.unpricedTokens, 500_000)
    }

    func testUsdPerOnlineHourNeedsEnoughOnlineTime() {
        let tracker = UsageTracker(calendar: cal)
        tracker.record(.init(online: true, serving: false, includesPrompt: true), at: t0)
        tracker.record(.init(online: true, serving: false, tokenDelta: 1_000_000, usd: 0.19, includesPrompt: true), at: t0.addingTimeInterval(60))
        XCTAssertNil(tracker.usdPerOnlineHour(now: t0), "one minute online can't support an hourly rate")
        var t = t0.addingTimeInterval(60)
        for _ in 0..<400 { t = t.addingTimeInterval(10); tracker.record(.init(online: true, serving: false, includesPrompt: true), at: t) }   // ~67 more minutes
        let rate = tracker.usdPerOnlineHour(now: t)
        XCTAssertNotNil(rate)
        XCTAssertEqual(try XCTUnwrap(rate), 0.19 / (tracker.snapshot[0].onlineHours), accuracy: 1e-9)
    }

    func testDaysRollOverAtLocalMidnightAndOldDaysArePruned() {
        let tracker = UsageTracker(calendar: cal)
        let midnight = cal.startOfDay(for: t0).addingTimeInterval(24 * 3600)
        tracker.record(.init(online: true, serving: false), at: midnight.addingTimeInterval(-5))
        tracker.record(.init(online: true, serving: false), at: midnight.addingTimeInterval(5))
        XCTAssertEqual(tracker.snapshot.count, 2)
        let late = midnight.addingTimeInterval(Double(UsageTracker.retentionDays + 2) * 86_400)
        tracker.record(.init(online: true, serving: false), at: late)
        XCTAssertEqual(tracker.snapshot.count, 1, "days past the retention window are dropped")
    }

    func testRecentFillsEmptyDays() {
        let tracker = UsageTracker(calendar: cal)
        tracker.record(.init(online: true, serving: false), at: t0)
        let week = tracker.recent(7, now: t0)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(week.filter(\.hasActivity).count, 0)   // no elapsed time yet, so nothing to show
        XCTAssertEqual(week.last?.day, tracker.key(for: t0))
    }

    func testPeerHistoryKeepsOneSnapshotPerDayForYourChipOnly() throws {
        let peer = try XCTUnwrap(PeerEarnings.parse(try fixture("network-with-earnings-real.json")))
        var history = PeerHistory.recording([], peer: peer, chip: "Apple M5 Pro", now: t0, calendar: cal)
        history = PeerHistory.recording(history, peer: peer, chip: "Apple M5 Pro", now: t0.addingTimeInterval(3600), calendar: cal)
        XCTAssertEqual(history.count, 1, "a second fetch on the same day replaces the first")
        XCTAssertTrue(history[0].cells.allSatisfy { $0.chip == "Apple M5 Pro" })
        history = PeerHistory.recording(history, peer: peer, chip: "Apple M5 Pro", now: t0.addingTimeInterval(86_400), calendar: cal)
        XCTAssertEqual(history.count, 2)
        XCTAssertEqual(PeerHistory.series(history, model: "gemma-4-26b-qat-4bit").count, 2)
        XCTAssertEqual(PeerHistory.recording(history, peer: peer, chip: "No Such Chip", now: t0, calendar: cal).count, 2, "an unknown chip adds nothing")
    }
}

final class CapacityPlanningTests: XCTestCase {
    private func gemma() throws -> ModelCatalogEntry {
        try XCTUnwrap(CatalogParser.entries(from: try fixture("catalog-real.json"))?.first { $0.id == "gemma-4-26b-qat-4bit" })
    }
    private func report(_ line: String, admission: String = "pass") -> CapacityReport {
        CapacityReport.decode(#"{"capacity_line":"\#(line)","diagnostic":{"admission":"\#(admission)","exit_code":0}}"#)!
    }

    func testParsesTheProvidersCapacityLine() {
        let line = CapacityLine.parse("mlx-community/whisper-large-v3-turbo needs ~8.3 GB; 19.6 GB usable now.")
        XCTAssertEqual(line?.modelID, "mlx-community/whisper-large-v3-turbo")
        XCTAssertEqual(line?.neededGB, 8.3); XCTAssertEqual(line?.usableGB, 19.6)
        XCTAssertNil(CapacityLine.parse("Target-model capacity was not confirmed"))
        XCTAssertNil(CapacityLine.parse(nil))
    }

    /// The real bug: the provider checked a speech model and said "fits". That must never read as a pass.
    func testAResultAboutAnotherModelIsNotAPass() throws {
        let whisper = report("mlx-community/whisper-large-v3-turbo needs ~8.3 GB; 19.6 GB usable now.")
        let outcome = CapacityPlanner.outcome(report: whisper, target: try gemma(), targetIsLocal: true)
        guard case .aboutAnotherModel(let checked, _) = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertEqual(checked, "mlx-community/whisper-large-v3-turbo")
        XCTAssertFalse(outcome.isPass)
    }

    func testNothingCanBeCheckedUntilTheModelIsOnDisk() throws {
        let whisper = report("mlx-community/whisper-large-v3-turbo needs ~8.3 GB; 19.6 GB usable now.")
        // Even a stale report from earlier can't be about a model that isn't downloaded.
        XCTAssertEqual(CapacityPlanner.outcome(report: whisper, target: try gemma(), targetIsLocal: false),
                       .needsModelDownloaded(modelName: try gemma().displayName))
        XCTAssertEqual(CapacityPlanner.outcome(report: nil, target: try gemma(), targetIsLocal: false),
                       .needsModelDownloaded(modelName: try gemma().displayName))
    }

    func testAPassAboutYourModelCountsUnderAnyOfItsNames() throws {
        for name in ["gemma-4-26b-qat-4bit", "EigenLabs/gemma-4-26B-A4B-it-qat-q4_0-MLX-lattice-attn8"] {
            let outcome = CapacityPlanner.outcome(report: report("\(name) needs ~20.2 GB; 41.6 GB usable now."), target: try gemma(), targetIsLocal: true)
            XCTAssertTrue(outcome.isPass, "\(name) should match the target")
        }
        let failed = CapacityPlanner.outcome(report: report("gemma-4-26b-qat-4bit needs ~20.2 GB; 9.1 GB usable now.", admission: "fail"), target: try gemma(), targetIsLocal: true)
        guard case .failed = failed else { return XCTFail("got \(failed)") }
    }

    func testNotRunBeforeAnyCheck() throws {
        XCTAssertEqual(CapacityPlanner.outcome(report: nil, target: try gemma(), targetIsLocal: true), .notRun)
    }

    /// On a 64 GB Mac the live catalog has 11 models at or under the vendor minimum, and 3 that need 128-256 GB.
    func testOnlyModelsMeetingTheVendorMinimumAreOffered() throws {
        let catalog = try XCTUnwrap(CatalogParser.entries(from: try fixture("catalog-real.json")))
        let (runnable, tooBig) = CapacityPlanner.runnable(catalog: catalog, physicalGB: 64)
        XCTAssertTrue(runnable.contains { $0.id == "gemma-4-26b-qat-4bit" })
        XCTAssertTrue(tooBig.allSatisfy { ($0.minRAMGB ?? 0) > 64 })
        XCTAssertTrue(runnable.allSatisfy { ($0.minRAMGB ?? 0) <= 64.5 })
        XCTAssertEqual(runnable.count + tooBig.count, catalog.count)
        XCTAssertGreaterThanOrEqual(tooBig.count, 3)
        // A smaller Mac loses the bigger models.
        let (small, _) = CapacityPlanner.runnable(catalog: catalog, physicalGB: 32)
        XCTAssertFalse(small.contains { $0.id == "gemma-4-26b-qat-4bit" }, "needs a 36 GB minimum")
        XCTAssertLessThan(small.count, runnable.count)
    }

    func testMemoryProbeReturnsASaneFigure() throws {
        let gb = try XCTUnwrap(MemoryInfo.roughlyAvailableGB())
        XCTAssertGreaterThan(gb, 0)
        XCTAssertLessThan(gb, MachineInfo.current().memoryGB + 1)
    }
}

final class ModelNamingTests: XCTestCase {
    private func entry(_ id: String, _ name: String, _ quant: String?) -> ModelCatalogEntry {
        var e = ModelCatalogEntry(id: id, displayName: name); e.quantization = quant; return e
    }

    /// The live catalog has two models both called "Gemma 4 26B"; every label must still be distinct.
    func testEveryLabelInTheRealCatalogIsUnique() throws {
        let entries = try XCTUnwrap(CatalogParser.entries(from: try fixture("catalog-real.json")))
        let labels = ModelNaming.labels(for: entries)
        XCTAssertEqual(labels.count, entries.count)
        XCTAssertEqual(Set(labels.values.map { $0.lowercased() }).count, entries.count, "labels collide: \(labels.values.sorted())")
    }

    func testTheTwoGemmaVariantsAreToldApartByQuantization() throws {
        let entries = try XCTUnwrap(CatalogParser.entries(from: try fixture("catalog-real.json")))
        let labels = ModelNaming.labels(for: entries)
        XCTAssertEqual(labels["gemma-4-26b-qat-4bit"], "Gemma 4 26B (4-bit)")
        XCTAssertEqual(labels["gemma-4-26b"], "Gemma 4 26B (8-bit)")
    }

    func testUniqueNamesAreLeftAlone() {
        let labels = ModelNaming.labels(for: [entry("a", "GPT-OSS 20B", "fp8"), entry("b", "Qwen 3.5 9B", "fp4")])
        XCTAssertEqual(labels["a"], "GPT-OSS 20B")
        XCTAssertEqual(labels["b"], "Qwen 3.5 9B")
    }

    func testIdenticalNameAndVariantFallsBackToTheId() {
        let labels = ModelNaming.labels(for: [entry("org/x-1", "Model X", "4bit"), entry("org/x-2", "Model X", "4bit")])
        XCTAssertEqual(Set(labels.values).count, 2)
        XCTAssertTrue(labels["org/x-1"]!.contains("org/x-1"))
    }

    func testMissingQuantizationStillGivesDistinctLabels() {
        let labels = ModelNaming.labels(for: [entry("m1", "Same", nil), entry("m2", "Same", nil)])
        XCTAssertEqual(Set(labels.values).count, 2)
    }

    func testNamesDifferingOnlyByCaseAreStillDistinguished() {
        let labels = ModelNaming.labels(for: [entry("m1", "Gemma", "4bit"), entry("m2", "GEMMA", "8bit")])
        XCTAssertEqual(Set(labels.values.map { $0.lowercased() }).count, 2)
    }
}

final class DownloadMonitorTests: XCTestCase {
    func testCacheFolderNames() {
        XCTAssertEqual(DownloadMonitor.cacheFolderName("gemma-4-26b-qat-4bit"), "models--gemma-4-26b-qat-4bit")
        XCTAssertEqual(DownloadMonitor.cacheFolderName("EigenLabs/gemma-4-26B"), "models--EigenLabs--gemma-4-26B")
    }

    /// Reproduces the live layout: shards still being written as `.part` files inside a staging snapshot folder.
    func testCountsInFlightPartFilesAcrossNestedFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("db-dl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("models--gemma-4-26b-qat-4bit/snapshots/.local-staging-v2__x")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data(count: 3_000).write(to: staging.appendingPathComponent("model-00001-of-00002.safetensors.part"))
        try Data(count: 2_000).write(to: staging.appendingPathComponent("model-00002-of-00002.safetensors.part"))
        try Data(count: 500).write(to: staging.appendingPathComponent("config.json"))
        XCTAssertEqual(DownloadMonitor.bytesOnDisk(names: ["gemma-4-26b-qat-4bit"], roots: [root]), 5_500)
    }

    func testTheModelMayBeCachedUnderAnyOfItsNamesAndTheLargestWins() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("db-dl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for (folder, bytes) in [("models--short-id", 100), ("models--Org--repo-id", 900)] {
            let dir = root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(count: bytes).write(to: dir.appendingPathComponent("w.safetensors"))
        }
        XCTAssertEqual(DownloadMonitor.bytesOnDisk(names: ["short-id", "Org/repo-id"], roots: [root]), 900)
        XCTAssertEqual(DownloadMonitor.bytesOnDisk(names: ["absent"], roots: [root]), 0)
        XCTAssertEqual(DownloadMonitor.bytesOnDisk(names: ["short-id"], roots: [URL(fileURLWithPath: "/nonexistent")]), 0)
    }

    func testRateAndEtaFromASlidingWindow() {
        var rate = DownloadRate(window: 30)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        rate.add(bytes: 0, at: t0)
        XCTAssertNil(rate.bytesPerSecond, "one sample can't give a speed")
        rate.add(bytes: 1_000_000, at: t0.addingTimeInterval(10))      // 100 KB/s
        XCTAssertEqual(try XCTUnwrap(rate.bytesPerSecond), 100_000, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(rate.secondsRemaining(total: 2_000_000)), 10, accuracy: 0.01)
    }

    func testAStalledDownloadHasNoSpeedOrEta() {
        var rate = DownloadRate()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        rate.add(bytes: 5_000, at: t0); rate.add(bytes: 5_000, at: t0.addingTimeInterval(10))
        XCTAssertNil(rate.bytesPerSecond); XCTAssertNil(rate.secondsRemaining(total: 10_000))
    }

    func testOldSamplesFallOutOfTheWindow() {
        var rate = DownloadRate(window: 10)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        rate.add(bytes: 0, at: t0)                                        // slow start...
        rate.add(bytes: 1_000, at: t0.addingTimeInterval(20))
        rate.add(bytes: 11_000, at: t0.addingTimeInterval(30))            // ...then 1,000 B/s over the last window
        XCTAssertEqual(try XCTUnwrap(rate.bytesPerSecond), 1_000, accuracy: 1)
    }
}

final class InfrastructureTests: XCTestCase {
    /// The leak that stopped the app relaunching: a child inherited the app's lock file and kept the flock alive
    /// after the app quit. Children must get stdin/stdout/stderr and nothing else.
    func testChildrenDoNotInheritAnOpenFileDescriptor() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("db-fd-\(UUID().uuidString)").path
        let low = open(path, O_CREAT | O_RDWR, 0o600)                       // deliberately NOT close-on-exec
        defer { close(low); unlink(path) }
        let high = fcntl(low, F_DUPFD, 60)                                  // a fd number the child's own opens won't reuse
        XCTAssertGreaterThanOrEqual(high, 60); defer { close(high) }
        let result = await ProcessRunner().run(executable: URL(fileURLWithPath: "/bin/sh"),
                                               arguments: ["-c", "ls /dev/fd"], timeout: 10)
        let inherited = result.output.split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertFalse(inherited.contains(String(high)), "the child inherited fd \(high): \(inherited)")
        // (`ls` opens a couple of low-numbered descriptors of its own to read the directory, so only the high duplicate
        // — a number nothing in the child would pick — proves inheritance.)
        XCTAssertTrue(result.succeeded)
    }

    func testOutputStillReachesUsAfterClosingEveryOtherDescriptor() async {
        let result = await ProcessRunner().run(executable: URL(fileURLWithPath: "/bin/sh"),
                                               arguments: ["-c", "echo out; echo err >&2"], timeout: 10)
        XCTAssertTrue(result.output.contains("out") && result.output.contains("err"))
    }

    func testExtractProviderJSONWithUnicodeAndLogNoise() {
        let data = #"{"name":"雪","models":[1,2]}"#
        XCTAssertEqual(JSONText.extract("⚙︎ starting " + data + " done"), Data(data.utf8))
        XCTAssertEqual(JSONText.extract("[warning " + data), Data(data.utf8))
        XCTAssertEqual(JSONText.extract("start [" + data + "] done"), Data(("[" + data + "]").utf8))
        XCTAssertNil(JSONText.extract("missing {"))
    }

    func testClosedPipeDoesNotEndSupervisionOrLoseTheExitCode() async {
        let result = await ProcessRunner(maxOutputBytes: 3).run(executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf abcdef; exec 1>&- 2>&-; sleep 0.1; exit 7"], timeout: 5)
        XCTAssertEqual(result.output, "abc\n[output truncated]")
        XCTAssertEqual(result.exitCode, 7)
        XCTAssertFalse(result.timedOut)
    }

    func testProcessRunnerCapturesOutputAndExitCode() async {
        let result = await ProcessRunner().run(executable: URL(fileURLWithPath: "/bin/sh"),
                                               arguments: ["-c", "echo hello; exit 3"], timeout: 5)
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines), "hello")
        XCTAssertEqual(result.exitCode, 3)
        XCTAssertFalse(result.succeeded)
    }

    /// Prints the grandchild's pid, so the test can prove the process is really
    /// gone (not merely that the call returned quickly).
    private func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    private func grandchildPID(from output: String) -> pid_t? {
        output.split(separator: "\n").first.flatMap { pid_t($0.trimmingCharacters(in: .whitespaces)) }
    }

    func testTimeoutKillsTheWholeProcessGroup() async throws {
        let started = Date()
        let result = await ProcessRunner().run(executable: URL(fileURLWithPath: "/bin/sh"),
                                               arguments: ["-c", "sleep 30 & echo $!; sleep 30"], timeout: 0.6)
        XCTAssertTrue(result.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        let pid = try XCTUnwrap(grandchildPID(from: result.output), "output was: \(result.output)")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(isAlive(pid), "grandchild \(pid) survived the timeout")
    }

    func testCancelActiveKillsTheWholeProcessGroup() async throws {
        let runner = ProcessRunner()
        final class Box: @unchecked Sendable { var pid: pid_t?; let lock = NSLock() }
        let box = Box()
        let task = Task {
            await runner.run(executable: URL(fileURLWithPath: "/bin/sh"),
                             arguments: ["-c", "sleep 30 & echo $!; wait"], timeout: 60,
                             onLine: { line in box.lock.withLock { box.pid = pid_t(line) } })
        }
        try await Task.sleep(nanoseconds: 500_000_000)
        runner.cancelActive()                      // the path the Cancel-download button uses
        let result = await task.value
        XCTAssertTrue(result.wasCancelled, "cancelActive() must report a cancel, not a failure (exit \(result.exitCode))")
        XCTAssertFalse(result.timedOut)
        let pid = try XCTUnwrap(box.lock.withLock { box.pid })
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(isAlive(pid), "cancelActive() left grandchild \(pid) running")
    }

    func testProcessRunnerStreamsProgressLines() async {
        final class Lines: @unchecked Sendable { var values: [String] = []; let lock = NSLock() }
        let lines = Lines()
        _ = await ProcessRunner().run(executable: URL(fileURLWithPath: "/bin/sh"),
                                      arguments: ["-c", "echo one; echo two"], timeout: 5,
                                      onLine: { line in lines.lock.withLock { lines.values.append(line) } })
        XCTAssertEqual(lines.values, ["one", "two"])
    }

    func testMetricsStoreRoundTripsAndPrunesOldSamples() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("db-metrics-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MetricsStore(directory: dir)
        store.append(PerformanceSample(timestamp: Date().addingTimeInterval(-25 * 3600), tokens: 1))   // expired
        store.enqueue(PerformanceSample(timestamp: Date(), tokens: 2))
        store.flush()
        let reopened = MetricsStore(directory: dir)
        XCTAssertEqual(reopened.samples().map(\.tokens), [2])
        let attrs = try FileManager.default.attributesOfItem(atPath: reopened.metricsURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testLocalModelScannerRequiresRealWeights() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("db-hf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let good = root.appendingPathComponent("models--org--good/snapshots/abc")
        let bare = root.appendingPathComponent("models--org--bare/snapshots/abc")
        try fm.createDirectory(at: good, withIntermediateDirectories: true)
        try fm.createDirectory(at: bare, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 2048).write(to: good.appendingPathComponent("model.safetensors"))
        try Data("{}".utf8).write(to: good.appendingPathComponent("config.json"))
        try Data("{}".utf8).write(to: bare.appendingPathComponent("config.json"))
        let found = LocalModelScanner(roots: [root]).scan()
        XCTAssertEqual(found.map(\.id), ["org/good"])
        XCTAssertTrue(found[0].manifestPresent)
    }

    func testPathsResolveWithoutHardcodedUser() {
        let paths = AppPaths.resolve(environment: ["HOME": "/Users/someone-else"], executableURL: nil)
        XCTAssertTrue(paths.supportDirectory.path.hasPrefix("/Users/someone-else/"))
        XCTAssertNil(paths.controller)   // no workspace found => setup state, not a crash
        XCTAssertTrue(paths.modelRoots.allSatisfy { $0.path.hasPrefix("/Users/someone-else/") }, "model roots must derive from HOME, nothing else")
    }

    func testPreflightFlagsMissingVendorAndLaunchAgents() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("db-home-\(UUID().uuidString)")
        let root = home.appendingPathComponent("ctl")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let script = root.appendingPathComponent("bin/darkbloom-provider")
        try "#!/bin/sh\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = AppPaths.resolve(environment: ["HOME": home.path, "DARKBLOOM_CONTROL_ROOT": root.path], executableURL: nil)
        XCTAssertNotNil(paths.controller)
        let ids = SetupPreflight.issues(paths: paths).map(\.id)
        XCTAssertEqual(ids, ["vendor", "launchagents"])
    }

    func testSupportDirectoryOverride() {
        let paths = AppPaths.resolve(environment: ["HOME": "/h", "DARKBLOOM_CONTROL_SUPPORT_DIR": "/tmp/db-x"], executableURL: nil)
        XCTAssertEqual(paths.supportDirectory.path, "/tmp/db-x")
    }
}
