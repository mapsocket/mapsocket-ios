import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import MapSocketCore

/// Elevation profiles, geofence search and checks, and trips with stops.
final class GeofenceChecksAndTripStopsTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    // MARK: Elevation profile

    func testElevationProfileFromCoordinatesSendsALineString() async throws {
        let client = try makeClient()
        MockURLProtocol.respond(200, json: """
        { "units": "ft", "length": 1520.4, "minElevation": 12.5, "maxElevation": 340.2, "ascent": 330.1, "descent": 2.5,
          "elevations": [
            { "latitude": 38.7102, "longitude": -9.1404, "distance": 0, "elevation": 12.5 },
            { "latitude": 38.72, "longitude": -9.15, "distance": 1520.4, "elevation": null }
          ] }
        """)
        let profile = try await client.getElevationProfile(
            [Coordinate(latitude: 38.7102, longitude: -9.1404), Coordinate(latitude: 38.72, longitude: -9.15)],
            sampling: .samples(20),
            units: .feet
        )
        XCTAssertEqual(profile.units, "ft")
        XCTAssertEqual(profile.length, 1520.4)
        XCTAssertEqual(profile.ascent, 330.1)
        XCTAssertEqual(profile.elevations.count, 2)
        XCTAssertEqual(profile.elevations[1].distance, 1520.4)
        XCTAssertNil(profile.elevations[1].elevation)

        let r = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(r.request.httpMethod, "POST")
        XCTAssertEqual(r.request.url?.absoluteString, "https://api.mapsocket.test/v1/elevation/profile")
        XCTAssertEqual(r.request.value(forHTTPHeaderField: "Authorization"), "pk_live_example")
        let body = try XCTUnwrap(r.json)
        let line = try XCTUnwrap(body["line"] as? [String: Any])
        XCTAssertEqual(line["type"] as? String, "LineString")
        let coords = try XCTUnwrap(line["coordinates"] as? [[Double]])
        XCTAssertEqual(coords, [[-9.1404, 38.7102], [-9.15, 38.72]], "GeoJSON order: longitude, latitude")
        XCTAssertEqual(body["samples"] as? Int, 20)
        XCTAssertEqual(body["units"] as? String, "ft")
        XCTAssertNil(body["polyline"])
        XCTAssertNil(body["spacing"])
        XCTAssertNil(body["precision"])
    }

    func testElevationProfileFromPolylineWithSpacing() async throws {
        let client = try makeClient()
        MockURLProtocol.respond(200, json: #"{ "units": "m", "length": 0, "minElevation": null, "maxElevation": null, "ascent": null, "descent": null, "elevations": [] }"#)
        let profile = try await client.getElevationProfile(polyline: "_p~iF~ps|U_ulLnnqC", precision: 6, sampling: .spacing(250))
        XCTAssertNil(profile.minElevation)
        XCTAssertTrue(profile.elevations.isEmpty)
        let body = try XCTUnwrap(MockURLProtocol.requests.first?.json)
        XCTAssertEqual(body["polyline"] as? String, "_p~iF~ps|U_ulLnnqC")
        XCTAssertEqual(body["precision"] as? Int, 6)
        XCTAssertEqual(body["spacing"] as? Double, 250)
        XCTAssertEqual(body["units"] as? String, "m")
        XCTAssertNil(body["line"])
        XCTAssertNil(body["samples"])
    }

    func testElevationProfileDecodesASparseResponse() throws {
        let profile = try JSONDecoder().decode(ElevationProfile.self, from: Data("{}".utf8))
        XCTAssertEqual(profile.units, "m")
        XCTAssertTrue(profile.elevations.isEmpty)
        XCTAssertNil(profile.length)
    }

    func testElevationProfileArgumentsCheckedOnDevice() async throws {
        let client = try makeClient()
        let one = [Coordinate(latitude: 1, longitude: 1)]
        let two = one + [Coordinate(latitude: 2, longitude: 2)]
        let attempts: [() async throws -> ElevationProfile] = [
            { try await client.getElevationProfile(one) },
            { try await client.getElevationProfile(Array(repeating: one[0], count: 1001)) },
            { try await client.getElevationProfile([Coordinate(latitude: 91, longitude: 0), one[0]]) },
            { try await client.getElevationProfile(two, sampling: .samples(1)) },
            { try await client.getElevationProfile(two, sampling: .samples(101)) },
            { try await client.getElevationProfile(two, sampling: .spacing(0.5)) },
            { try await client.getElevationProfile(two, sampling: .spacing(.nan)) },
            { try await client.getElevationProfile(polyline: "") },
            { try await client.getElevationProfile(polyline: String(repeating: "a", count: 20_001)) },
            { try await client.getElevationProfile(polyline: "_p~iF~ps|U", precision: 7) },
        ]
        for (i, attempt) in attempts.enumerated() {
            do {
                _ = try await attempt()
                XCTFail("attempt \(i): expected an error")
            } catch {
                assertMapSocketError(error, status: 0, code: "invalid_request")
            }
        }
        XCTAssertTrue(MockURLProtocol.requests.isEmpty, "invalid calls never reach the network")
    }

    func testElevationProfileRetriesLikeOtherCalls() async throws {
        let sleeper = SleepRecorder()
        let client = try makeClient(sleeper: sleeper)
        MockURLProtocol.respond(503, json: #"{ "error": { "code": "unavailable", "message": "busy" } }"#)
        MockURLProtocol.respond(200, json: #"{ "units": "m", "elevations": [] }"#)
        _ = try await client.getElevationProfile(polyline: "_p~iF~ps|U_ulLnnqC")
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
        XCTAssertEqual(sleeper.delays.count, 1)
    }

    // MARK: Geofence search

    func testSearchGeofencesQueryAndDistance() async throws {
        let client = try makeClient()
        MockURLProtocol.respond(200, json: """
        { "geofences": [
            { "id": "g1", "type": "circle", "tag": "store", "externalId": "lisbon-chiado", "externalProjectId": "acme",
              "externalTaskId": "t-9", "radius": 50, "distance": 0 },
            { "id": "g2", "type": "polygon", "tag": "zone", "externalId": "baixa", "distance": 412 }
        ] }
        """)
        let geofences = try await client.searchGeofences(
            latitude: 38.7102,
            longitude: -9.1404,
            radius: 2500,
            tags: ["store", "zone"],
            limit: 20
        )
        XCTAssertEqual(geofences.map(\.id), ["g1", "g2"])
        XCTAssertEqual(geofences[0].distance, 0)
        XCTAssertEqual(geofences[0].externalProjectId, "acme")
        XCTAssertEqual(geofences[0].externalTaskId, "t-9")
        XCTAssertEqual(geofences[1].distance, 412)
        XCTAssertNil(geofences[1].externalTaskId)

        let r = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(r.request.httpMethod, "GET")
        XCTAssertEqual(r.request.url?.path, "/v1/search/geofences")
        XCTAssertEqual(r.query["near"], "38.7102,-9.1404")
        XCTAssertEqual(r.query["radius"], "2500")
        XCTAssertEqual(r.query["tags"], "store,zone")
        XCTAssertEqual(r.query["limit"], "20")
    }

    func testSearchGeofencesSendsOnlyWhatIsGiven() async throws {
        let client = try makeClient()
        MockURLProtocol.respond(200, json: #"{ "geofences": [] }"#)
        let geofences = try await client.searchGeofences(latitude: 1, longitude: 2, tags: [])
        XCTAssertTrue(geofences.isEmpty)
        let r = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(r.query, ["near": "1,2"])

        do {
            _ = try await client.searchGeofences(latitude: 100, longitude: 0)
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 0, code: "invalid_request")
        }
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
    }

    // MARK: Geofence checks

    func testCheckGeofencesBodyAndResults() async throws {
        let client = try makeClient()
        MockURLProtocol.respond(200, json: """
        { "results": [
            { "id": "a-1", "latitude": 38.7102, "longitude": -9.1404, "inside": true,
              "geofences": [ { "id": "g1", "tag": "store", "externalId": "lisbon-chiado", "description": "Chiado store" } ] },
            { "id": null, "latitude": 0, "longitude": 0, "inside": false, "geofences": [] }
        ] }
        """)
        let results = try await client.checkGeofences(
            [CheckPoint(id: "a-1", latitude: 38.7102, longitude: -9.1404), CheckPoint(latitude: 0, longitude: 0)],
            tag: "store"
        )
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].id, "a-1")
        XCTAssertTrue(results[0].inside)
        XCTAssertEqual(results[0].geofences.first?.externalId, "lisbon-chiado")
        XCTAssertEqual(results[0].geofences.first?.description, "Chiado store")
        XCTAssertNil(results[1].id)
        XCTAssertFalse(results[1].inside)

        let r = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(r.request.httpMethod, "POST")
        XCTAssertEqual(r.request.url?.absoluteString, "https://api.mapsocket.test/v1/geofences/check")
        let body = try XCTUnwrap(r.json)
        XCTAssertEqual(body["tag"] as? String, "store")
        let points = try XCTUnwrap(body["points"] as? [[String: Any]])
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points[0]["id"] as? String, "a-1")
        XCTAssertEqual(points[0]["latitude"] as? Double, 38.7102)
        XCTAssertEqual(points[0]["longitude"] as? Double, -9.1404)
        XCTAssertNil(points[1]["id"], "a point without an id sends none")
    }

    func testCheckGeofencesWithoutTagAndArgumentChecks() async throws {
        let client = try makeClient()
        MockURLProtocol.respond(200, json: #"{ "results": [ { "latitude": 1, "longitude": 2, "geofences": [ { "id": "g" } ] } ] }"#)
        let results = try await client.checkGeofences([CheckPoint(latitude: 1, longitude: 2)])
        XCTAssertTrue(results[0].inside, "inside falls back to having geofences when the API leaves it out")
        XCTAssertNil(MockURLProtocol.requests.first?.json?["tag"])

        let bad: [[CheckPoint]] = [
            [],
            Array(repeating: CheckPoint(latitude: 1, longitude: 1), count: 1001),
            [CheckPoint(latitude: 1, longitude: 181)],
            [CheckPoint(id: String(repeating: "x", count: 129), latitude: 1, longitude: 1)],
        ]
        for points in bad {
            do {
                _ = try await client.checkGeofences(points)
                XCTFail("expected an error for \(points.count) points")
            } catch {
                assertMapSocketError(error, status: 0, code: "invalid_request")
            }
        }
        XCTAssertEqual(MockURLProtocol.requests.count, 1, "invalid calls never reach the network")
    }

    func testCheckOneGeofencePathAndResult() async throws {
        let client = try makeClient()
        MockURLProtocol.respond(200, json: """
        { "inside": false, "distance": 182.4,
          "geofence": { "id": "g1", "tag": "store", "externalId": "a/b c", "externalProjectId": "acme", "externalTaskId": "t-9",
                        "description": null } }
        """)
        let result = try await client.checkGeofence(tag: "store", externalId: "a/b c", latitude: 38.7102, longitude: -9.1404)
        XCTAssertFalse(result.inside)
        XCTAssertEqual(result.distance, 182.4)
        XCTAssertEqual(result.geofence?.externalId, "a/b c")
        XCTAssertEqual(result.geofence?.externalProjectId, "acme")
        XCTAssertEqual(result.geofence?.externalTaskId, "t-9")
        XCTAssertNil(result.geofence?.description)

        let r = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(r.request.httpMethod, "GET")
        XCTAssertEqual(
            r.request.url?.absoluteString,
            "https://api.mapsocket.test/v1/geofences/store/a%2Fb%20c/check?coordinates=38.7102,-9.1404"
        )
    }

    func testCheckOneGeofenceNotFoundIsNotRetried() async throws {
        let sleeper = SleepRecorder()
        let client = try makeClient(sleeper: sleeper)
        MockURLProtocol.respond(404, json: #"{ "error": { "code": "not_found", "message": "Geofence not found" } }"#)
        do {
            _ = try await client.checkGeofence(tag: "store", externalId: "nope", latitude: 1, longitude: 2)
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 404, code: "not_found")
        }
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
        XCTAssertTrue(sleeper.delays.isEmpty)

        do {
            _ = try await client.checkGeofence(tag: "", externalId: "x", latitude: 1, longitude: 2)
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 0, code: "invalid_request")
        }
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
    }

    // MARK: Trips with stops

    static let stopsTripJSON = """
    {
      "id": "t-1", "externalId": "route-12", "userId": "courier-118", "status": "started", "mode": "car",
      "externalProjectId": "acme", "externalTaskId": "task-77",
      "destinationGeofenceTag": null, "destinationGeofenceExternalId": null,
      "eta": { "duration": 18.5, "distance": 9100, "source": "routing" },
      "stops": [
        { "index": 0, "externalId": "pickup", "geofenceTag": "store", "geofenceExternalId": "lisbon-chiado",
          "location": { "type": "Point", "coordinates": [-9.1404, 38.7102] }, "radius": null, "status": "arrived",
          "approachingAt": "2026-12-27T10:00:00.000Z", "arrivedAt": "2026-12-27T10:05:00.000Z", "skippedAt": null, "eta": null },
        { "index": 1, "externalId": null, "geofenceTag": null, "geofenceExternalId": null,
          "location": { "type": "Point", "coordinates": [-9.15, 38.72] }, "radius": 100, "status": "approaching",
          "approachingAt": "2026-12-27T10:12:00.000Z", "arrivedAt": null, "skippedAt": null,
          "eta": { "duration": 4.2, "distance": 1800, "source": "estimate" } },
        { "index": 2, "externalId": "dropoff", "geofenceTag": null, "geofenceExternalId": null,
          "location": { "type": "Point", "coordinates": [-9.2, 38.75] }, "radius": 250, "status": "teleported",
          "approachingAt": null, "arrivedAt": null, "skippedAt": null, "eta": null }
      ],
      "currentStopIndex": 1
    }
    """

    func testTripDecodesStopsAndExternalIds() throws {
        let trip = try JSONDecoder().decode(Trip.self, from: Data(Self.stopsTripJSON.utf8))
        XCTAssertEqual(trip.externalProjectId, "acme")
        XCTAssertEqual(trip.externalTaskId, "task-77")
        XCTAssertEqual(trip.currentStopIndex, 1)
        let stops = try XCTUnwrap(trip.stops)
        XCTAssertEqual(stops.count, 3)
        XCTAssertEqual(stops[0].stopStatus, .arrived)
        XCTAssertEqual(stops[0].geofenceTag, "store")
        XCTAssertNil(stops[0].radius)
        XCTAssertEqual(stops[0].location?.latitude, 38.7102)
        XCTAssertEqual(stops[1].stopStatus, .approaching)
        XCTAssertEqual(stops[1].radius, 100)
        XCTAssertEqual(stops[1].eta?.duration, 4.2)
        XCTAssertEqual(stops[1].eta?.source, "estimate")
        XCTAssertNil(stops[1].externalId)
        XCTAssertEqual(stops[2].status, "teleported", "an unknown stop status still decodes")
        XCTAssertNil(stops[2].stopStatus)
        XCTAssertEqual(trip.currentStop?.index, 1)
    }

    func testSingleDestinationTripFromAnOlderAPIStillDecodes() throws {
        let trip = try JSONDecoder().decode(
            Trip.self,
            from: Data(#"{ "id": "t-2", "externalId": "order-1", "userId": "u", "status": "started" }"#.utf8)
        )
        XCTAssertNil(trip.stops)
        XCTAssertNil(trip.currentStopIndex)
        XCTAssertNil(trip.currentStop)
        XCTAssertNil(trip.externalProjectId)
        XCTAssertNil(trip.externalTaskId)

        let done = try JSONDecoder().decode(
            Trip.self,
            from: Data(#"{ "id": "t-3", "externalId": "r", "userId": "u", "status": "arrived", "stops": [], "currentStopIndex": null }"#.utf8)
        )
        XCTAssertEqual(done.stops, [])
        XCTAssertNil(done.currentStop)
    }

    func testTrackResultCarriesTheUsersTrip() throws {
        let json = """
        { "user": { "userId": "courier-118", "trip": \(Self.stopsTripJSON) },
          "events": [
            { "id": "e1", "type": "user.arrived_at_trip_stop", "userId": "courier-118",
              "trip": { "id": "t-1", "currentStopIndex": 1, "stopCount": 3 },
              "data": { "stopIndex": 0, "stopCount": 3, "stop": { "index": 0, "externalId": "pickup", "status": "arrived",
                        "location": { "type": "Point", "coordinates": [-9.1404, 38.7102] } } } },
            { "id": "e2", "type": "user.approaching_trip_stop", "userId": "courier-118",
              "data": { "stopIndex": 1, "stopCount": 3, "stop": { "index": 1, "status": "approaching" } } },
            { "id": "e3", "type": "user.updated_trip", "userId": "courier-118", "data": null }
          ] }
        """
        let result = try JSONDecoder().decode(TrackResult.self, from: Data(json.utf8))
        let trip = try XCTUnwrap(result.user?.trip)
        XCTAssertEqual(trip.id, "t-1")
        XCTAssertEqual(trip.stops?.count, 3)
        XCTAssertEqual(trip.currentStop?.stopStatus, .approaching)

        XCTAssertEqual(result.events[0].type, .arrivedAtTripStop)
        let arrived = try XCTUnwrap(result.events[0].tripStop)
        XCTAssertEqual(arrived.stopIndex, 0)
        XCTAssertEqual(arrived.stopCount, 3)
        XCTAssertEqual(arrived.stop.externalId, "pickup")
        XCTAssertEqual(arrived.stop.stopStatus, .arrived)
        XCTAssertEqual(result.events[1].type, .approachingTripStop)
        XCTAssertEqual(result.events[1].tripStop?.stop.index, 1)
        XCTAssertNil(result.events[2].tripStop)
        XCTAssertNil(result.events[2].data, "a null data decodes as nil")

        let noTrip = try JSONDecoder().decode(TrackResult.self, from: Data(#"{ "user": { "userId": "u", "trip": null } }"#.utf8))
        XCTAssertNil(noTrip.user?.trip)
        let older = try JSONDecoder().decode(TrackResult.self, from: Data(#"{ "user": { "userId": "u" } }"#.utf8))
        XCTAssertNil(older.user?.trip)
    }

    func testStartTripNeverSendsStopsOrExternalIds() async throws {
        let client = try makeClient()
        client.setUserId("courier-118")
        MockURLProtocol.respond(201, json: #"{ "trip": \#(Self.stopsTripJSON), "events": [] }"#)
        let result = try await client.startTrip(TripOptions(externalId: "route-12"))
        XCTAssertEqual(result.trip.stops?.count, 3, "a trip your backend created with stops decodes")
        let body = try XCTUnwrap(MockURLProtocol.requests.first?.json)
        XCTAssertNil(body["stops"])
        XCTAssertNil(body["externalProjectId"])
        XCTAssertNil(body["externalTaskId"])
    }

    func testRestartingATripWithStopsNeedsASecretKey() async throws {
        let client = try makeClient()
        client.setUserId("courier-118")
        MockURLProtocol.respond(403, json: #"{ "error": { "code": "secret_key_required", "message": "Trip \"route-12\" has stops: only a secret key can restart it." } }"#)
        do {
            _ = try await client.startTrip(TripOptions(externalId: "route-12"))
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 403, code: "secret_key_required")
        }
        XCTAssertEqual(MockURLProtocol.requests.count, 1, "a 403 isn't retried")
        XCTAssertNil(client.activeTripId)
    }
}
