import Foundation
import XCTest
@testable import MapSocketCore

/// Runs against the real API only when MAPSOCKET_LIVE_PK is set (a publishable key for a test project
/// that has a 150 m circle geofence tagged "sdk-test" at 38.7101, -9.1405). Skipped otherwise.
final class LiveAPITests: XCTestCase {
    func testTrackContextElevationPlacesTrips() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let pk = env["MAPSOCKET_LIVE_PK"], !pk.isEmpty else {
            throw XCTSkip("MAPSOCKET_LIVE_PK not set")
        }
        let base = URL(string: env["MAPSOCKET_BASE_URL"] ?? "https://api.mapsocket.com")!
        let provider = FakeLocationProvider()
        let client = try MapSocketClient(
            publishableKey: pk,
            options: MapSocketOptions(baseUrl: base, logLevel: .none),
            locationProvider: provider,
            store: InMemoryStore(),
            queueStorage: InMemoryQueueStorage(),
            urlSession: nil,
            deviceInfo: testDevice,
            broadcaster: EventBroadcaster(callbackQueue: DispatchQueue(label: "live.callbacks")),
            retryPolicy: .default,
            sleeper: { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
            now: { Date() }
        )
        let user = "sdk-ios-\(Int(Date().timeIntervalSince1970))"
        client.setUserId(user)

        provider.nextFix = .success(LocationFix(latitude: 38.7300, longitude: -9.1405, accuracy: 10, timestamp: Date(), speed: nil, isSimulated: false))
        _ = try await client.trackOnce()
        provider.nextFix = .success(LocationFix(latitude: 38.7102, longitude: -9.1404, accuracy: 10, timestamp: Date(), speed: nil, isSimulated: false))
        let inside = try await client.trackOnce()
        XCTAssertTrue(inside.events.contains { $0.type == .enteredGeofence }, "expected an entry event, got \(inside.events.map(\.type))")

        let context = try await client.getContext(latitude: 38.7102, longitude: -9.1404)
        XCTAssertFalse(context.geofences.isEmpty)
        let elevation = try await client.getElevation([Coordinate(latitude: 27.9881, longitude: 86.925)])
        XCTAssertGreaterThan(elevation.elevations.first?.elevation ?? 0, 8000)
        _ = try await client.searchPlaces(latitude: 38.7102, longitude: -9.1404, radius: 1000, limit: 3)

        _ = try await client.startTrip(TripOptions(externalId: "trip-\(user)", destinationGeofenceTag: "sdk-test", destinationGeofenceExternalId: "ios"))
        _ = try await client.completeTrip()
    }
}
