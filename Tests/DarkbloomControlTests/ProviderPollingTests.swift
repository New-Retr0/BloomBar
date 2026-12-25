import XCTest
import DarkbloomKit
@testable import DarkbloomControl

final class ProviderPollingTests: XCTestCase {
    private func fixture(_ body: String) throws -> (WrapperProviderService, AppPaths) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("controller")
        try ("#!/bin/sh\ncd \"$(dirname \"$0\")\" || exit 1\n" + body).write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let paths = AppPaths(home: dir, root: dir, controller: script, config: nil, supportDirectory: dir,
                             modelRoots: [], logsDirectory: dir, mlxfastCheckout: nil)
        return (WrapperProviderService(paths: paths), paths)
    }

    @MainActor func testDisplayReusesRecentReadButWakeRefreshes() async throws {
        let (service, paths) = try fixture(#"echo '{"running":true}'"#)
        let provider = ProviderStore(service: service, paths: paths, facts: { SetupFacts() })
        var reads = 0
        provider.onSnapshot = { _ in reads += 1 }
        await provider.refresh()
        let timestamp = try XCTUnwrap(provider.lastSuccessfulRead)
        await provider.refreshForDisplay(now: timestamp.addingTimeInterval(1))
        XCTAssertEqual(reads, 1)
        await provider.refreshAfterWake()
        XCTAssertEqual(reads, 2)
    }

    @MainActor func testWakeDiscardsOldPollAndCoalescesRetries() async throws {
        let (service, paths) = try fixture("""
        touch reading
        if [ -e release ]; then echo '{"running":true}'; exit; fi
        while [ ! -f release ]; do sleep 0.02; done
        echo '{"running":false}'
        """)
        let provider = ProviderStore(service: service, paths: paths, facts: { SetupFacts() })
        var reads = [Bool]()
        provider.onSnapshot = { reads.append($0.running) }
        let poll = Task { @MainActor in await provider.refresh() }
        let marker = paths.home.appendingPathComponent("reading")
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: marker.path) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard FileManager.default.fileExists(atPath: marker.path) else {
            try Data().write(to: paths.home.appendingPathComponent("release"))
            return XCTFail("Controller never started")
        }
        await provider.refreshAfterWake()
        await provider.refreshAfterWake()
        try Data().write(to: paths.home.appendingPathComponent("release"))
        await poll.value
        for _ in 0..<200 where reads.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(reads, [true])
    }

    @MainActor func testNewerCommandWinsOverEarlierPoll() async throws {
        let (service, paths) = try fixture("""
        touch reading
        while [ ! -f release ]; do sleep 0.02; done
        echo '{"running":false}'
        """)
        let provider = ProviderStore(service: service, paths: paths, facts: { SetupFacts() })
        let poll = Task { await provider.refresh() }
        let started = paths.home.appendingPathComponent("reading")
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: started.path) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: started.path))
        var newer = ProviderSnapshot()
        newer.running = true
        provider.apply(newer)
        try Data().write(to: paths.home.appendingPathComponent("release"))
        await poll.value
        XCTAssertTrue(provider.snapshot.running)
    }

    func testCancellingTransferDoesNotTerminateStatusRead() async throws {
        let (service, paths) = try fixture("""
        touch reading
        while [ ! -f release ]; do sleep 0.02; done
        echo '{"running":true}'
        """)
        let poll = Task { try await service.status() }
        let started = paths.home.appendingPathComponent("reading")
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: started.path) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: started.path))
        service.cancelCurrentOperation()
        try Data().write(to: paths.home.appendingPathComponent("release"))
        let snapshot = try await poll.value
        XCTAssertTrue(snapshot.running)
    }

    func testStatusKeepsLiveCountersAndRefreshesLogAfterSwitch() async throws {
        let (service, _) = try fixture("""
        case "$1" in
          catalog) echo '[{"id":"vendor/new"},{"id":"retired","active":false}]' ;;
          select-model)
            [ "$DARKBLOOM_MUTATION_QUIET" = 1 ] && [ "$2" = primary ] && [ "$3" = vendor/new ] || exit 2
            touch switched ;;
          status)
            if [ "$DARKBLOOM_SKIP_CAPACITY_LOG" = 1 ]; then
              echo '{"running":true,"requests_served":2}'
            elif [ -f switched ]; then
              echo '{"running":true,"last_capacity_event":"new"}'
            else
              echo '{"running":true,"requests_served":1,"last_capacity_event":"first"}'
            fi ;;
          *) exit 2 ;;
        esac
        """)
        let first = try await service.status()
        XCTAssertEqual(first.requestsServed, 1)
        let second = try await service.status()
        XCTAssertEqual(second.requestsServed, 2)
        XCTAssertEqual(second.lastCapacityEvent, "first")
        _ = try await service.catalog()
        do {
            _ = try await service.switchModel(modelID: "retired")
            XCTFail("Inactive model was accepted")
        } catch let error as ProviderError { XCTAssertEqual(error, .unknownModel) }
        let switched = try await service.switchModel(modelID: "vendor/new")
        XCTAssertEqual(switched.lastCapacityEvent, "new")
    }
}
