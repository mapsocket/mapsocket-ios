import XCTest
@testable import MapSocket

final class MapSocketFacadeTests: XCTestCase {
    func testInitializeRefusesSecretKeys() {
        XCTAssertThrowsError(try MapSocket.initialize(publishableKey: "sk_live_example")) { error in
            let e = error as? MapSocketError
            XCTAssertEqual(e?.code, "secret_key_not_allowed")
            XCTAssertEqual(e?.message, "Secret keys must never ship in apps; use a publishable key (pk_live_…)")
        }
    }

    func testCallsBeforeInitializeFailClearly() async {
        guard !MapSocket.isInitialized else { return }
        do {
            _ = try await MapSocket.getContext(latitude: 1, longitude: 2)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? MapSocketError)?.code, "not_initialized")
        }
        XCTAssertThrowsError(try MapSocket.startTracking(options: .responsive)) { error in
            XCTAssertEqual((error as? MapSocketError)?.code, "not_initialized")
        }
        XCTAssertFalse(MapSocket.isTracking)
    }

    func testVersion() {
        XCTAssertEqual(MapSocketVersion.userAgent, "mapsocket-ios/0.1.1")
    }
}
