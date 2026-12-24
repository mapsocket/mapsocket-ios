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
        XCTAssertEqual(MapSocketVersion.userAgent, "mapsocket-ios/0.1.2")
    }
}

#if canImport(DeviceCheck)
import DeviceCheck

final class AppleAppAttestProviderTests: XCTestCase {
    func testMapsDeviceCheckErrors() {
        XCTAssertEqual(AppleAppAttestProvider.map(DCError(.invalidKey)), .invalidKey)
        XCTAssertEqual(AppleAppAttestProvider.map(DCError(.featureUnsupported)), .unsupported)
        XCTAssertEqual(AppleAppAttestProvider.map(NSError(domain: DCErrorDomain, code: DCError.Code.invalidKey.rawValue)), .invalidKey)
        guard case .failed = AppleAppAttestProvider.map(DCError(.serverUnavailable)) else {
            return XCTFail("serverUnavailable should be a plain failure")
        }
        guard case .failed = AppleAppAttestProvider.map(nil) else {
            return XCTFail("no error and no result should be a plain failure")
        }
    }

    func testUnsupportedInTheSimulatorAndOnMac() {
        #if targetEnvironment(simulator) || !os(iOS)
        XCTAssertFalse(AppleAppAttestProvider().isSupported)
        #endif
    }
}
#endif

#if os(iOS) && canImport(Security)
final class KeychainAttestationKeyStoreTests: XCTestCase {
    func testRoundTrip() throws {
        let store = KeychainAttestationKeyStore(service: "com.mapsocket.sdk.tests", account: UUID().uuidString)
        store.saveKey(AttestationKey(keyId: "k1", attested: false))
        guard let loaded = store.loadKey() else {
            throw XCTSkip("No Keychain access in this test host.")
        }
        XCTAssertEqual(loaded, AttestationKey(keyId: "k1", attested: false))
        store.saveKey(AttestationKey(keyId: "k1", attested: true))
        XCTAssertEqual(store.loadKey(), AttestationKey(keyId: "k1", attested: true))
        store.saveKey(nil)
        XCTAssertNil(store.loadKey())
    }
}
#endif
