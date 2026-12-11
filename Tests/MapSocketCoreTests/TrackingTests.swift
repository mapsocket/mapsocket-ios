import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import MapSocketCore

final class SkipRuleTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testStaleFixes() {
        XCTAssertNil(LocationRules.skipReason(for: fix(at: now.addingTimeInterval(-120)), now: now), "exactly 2 min is fine")
        XCTAssertEqual(LocationRules.skipReason(for: fix(at: now.addingTimeInterval(-121)), now: now), .tooOld)
    }

    func testInaccurateFixes() {
        XCTAssertNil(LocationRules.skipReason(for: fix(accuracy: 1000, at: now), now: now))
        XCTAssertEqual(LocationRules.skipReason(for: fix(accuracy: 1000.1, at: now), now: now), .tooInaccurate)
    }

    func testInvalidFixes() {
        XCTAssertEqual(LocationRules.skipReason(for: fix(accuracy: -1, at: now), now: now), .invalid)
        XCTAssertEqual(LocationRules.skipReason(for: fix(91, 0, at: now), now: now), .invalid)
        XCTAssertEqual(LocationRules.skipReason(for: fix(.nan, 0, at: now), now: now), .invalid)
    }

    func testTrackOnceRefusesStaleAndInaccurateFixesWithoutCallingTheApi() async throws {
        MockURLProtocol.reset()
        let clock = TestClock()
        let provider = FakeLocationProvider()
        let client = try makeClient(provider: provider, clock: clock)
        client.setUserId("u1")

        provider.nextFix = .success(fix(at: clock.now.addingTimeInterval(-300)))
        do {
            _ = try await client.trackOnce()
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 0, code: "location_skipped")
        }

        provider.nextFix = .success(fix(accuracy: 2500, at: clock.now))
        do {
            _ = try await client.trackOnce()
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 0, code: "location_skipped")
        }
        XCTAssertTrue(MockURLProtocol.requests.isEmpty)
    }

    func testTrackOnceNeedsUserIdAndPermission() async throws {
        MockURLProtocol.reset()
        let provider = FakeLocationProvider()
        let client = try makeClient(provider: provider)
        do {
            _ = try await client.trackOnce()
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 0, code: "missing_user_id")
        }
        client.setUserId("u1")
        provider.permissionStatus = .denied
        do {
            _ = try await client.trackOnce()
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 0, code: "permission_denied")
        }
        XCTAssertThrowsError(try makeClient(provider: provider).startTracking(options: .responsive)) { error in
            assertMapSocketError(error, status: 0, code: "missing_user_id")
        }
    }
}

final class StationaryDetectionTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testStaysPutForThreeMinutes() {
        var d = StationaryDetector()
        XCTAssertFalse(d.update(with: fix(at: t0)))
        XCTAssertFalse(d.update(with: fix(38.71025, -9.14045, at: t0.addingTimeInterval(60))))
        XCTAssertFalse(d.update(with: fix(at: t0.addingTimeInterval(179))))
        XCTAssertTrue(d.update(with: fix(38.7103, -9.1405, at: t0.addingTimeInterval(180))))
    }

    func testMovingResetsTheAnchor() {
        var d = StationaryDetector()
        _ = d.update(with: fix(at: t0))
        // ~220 m north.
        XCTAssertFalse(d.update(with: fix(38.7122, -9.1404, at: t0.addingTimeInterval(200))))
        XCTAssertEqual(d.anchor?.latitude, 38.7122)
        XCTAssertFalse(d.update(with: fix(38.7122, -9.1404, at: t0.addingTimeInterval(300))))
        XCTAssertTrue(d.update(with: fix(38.7122, -9.1404, at: t0.addingTimeInterval(380))))
    }

    func testSpeedMeansMoving() {
        var d = StationaryDetector()
        _ = d.update(with: fix(at: t0))
        XCTAssertFalse(d.update(with: fix(at: t0.addingTimeInterval(400), speed: 1.2)))
    }

    func testPoorAccuracyWidensTheRadius() {
        var d = StationaryDetector()
        _ = d.update(with: fix(accuracy: 150, at: t0))
        // ~110 m away but within the fix's 150 m accuracy.
        XCTAssertTrue(d.update(with: fix(38.7112, -9.1404, accuracy: 150, at: t0.addingTimeInterval(200))))
    }

    func testDistance() {
        let d = LocationRules.distanceMeters(
            Coordinate(latitude: 51.5007, longitude: -0.1246),
            Coordinate(latitude: 48.8584, longitude: 2.2945)
        )
        XCTAssertEqual(d, 341_500, accuracy: 1_500)
    }
}

final class TrackingDeciderTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testResponsiveThrottlesThenSendsStoppedOnceAndGoesQuiet() {
        var decider = TrackingDecider(options: .responsive)
        XCTAssertEqual(decider.evaluate(fix(at: t0), now: t0), .send(stopped: false, stationaryChanged: false))
        // Moving: throttled to every 150 s.
        let moved1 = fix(38.7200, -9.1404, at: t0.addingTimeInterval(60))
        XCTAssertEqual(decider.evaluate(moved1, now: moved1.timestamp), .skip(.throttled, stopped: false))
        let moved2 = fix(38.7300, -9.1404, at: t0.addingTimeInterval(160))
        XCTAssertEqual(decider.evaluate(moved2, now: moved2.timestamp), .send(stopped: false, stationaryChanged: false))
        // Stays put 3 min: one stopped=true, immediately (not throttled), then nothing.
        let still1 = fix(38.7300, -9.1404, at: t0.addingTimeInterval(250))
        XCTAssertEqual(decider.evaluate(still1, now: still1.timestamp), .skip(.throttled, stopped: false))
        let still2 = fix(38.7300, -9.1404, at: t0.addingTimeInterval(340))
        XCTAssertEqual(decider.evaluate(still2, now: still2.timestamp), .send(stopped: true, stationaryChanged: true))
        let still3 = fix(38.7300, -9.1404, at: t0.addingTimeInterval(900))
        XCTAssertEqual(decider.evaluate(still3, now: still3.timestamp), .skip(.stationary, stopped: true))
        // Moves again: sent at once with stopped=false.
        let away = fix(38.7400, -9.1404, at: t0.addingTimeInterval(910))
        XCTAssertEqual(decider.evaluate(away, now: away.timestamp), .send(stopped: false, stationaryChanged: true))
    }

    func testContinuousKeepsSendingWhileStationary() {
        var decider = TrackingDecider(options: .continuous)
        var sent = 0
        for i in 0..<20 {
            let f = fix(at: t0.addingTimeInterval(Double(i) * 30))
            if case .send = decider.evaluate(f, now: f.timestamp) {
                sent += 1
            }
        }
        XCTAssertEqual(sent, 20)
        XCTAssertEqual(decider.lastSentStopped, true)
    }

    func testSkipRulesComeFirst() {
        var decider = TrackingDecider(options: .continuous)
        XCTAssertEqual(decider.evaluate(fix(at: t0.addingTimeInterval(-500)), now: t0), .skip(.tooOld, stopped: false))
        XCTAssertEqual(decider.evaluate(fix(accuracy: 1500, at: t0), now: t0), .skip(.tooInaccurate, stopped: false))
        XCTAssertNil(decider.lastSentAt)
    }

    func testSignificantChangeIsNotThrottled() {
        var decider = TrackingDecider(options: .efficient)
        XCTAssertEqual(decider.evaluate(fix(at: t0), now: t0), .send(stopped: false, stationaryChanged: false))
        let next = fix(38.7200, -9.1404, at: t0.addingTimeInterval(300))
        XCTAssertEqual(decider.evaluate(next, now: next.timestamp), .send(stopped: false, stationaryChanged: false))
        XCTAssertNil(decider.idleFix(now: t0.addingTimeInterval(3600)), "no idle inference for significant changes")
    }

    func testIdleFixInfersAStopBehindTheDistanceFilter() {
        var decider = TrackingDecider(options: .responsive)
        _ = decider.evaluate(fix(at: t0), now: t0)
        XCTAssertNil(decider.idleFix(now: t0.addingTimeInterval(100)))
        let idle = try! XCTUnwrap(decider.idleFix(now: t0.addingTimeInterval(200)))
        XCTAssertEqual(idle.timestamp, t0.addingTimeInterval(200))
        XCTAssertEqual(idle.latitude, 38.7102)
        XCTAssertEqual(decider.evaluate(idle, now: idle.timestamp), .send(stopped: true, stationaryChanged: true))
        XCTAssertNil(decider.idleFix(now: t0.addingTimeInterval(1000)), "already sent stopped")
    }

    func testClientHandlesFixesAndTellsTheProviderAboutStops() async throws {
        MockURLProtocol.reset()
        let clock = TestClock()
        let provider = FakeLocationProvider()
        let client = try makeClient(provider: provider, clock: clock)
        client.setUserId("u1")
        try client.startTracking(options: .responsive)
        XCTAssertTrue(client.isTracking)
        XCTAssertEqual(provider.started, .responsive)

        let stream = client.broadcaster.stream()
        var iterator = stream.makeAsyncIterator()

        provider.onFix?(fix(at: clock.now))
        let first = await iterator.next()
        guard case .location(let update)? = first else {
            return XCTFail("expected a location update, got \(String(describing: first))")
        }
        XCTAssertEqual(update.status, .sent)
        XCTAssertFalse(update.stopped)

        clock.advance(200)
        client.heartbeat()
        let second = await iterator.next()
        guard case .location(let stoppedUpdate)? = second else {
            return XCTFail("expected a location update, got \(String(describing: second))")
        }
        XCTAssertEqual(stoppedUpdate.status, .sent)
        XCTAssertTrue(stoppedUpdate.stopped)
        XCTAssertEqual(provider.stationaryCalls, [true])
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
        XCTAssertEqual(MockURLProtocol.requests[1].json?["stopped"] as? Bool, true)

        client.stopTracking()
        XCTAssertFalse(client.isTracking)
        XCTAssertNil(provider.started)
    }

    func testTrackingStateIsPersistedAndResumed() throws {
        let store = InMemoryStore()
        let provider = FakeLocationProvider()
        let first = try makeClient(provider: provider, store: store)
        first.setUserId("u1")
        var options = TrackingOptions.continuous
        options.desiredIntervalSeconds = 45
        try first.startTracking(options: options)
        first.suspend()

        let provider2 = FakeLocationProvider()
        let second = try makeClient(provider: provider2, store: store)
        XCTAssertEqual(second.getUserId(), "u1")
        XCTAssertTrue(second.resumeTrackingIfNeeded())
        XCTAssertEqual(provider2.started?.desiredIntervalSeconds, 45)
        XCTAssertEqual(provider2.started?.preset, "continuous")

        second.stopTracking()
        let third = try makeClient(provider: FakeLocationProvider(), store: store)
        XCTAssertFalse(third.resumeTrackingIfNeeded())
    }

    func testPresetsByName() {
        XCTAssertEqual(TrackingOptions.preset(named: "Efficient"), .efficient)
        XCTAssertEqual(TrackingOptions.preset(named: "responsive"), .responsive)
        XCTAssertEqual(TrackingOptions.preset(named: "continuous"), .continuous)
        XCTAssertNil(TrackingOptions.preset(named: "turbo"))
        XCTAssertTrue(TrackingOptions.efficient.useSignificantLocationChanges)
        XCTAssertFalse(TrackingOptions.continuous.stopWhenStationary)
    }
}

final class MockedFlagTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func encoded(_ simulated: Bool?) throws -> [String: Any] {
        let body = TrackRequest.make(
            fix: fix(at: now, simulated: simulated),
            userId: "u1",
            stopped: false,
            foreground: true,
            deviceId: "d1",
            description: nil,
            metadata: nil,
            device: testDevice
        )
        let data = try JSONEncoder().encode(body)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testSimulatedBySoftwareMapsToMocked() throws {
        XCTAssertEqual(try encoded(true)["mocked"] as? Bool, true)
        XCTAssertEqual(try encoded(false)["mocked"] as? Bool, false)
        XCTAssertNil(try encoded(nil)["mocked"])
    }

    func testOptionalFieldsAreOmitted() throws {
        let json = try encoded(nil)
        XCTAssertNil(json["description"])
        XCTAssertNil(json["metadata"])
        XCTAssertEqual(json["foreground"] as? Bool, true)
    }
}

final class QueueTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    private func body(_ i: Int) -> TrackRequest {
        TrackRequest.make(
            fix: fix(Double(i) / 100, 0, at: Date(timeIntervalSince1970: 1_800_000_000 + Double(i))),
            userId: "u1",
            stopped: false,
            foreground: true,
            deviceId: nil,
            description: nil,
            metadata: nil,
            device: testDevice
        )
    }

    func testCapDropsOldest() {
        let storage = InMemoryQueueStorage()
        let queue = TrackQueue(storage: storage)
        for i in 0..<55 {
            queue.enqueue(body(i))
        }
        XCTAssertEqual(queue.count, 50)
        XCTAssertEqual(queue.first?.body.latitude, 0.05, "the 5 oldest were dropped")
        XCTAssertEqual(queue.all.last?.body.latitude, 0.54)

        let reloaded = TrackQueue(storage: storage)
        XCTAssertEqual(reloaded.all, queue.all, "persisted")
    }

    func testFileStorageRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mapsocket-test-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("queue.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let queue = TrackQueue(storage: FileQueueStorage(url: url))
        queue.enqueue(body(1))
        queue.enqueue(body(2))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let reloaded = TrackQueue(storage: FileQueueStorage(url: url))
        XCTAssertEqual(reloaded.all.map(\.body.latitude), [0.01, 0.02])
        reloaded.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testFailedTracksAreQueuedAndReplayedInOrderWithOriginalTimes() async throws {
        let clock = TestClock()
        let provider = FakeLocationProvider()
        let storage = InMemoryQueueStorage()
        let client = try makeClient(provider: provider, queueStorage: storage, clock: clock)
        client.setUserId("u1")

        // Offline: three trackOnce calls fail (each after 3 retries) and are queued.
        MockURLProtocol.fail(.notConnectedToInternet)
        var recordedAts: [String] = []
        for i in 0..<3 {
            provider.nextFix = .success(fix([38.71, 38.711, 38.712][i], -9.14, at: clock.now))
            do {
                _ = try await client.trackOnce()
                XCTFail("expected an error")
            } catch {
                assertMapSocketError(error, status: 0, code: "network_error")
            }
            recordedAts.append(ISO8601.string(from: clock.now))
            clock.advance(60)
        }
        XCTAssertEqual(client.queuedCount, 3)

        // Back online: the next call replays the queue first, oldest first, then sends the new fix.
        MockURLProtocol.reset()
        MockURLProtocol.respond(200, json: trackResponseJSON)
        provider.nextFix = .success(fix(38.75, -9.14, at: clock.now))
        _ = try await client.trackOnce()

        let sent = MockURLProtocol.requests.compactMap(\.json)
        XCTAssertEqual(sent.count, 4)
        XCTAssertEqual(sent.map { $0["latitude"] as? Double }, [38.71, 38.711, 38.712, 38.75])
        XCTAssertEqual(sent.prefix(3).map { $0["recordedAt"] as? String }, recordedAts)
        XCTAssertEqual(client.queuedCount, 0)
        XCTAssertNil(storage.load(), "queue file removed once empty")
    }

    func testRejectedQueueEntriesAreDroppedNotRetriedForever() async throws {
        let clock = TestClock()
        let provider = FakeLocationProvider()
        let client = try makeClient(provider: provider, clock: clock)
        client.setUserId("u1")
        MockURLProtocol.respond(503)
        provider.nextFix = .success(fix(at: clock.now))
        _ = try? await client.trackOnce()
        XCTAssertEqual(client.queuedCount, 1)

        MockURLProtocol.reset()
        MockURLProtocol.respond(400, json: #"{"error":{"code":"invalid_request","message":"bad"}}"#)
        let remaining = await client.flushQueue()
        XCTAssertEqual(remaining, 0)
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
    }

    func testClientErrorsAreNotQueued() async throws {
        let clock = TestClock()
        let provider = FakeLocationProvider()
        let client = try makeClient(provider: provider, clock: clock)
        client.setUserId("u1")
        MockURLProtocol.respond(402, json: #"{"error":{"code":"plan_limit","message":"limit"}}"#)
        provider.nextFix = .success(fix(at: clock.now))
        do {
            _ = try await client.trackOnce()
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 402, code: "plan_limit")
        }
        XCTAssertEqual(client.queuedCount, 0)
    }
}

final class EventStreamTests: XCTestCase {
    func testTrackOnceEmitsLocationAndEvents() async throws {
        MockURLProtocol.reset()
        let clock = TestClock()
        let provider = FakeLocationProvider()
        let client = try makeClient(provider: provider, clock: clock)
        client.setUserId("courier-118")
        MockURLProtocol.respond(200, json: trackResponseJSON)
        provider.nextFix = .success(fix(at: clock.now, simulated: true))

        let stream = client.broadcaster.stream()
        let other = client.broadcaster.stream()
        let result = try await client.trackOnce()
        XCTAssertEqual(result.events.count, 2)
        XCTAssertEqual(MockURLProtocol.requests.first?.json?["mocked"] as? Bool, true)

        var iterator = stream.makeAsyncIterator()
        guard case .location(let update)? = await iterator.next() else { return XCTFail("expected location") }
        XCTAssertEqual(update.status, .sent)
        XCTAssertEqual(update.location.isSimulated, true)
        guard case .events(let events, let user)? = await iterator.next() else { return XCTFail("expected events") }
        XCTAssertEqual(events.map(\.type), [.enteredGeofence, .unknown("user.teleported")])
        XCTAssertEqual(user?.userId, "courier-118")

        var otherIterator = other.makeAsyncIterator()
        guard case .location? = await otherIterator.next() else { return XCTFail("every stream gets every event") }
    }

    func testDelegateIsCalledOnCallbackQueue() throws {
        final class Spy: MapSocketDelegate {
            let expectation: XCTestExpectation
            var errors: [MapSocketError] = []
            init(_ e: XCTestExpectation) { expectation = e }
            func didFail(_ error: MapSocketError) {
                errors.append(error)
                expectation.fulfill()
            }
        }
        let broadcaster = EventBroadcaster(callbackQueue: DispatchQueue(label: "spy"))
        let spy = Spy(expectation(description: "didFail"))
        broadcaster.delegate = spy
        broadcaster.emit(.error(MapSocketError(status: 0, code: "network_error", message: "offline")))
        wait(for: [spy.expectation], timeout: 2)
        XCTAssertEqual(spy.errors.first?.code, "network_error")
    }
}
