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
        XCTAssertEqual(MapSocketVersion.userAgent, "mapsocket-ios/0.2.0")
    }
}

#if canImport(DeviceCheck)
import DeviceCheck

final class AppleAppAttestProviderTests: XCTestCase {
    func testMapsDeviceCheckErrors() {
        XCTAssertEqual(AppleAppAttestProvider.map(DCError(.invalidKey)), .invalidKey)
        XCTAssertEqual(AppleAppAttestProvider.map(DCError(.featureUnsupported)), .unsupported)
        XCTAssertEqual(AppleAppAttestProvider.map(NSError(domain: DCErrorDomain, code: DCError.Code.invalidKey.rawValue)), .invalidKey)
        XCTAssertEqual(AppleAppAttestProvider.map(DCError(.serverUnavailable)), .serverUnavailable, "kept: retry with the same key")
        XCTAssertEqual(
            AppleAppAttestProvider.map(NSError(domain: DCErrorDomain, code: DCError.Code.serverUnavailable.rawValue)),
            .serverUnavailable
        )
        guard case .failed = AppleAppAttestProvider.map(DCError(.invalidInput)) else {
            return XCTFail("invalidInput should be a plain failure (the key is discarded)")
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
        let account = UUID().uuidString
        let store = KeychainAttestationKeyStore(service: "com.mapsocket.sdk.tests", account: account)
        do {
            try store.saveKey(AttestationKey(keyId: "k1", attested: false))
        } catch {
            throw XCTSkip("No Keychain access in this test host (\(error)).")
        }
        guard let loaded = try store.loadKey() else {
            throw XCTSkip("No Keychain access in this test host.")
        }
        XCTAssertEqual(loaded, AttestationKey(keyId: "k1", attested: false))
        // Saving over an existing key changes it in place (the update path).
        try store.saveKey(AttestationKey(keyId: "k1", attested: true))
        XCTAssertEqual(try store.loadKey(), AttestationKey(keyId: "k1", attested: true))
        try store.saveKey(AttestationKey(keyId: "k2", attested: false))
        XCTAssertEqual(try store.loadKey(), AttestationKey(keyId: "k2", attested: false))
        let sameItem = KeychainAttestationKeyStore(service: "com.mapsocket.sdk.tests", account: account)
        XCTAssertEqual(try sameItem.loadKey(), AttestationKey(keyId: "k2", attested: false), "one item, read by another store")
        try store.saveKey(nil)
        XCTAssertNil(try store.loadKey(), "no item is nil, not an error")
    }
}
#endif
