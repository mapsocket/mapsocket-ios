import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import MapSocketCore

final class RequestBuildingTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    func testTrackRequestHeadersAndBody() async throws {
        let clock = TestClock()
        let provider = FakeLocationProvider()
        provider.isInForeground = false
        provider.nextFix = .success(fix(at: clock.now.addingTimeInterval(-5), speed: 3))
        let store = InMemoryStore()
        let client = try makeClient(provider: provider, store: store, clock: clock)
        client.setUserId("courier-118")
        client.setDescription("Courier 118")
        client.setMetadata(["vehicle": "bike", "shift": 2])
        MockURLProtocol.respond(200, json: trackResponseJSON)

        _ = try await client.trackOnce()

        let requests = MockURLProtocol.requests
        XCTAssertEqual(requests.count, 1)
        let r = requests[0]
        XCTAssertEqual(r.request.httpMethod, "POST")
        XCTAssertEqual(r.request.url?.absoluteString, "https://api.mapsocket.test/v1/track")
        XCTAssertEqual(r.request.value(forHTTPHeaderField: "Authorization"), "pk_live_example")
        XCTAssertEqual(r.request.value(forHTTPHeaderField: "User-Agent"), "mapsocket-ios/0.3.0")
        XCTAssertEqual(r.request.value(forHTTPHeaderField: "Content-Type"), "application/json")

        let body = try XCTUnwrap(r.json)
        XCTAssertEqual(body["userId"] as? String, "courier-118")
        XCTAssertEqual(body["latitude"] as? Double, 38.7102)
        XCTAssertEqual(body["longitude"] as? Double, -9.1404)
        XCTAssertEqual(body["accuracy"] as? Double, 12)
        XCTAssertEqual(body["stopped"] as? Bool, false)
        XCTAssertEqual(body["foreground"] as? Bool, false)
        XCTAssertEqual(body["description"] as? String, "Courier 118")
        XCTAssertEqual((body["metadata"] as? [String: Any])?["vehicle"] as? String, "bike")
        XCTAssertEqual((body["metadata"] as? [String: Any])?["shift"] as? Double, 2)
        XCTAssertEqual(body["deviceType"] as? String, "iOS")
        XCTAssertEqual(body["deviceOS"] as? String, "17.2.0")
        XCTAssertEqual(body["deviceMake"] as? String, "Apple")
        XCTAssertEqual(body["deviceModel"] as? String, "iPhone15,2")
        XCTAssertEqual(body["deviceId"] as? String, client.deviceId)
        XCTAssertNil(body["mocked"], "mocked is omitted when the OS can't tell")
        XCTAssertEqual(body["speed"] as? Double, 3)
        XCTAssertNil(body["course"], "course is omitted when the fix has none")
        let recordedAt = try XCTUnwrap(body["recordedAt"] as? String)
        XCTAssertTrue(recordedAt.hasSuffix("Z"))
        XCTAssertEqual(recordedAt, "2027-01-15T07:59:55.000Z")
    }

    func testBaseUrlTrailingSlashAndDefaultUserAgent() throws {
        var options = MapSocketOptions(baseUrl: URL(string: "https://example.test/")!, logLevel: .none)
        options.userAgent = "mapsocket-react-native/0.1.0"
        let api = APIClient(
            publishableKey: "pk_live_example",
            options: options,
            session: MockURLProtocol.session(),
            sleeper: { _ in },
            logger: MapSocketLogger(level: .none)
        )
        let request = try api.makeRequest(method: "GET", path: "/context")
        XCTAssertEqual(request.url?.absoluteString, "https://example.test/v1/context")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "mapsocket-react-native/0.1.0")
        XCTAssertEqual(request.timeoutInterval, 10)
        XCTAssertNil(request.value(forHTTPHeaderField: "Content-Type"))
    }

    func testContextQuery() async throws {
        let client = try makeClient()
        MockURLProtocol.respond(200, json: #"{ "geofences": [], "place": null, "country": { "type": "country", "code": "PT", "name": "Portugal" }, "state": null }"#)
        let result = try await client.getContext(latitude: 38.7101, longitude: -9.1405)
        XCTAssertEqual(result.country?.code, "PT")
        let r = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(r.request.httpMethod, "GET")
        XCTAssertEqual(r.request.url?.path, "/v1/context")
        XCTAssertEqual(r.query["coordinates"], "38.7101,-9.1405")
    }

    func testCoordinatesNeverUseExponentNotation() {
        XCTAssertEqual(APIClient.pair(0.00001, -0.0000001), "0.00001,-0.0000001")
        XCTAssertEqual(APIClient.pair(0, -0.0), "0,0")
        XCTAssertEqual(APIClient.pair(51.5, -0.1276), "51.5,-0.1276")
    }

    func testSearchPlacesQuery() async throws {
        let client = try makeClient()
        MockURLProtocol.respond(200, json: #"{ "places": [ { "id": "p1", "name": "Café", "chain": { "slug": "starbucks", "name": "Starbucks" }, "categories": ["cafe"], "source": "osm", "distance": 42.5 } ] }"#)
        let places = try await client.searchPlaces(
            latitude: 51.5072,
            longitude: -0.1276,
            radius: 500,
            limit: 5,
            chains: ["starbucks", "costa"],
            categories: ["cafe"]
        )
        XCTAssertEqual(places.first?.chain?.slug, "starbucks")
        XCTAssertEqual(places.first?.distance, 42.5)
        let r = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(r.request.url?.path, "/v1/search/places")
        XCTAssertEqual(r.query["near"], "51.5072,-0.1276")
        XCTAssertEqual(r.query["radius"], "500")
        XCTAssertEqual(r.query["limit"], "5")
        XCTAssertEqual(r.query["chains"], "starbucks,costa")
        XCTAssertEqual(r.query["categories"], "cafe")
    }

    func testElevationQueryAndLimits() async throws {
        let client = try makeClient()
        MockURLProtocol.respond(200, json: #"{ "units": "ft", "elevations": [ { "latitude": 27.9881, "longitude": 86.925, "elevation": 28714.6 }, { "latitude": 0, "longitude": 0, "elevation": null } ] }"#)
        let result = try await client.getElevation(
            [Coordinate(latitude: 27.9881, longitude: 86.925), Coordinate(latitude: 0, longitude: 0)],
            units: .feet
        )
        XCTAssertEqual(result.units, "ft")
        XCTAssertNil(result.elevations[1].elevation)
        let r = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(r.request.url?.path, "/v1/elevation")
        XCTAssertEqual(r.query["locations"], "27.9881,86.925|0,0")
        XCTAssertEqual(r.query["units"], "ft")

        do {
            _ = try await client.getElevation([])
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 0, code: "invalid_request")
        }
        do {
            _ = try await client.getElevation(Array(repeating: Coordinate(latitude: 1, longitude: 1), count: 101))
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 0, code: "invalid_request")
        }
        XCTAssertEqual(MockURLProtocol.requests.count, 1, "invalid calls never reach the network")
    }

    func testTripLifecycle() async throws {
        let client = try makeClient()
        client.setUserId("courier-118")
        let tripJSON = #"{ "trip": { "id": "t-1", "externalId": "order 5521/b", "userId": "courier-118", "mode": "bike", "status": "%@" }, "events": [] }"#
        MockURLProtocol.respond(201, json: tripJSON.replacingOccurrences(of: "%@", with: "started"))
        MockURLProtocol.respond(200, json: tripJSON.replacingOccurrences(of: "%@", with: "completed"))

        let started = try await client.startTrip(TripOptions(
            externalId: "order 5521/b",
            destinationGeofenceTag: "store",
            destinationGeofenceExternalId: "lisbon-chiado",
            mode: .bike,
            approachingThreshold: 5,
            scheduledArrivalAt: Date(timeIntervalSince1970: 1_800_000_000),
            metadata: ["priority": true]
        ))
        XCTAssertEqual(started.trip.tripStatus, .started)
        XCTAssertEqual(client.activeTripId, "t-1")

        let create = MockURLProtocol.requests[0]
        XCTAssertEqual(create.request.httpMethod, "POST")
        XCTAssertEqual(create.request.url?.path, "/v1/trips")
        let body = try XCTUnwrap(create.json)
        XCTAssertEqual(body["externalId"] as? String, "order 5521/b")
        XCTAssertEqual(body["userId"] as? String, "courier-118")
        XCTAssertEqual(body["mode"] as? String, "bike")
        XCTAssertEqual(body["destinationGeofenceTag"] as? String, "store")
        XCTAssertEqual(body["destinationGeofenceExternalId"] as? String, "lisbon-chiado")
        XCTAssertEqual(body["approachingThreshold"] as? Int, 5)
        XCTAssertEqual(body["scheduledArrivalAt"] as? String, "2027-01-15T08:00:00.000Z")
        XCTAssertEqual((body["metadata"] as? [String: Any])?["priority"] as? Bool, true)

        let completed = try await client.completeTrip()
        XCTAssertEqual(completed.trip.tripStatus, .completed)
        XCTAssertNil(client.activeTripId)
        let patch = MockURLProtocol.requests[1]
        XCTAssertEqual(patch.request.httpMethod, "PATCH")
        XCTAssertEqual(patch.request.url?.absoluteString, "https://api.mapsocket.test/v1/trips/t-1")
        XCTAssertEqual(patch.json?["status"] as? String, "completed")
        XCTAssertEqual(patch.json?.count, 1, "only the status is sent")
    }

    func testTripIdIsPathEncodedAndCancel() async throws {
        let client = try makeClient()
        MockURLProtocol.respond(200, json: #"{ "trip": { "id": "t-2", "externalId": "a/b c", "userId": "u", "status": "canceled" } }"#)
        _ = try await client.cancelTrip(tripId: "a/b c")
        let r = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(r.request.url?.absoluteString, "https://api.mapsocket.test/v1/trips/a%2Fb%20c")
        XCTAssertEqual(r.json?["status"] as? String, "canceled")
    }

    func testTripArgumentsCheckedOnDevice() async throws {
        let client = try makeClient()
        do {
            _ = try await client.startTrip(TripOptions(externalId: "x"))
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 0, code: "missing_user_id")
        }
        client.setUserId("u")
        do {
            _ = try await client.startTrip(TripOptions(externalId: "x", destinationGeofenceTag: "store"))
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 0, code: "invalid_request")
        }
        do {
            _ = try await client.completeTrip()
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 0, code: "invalid_request")
        }
        XCTAssertTrue(MockURLProtocol.requests.isEmpty)
    }

    func testTrackResultDecodingToleratesUnknownEventTypes() throws {
        let result = try JSONDecoder().decode(TrackResult.self, from: Data(trackResponseJSON.utf8))
        XCTAssertEqual(result.events.count, 2)
        XCTAssertEqual(result.events[0].type, .enteredGeofence)
        XCTAssertEqual(result.events[0].geofence?.externalId, "lisbon-chiado")
        XCTAssertEqual(result.events[0].location?.latitude, 38.7102)
        XCTAssertEqual(result.events[1].type, .unknown("user.teleported"))
        XCTAssertEqual(result.events[1].type.rawValue, "user.teleported")
        XCTAssertEqual(result.geofences.first?.radius, 50)
        XCTAssertEqual(result.country?.code, "PT")
        XCTAssertNil(result.place)
        XCTAssertEqual(result.user?.geofenceIds ?? [], ["9c1e5a40"])

        let minimal = try JSONDecoder().decode(TrackResult.self, from: Data("{}".utf8))
        XCTAssertTrue(minimal.events.isEmpty)
        XCTAssertNil(minimal.user)
    }

    func testEventTypeRoundTrip() {
        let all: [EventType] = [
            .enteredGeofence, .exitedGeofence, .dwelledInGeofence, .enteredPlace, .exitedPlace,
            .enteredRegionCountry, .exitedRegionCountry, .enteredRegionState, .exitedRegionState,
            .enteredBeacon, .exitedBeacon, .startedTrip, .updatedTrip, .approachingTripDestination,
            .arrivedAtTripDestination, .arrivedAtWrongTripDestination, .approachingTripStop, .arrivedAtTripStop,
            .stoppedTrip,
        ]
        XCTAssertEqual(Set(all.map(\.rawValue)).count, 19)
        for t in all {
            XCTAssertEqual(EventType(rawValue: t.rawValue), t)
            XCTAssertTrue(t.rawValue.hasPrefix("user."))
        }
    }

    func testJSONValueFromFoundation() {
        let value = JSONValue(any: ["a": 1, "b": true, "c": "x", "d": NSNull(), "e": [1.5, "y"]] as [String: Any])
        XCTAssertEqual(value, .object([
            "a": .number(1), "b": .bool(true), "c": .string("x"), "d": .null, "e": .array([.number(1.5), .string("y")]),
        ]))
        XCTAssertNil(JSONValue(any: Date()))
    }

    func testDeviceIdIsCreatedOnceUnderConcurrentFirstUse() {
        for _ in 0..<20 {
            let store = InMemoryStore()
            let ids = NSLock()
            var seen = Set<String>()
            DispatchQueue.concurrentPerform(iterations: 16) { _ in
                let id = MapSocketClient.deviceId(in: store)
                ids.withCriticalSection { _ = seen.insert(id) }
            }
            XCTAssertEqual(seen.count, 1)
            XCTAssertEqual(seen.first, store.string(forKey: StoreKey.deviceId))
        }
    }
}
