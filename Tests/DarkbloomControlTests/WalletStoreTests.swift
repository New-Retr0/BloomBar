import XCTest
import DarkbloomKit
@testable import DarkbloomControl

private actor TestVault: WalletKeyStorage {
    var key: String?
    private(set) var reads = 0
    enum Fault: Error { case read, save, remove }
    var fault: Fault?
    func fail(_ fault: Fault?) { self.fault = fault }
    func load() throws -> String? {
        reads += 1
        if fault == .read { throw Fault.read }
        return key
    }
    func save(_ key: String) throws {
        if fault == .save { throw Fault.save }
        self.key = key
    }
    func remove() throws {
        if fault == .remove { throw Fault.remove }
        key = nil
    }
}

@MainActor
final class WalletStoreTests: XCTestCase {
    private let vault = TestVault()

    private func wallet() -> WalletStore {
        WalletStore(storage: vault) { _ in
            try JSONDecoder().decode(WalletBalance.self, from: Data(#"{"balance_micro_usd":1250000,"withdrawable_micro_usd":1}"#.utf8))
        }
    }

    private func settle(_ store: WalletStore) async {
        for _ in 0..<200 where store.busy { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertFalse(store.busy)
    }

    func testMinutePollingAndManualRefreshShareOneAuthorizedRead() async throws {
        try await vault.save("example")
        var fetches = 0
        let store = WalletStore(storage: vault) { _ in
            fetches += 1
            if fetches == 2 { throw WalletClient.Failure.unavailable }
            return try JSONDecoder().decode(WalletBalance.self, from: Data(#"{"balance_micro_usd":1250000,"withdrawable_micro_usd":1}"#.utf8))
        }
        store.refreshIfNeeded()
        await settle(store)
        await vault.fail(.read)
        store.refreshIfNeeded(now: try XCTUnwrap(store.checked).addingTimeInterval(30))
        await settle(store)
        XCTAssertEqual(fetches, 1)
        store.refreshIfNeeded(now: try XCTUnwrap(store.checked).addingTimeInterval(61))
        await settle(store)
        XCTAssertNotNil(store.error)
        store.refreshIfNeeded()
        await settle(store)
        for _ in 0..<4 {
            store.refreshIfNeeded(now: try XCTUnwrap(store.checked).addingTimeInterval(61))
            await settle(store)
        }
        store.refresh()
        await settle(store)
        XCTAssertEqual(fetches, 8)
        XCTAssertEqual(store.balance?.total, 1_250_000)
        let reads = await vault.reads
        XCTAssertEqual(reads, 1)
        XCTAssertFalse(store.needsUnlock)
    }

    func testRepeatedFailuresThrottleAutomaticReadsUntilManualSuccess() async throws {
        try await vault.save("example")
        var fetches = 0
        let store = WalletStore(storage: vault) { _ in
            fetches += 1
            if fetches <= 2 { throw WalletClient.Failure.unavailable }
            return try JSONDecoder().decode(WalletBalance.self, from: Data(#"{"balance_micro_usd":1,"withdrawable_micro_usd":1}"#.utf8))
        }
        for _ in 0..<6 {
            store.refreshIfNeeded()
            await settle(store)
        }
        XCTAssertEqual(fetches, 2)
        store.refresh()
        await settle(store)
        XCTAssertNil(store.error)
        XCTAssertEqual(fetches, 3)
        store.refreshIfNeeded(now: try XCTUnwrap(store.checked).addingTimeInterval(60))
        await settle(store)
        XCTAssertEqual(fetches, 4)
        let reads = await vault.reads
        XCTAssertEqual(reads, 1)
    }

    func testRetryAfterDelaysTheFirstAutomaticRetry() async throws {
        try await vault.save("example")
        var fetches = 0
        let store = WalletStore(storage: vault) { _ in
            fetches += 1
            throw WalletClient.Failure.retryAfter(180)
        }
        store.refreshIfNeeded()
        await settle(store)
        store.refreshIfNeeded(now: Date().addingTimeInterval(120))
        await settle(store)
        XCTAssertEqual(fetches, 1)
        store.refreshIfNeeded(now: Date().addingTimeInterval(181))
        await settle(store)
        XCTAssertEqual(fetches, 2)
    }

    func testNewConnectionReusesKeyUntilDisconnect() async throws {
        let store = wallet()
        store.refresh(using: "example")
        await settle(store)
        await vault.fail(.read)
        store.refreshIfNeeded(now: try XCTUnwrap(store.checked).addingTimeInterval(61))
        await settle(store)
        let reads = await vault.reads
        XCTAssertEqual(reads, 0)
        XCTAssertNotNil(store.balance)
        await vault.fail(nil)
        store.disconnect()
        await settle(store)
        store.refreshIfNeeded(now: .distantFuture)
        await settle(store)
        XCTAssertNil(store.balance)
        store.refresh()
        await settle(store)
        XCTAssertNil(store.balance)
        XCTAssertFalse(store.connected)
        let finalReads = await vault.reads
        XCTAssertEqual(finalReads, 1)
    }

    func testDeniedRestoreWaitsForExplicitRetry() async throws {
        try await vault.save("example")
        await vault.fail(.read)
        let store = wallet()
        store.refreshIfNeeded()
        await settle(store)
        await vault.fail(nil)
        for _ in 0..<4 {
            store.refreshIfNeeded(now: .distantFuture)
            await settle(store)
        }
        let reads = await vault.reads
        XCTAssertEqual(reads, 1)
        XCTAssertTrue(store.needsUnlock)
        store.refresh()
        await settle(store)
        XCTAssertFalse(store.needsUnlock)
        XCTAssertNotNil(store.balance)
    }

    func testBothMenuAmountsUseCents() {
        XCTAssertEqual(Fmt.cents(Decimal(0.0001)), "$0.00")
        XCTAssertEqual(Fmt.cents(Decimal(6_289_469) / 1_000_000), "$6.29")
        XCTAssertEqual(Fmt.cents(Decimal(125_005_000) / 1_000_000), "$125.01")
        XCTAssertEqual(Fmt.cents(Decimal(100)), "$100.00")
    }

    func testConnectRestartDisconnectRestart() async {
        let first = wallet()
        first.refresh(using: "example")
        await settle(first)
        XCTAssertTrue(first.connected)
        let second = wallet()
        second.refreshIfNeeded()
        await settle(second)
        XCTAssertEqual(second.balance?.total, 1_250_000)
        second.disconnect()
        await settle(second)
        XCTAssertFalse(second.connected)
        XCTAssertNil(second.balance)
        let last = wallet()
        last.refreshIfNeeded()
        await settle(last)
        XCTAssertFalse(last.connected)
        XCTAssertNil(last.balance)
    }

    func testFailedOrCancelledCheckNeverSaves() async {
        let invalid = WalletStore(storage: vault) { _ in throw WalletClient.Failure.invalidKey }
        invalid.refresh(using: "invalid")
        await settle(invalid)
        XCTAssertNotNil(invalid.error)
        let cancelled = wallet()
        cancelled.refresh(using: "cancel")
        cancelled.cancelConnection()
        await settle(cancelled)
        let saved = await vault.key
        XCTAssertNil(saved)
        XCTAssertFalse(cancelled.connected)
    }

    func testKeychainErrorsAreVisibleAndRetryable() async {
        let store = wallet()
        await vault.fail(.save)
        store.refresh(using: "example")
        await settle(store)
        XCTAssertFalse(store.connected)
        XCTAssertNotNil(store.error)
        XCTAssertNil(store.balance)
        await vault.fail(nil)
        store.refresh(using: "example")
        await settle(store)
        await vault.fail(.read)
        let next = wallet()
        next.refreshIfNeeded()
        await settle(next)
        XCTAssertTrue(next.needsUnlock)
        XCTAssertNotNil(next.error)
        await vault.fail(.remove)
        next.refresh()
        await settle(next)
        next.disconnect()
        await settle(next)
        XCTAssertTrue(next.connected)
        XCTAssertNotNil(next.error)
        await vault.fail(nil)
        next.disconnect()
        await settle(next)
        XCTAssertFalse(next.connected)
    }

    func testRejectedSavedKeyRemainsRemovable() async throws {
        try await vault.save("example")
        let store = WalletStore(storage: vault) { _ in throw WalletClient.Failure.invalidKey }
        store.refreshIfNeeded()
        await settle(store)
        XCTAssertNotNil(store.error)
        XCTAssertTrue(store.connected)
        store.disconnect()
        await settle(store)
        let saved = await vault.key
        XCTAssertNil(saved)
    }

    func testDemoNeverLoadsOrConnects() {
        let store = WalletStore(storage: nil) { _ in XCTFail(); throw WalletClient.Failure.unavailable }
        store.refreshIfNeeded()
        store.refresh(using: "example")
        XCTAssertFalse(store.busy)
    }
}
