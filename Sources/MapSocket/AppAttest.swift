import Foundation
#if canImport(MapSocketCore)
import MapSocketCore
#endif

#if canImport(DeviceCheck)
import DeviceCheck

/// `DCAppAttestService` as an `AppAttestProvider`. Unsupported (so skipped silently) in the Simulator, on a Mac
/// (Mac Catalyst, or an iPad app running on a Mac) and on devices where `isSupported` is false.
///
/// The app needs the App Attest capability (entitlement `com.apple.developer.devicecheck.appattest-environment`),
/// and the project's Team ID and bundle ID set in the MapSocket dashboard.
@available(iOS 14.0, macOS 11.0, *)
public final class AppleAppAttestProvider: AppAttestProvider {
    private let service: DCAppAttestService

    public init(service: DCAppAttestService = .shared) {
        self.service = service
    }

    public var isSupported: Bool {
        #if targetEnvironment(simulator) || targetEnvironment(macCatalyst) || !os(iOS)
        return false
        #else
        if ProcessInfo.processInfo.isiOSAppOnMac { return false }
        return service.isSupported
        #endif
    }

    public func generateKey() async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            service.generateKey { keyId, error in
                if let keyId = keyId, error == nil {
                    continuation.resume(returning: keyId)
                } else {
                    continuation.resume(throwing: Self.map(error))
                }
            }
        }
    }

    public func attestKey(_ keyId: String, clientDataHash: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            service.attestKey(keyId, clientDataHash: clientDataHash) { data, error in
                if let data = data, error == nil {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: Self.map(error))
                }
            }
        }
    }

    public func generateAssertion(_ keyId: String, clientDataHash: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            service.generateAssertion(keyId, clientDataHash: clientDataHash) { data, error in
                if let data = data, error == nil {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: Self.map(error))
                }
            }
        }
    }

    static func map(_ error: Error?) -> AppAttestError {
        guard let error = error else { return .failed("No result and no error from App Attest.") }
        if let dc = error as? DCError {
            switch dc.code {
            case .invalidKey: return .invalidKey
            case .featureUnsupported: return .unsupported
            case .serverUnavailable: return .serverUnavailable
            default: return .failed("DCError \(dc.code.rawValue): \(dc.localizedDescription)")
            }
        }
        let ns = error as NSError
        if ns.domain == DCErrorDomain {
            switch ns.code {
            case DCError.Code.invalidKey.rawValue: return .invalidKey
            case DCError.Code.featureUnsupported.rawValue: return .unsupported
            case DCError.Code.serverUnavailable.rawValue: return .serverUnavailable
            default: break
            }
        }
        return .failed("\(ns.domain) \(ns.code): \(ns.localizedDescription)")
    }
}
#endif

#if canImport(Security)
import Security

/// Keeps the App Attest key id in the Keychain: this device only, never synced or backed up to another device, and
/// readable after the first unlock (background relaunches for location events can happen while the device is locked).
public final class KeychainAttestationKeyStore: AttestationKeyStore {
    private let service: String
    private let account: String

    public init(service: String = "com.mapsocket.sdk", account: String = "appAttestKey") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
    }

    /// Nil only when there is no item (`errSecItemNotFound`) or it can't be decoded. Any other status (for example
    /// `errSecInteractionNotAllowed` before the first unlock) throws `AttestationKeyStoreError.unavailable`.
    public func loadKey() throws -> AttestationKey? {
        var query = baseQuery
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { return nil }
            return try? JSONDecoder().decode(AttestationKey.self, from: data)
        case errSecItemNotFound:
            return nil
        default:
            throw AttestationKeyStoreError.unavailable(status)
        }
    }

    /// Changes the existing item in place (`SecItemUpdate`) and adds one only when there is none, so a failed write
    /// never leaves the install without the key it had. Nil deletes it.
    public func saveKey(_ key: AttestationKey?) throws {
        guard let key = key else {
            let deleted = SecItemDelete(baseQuery as CFDictionary)
            guard deleted == errSecSuccess || deleted == errSecItemNotFound else {
                throw AttestationKeyStoreError.unavailable(deleted)
            }
            return
        }
        guard let data = try? JSONEncoder().encode(key) else { return }
        let changes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updated = SecItemUpdate(baseQuery as CFDictionary, changes as CFDictionary)
        switch updated {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var attributes = baseQuery
            attributes.merge(changes) { _, new in new }
            let added = SecItemAdd(attributes as CFDictionary, nil)
            guard added == errSecSuccess else { throw AttestationKeyStoreError.unavailable(added) }
        default:
            throw AttestationKeyStoreError.unavailable(updated)
        }
    }
}
#endif
