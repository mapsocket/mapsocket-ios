import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The one error type the SDK throws and reports.
///
/// - `status` is the HTTP status, or `0` when the error happened on the device (no network, bad key, no permission…).
/// - `code` is the API's error code (`invalid_request`, `plan_limit`, `rate_limited`, …) or one of the SDK's own codes
///   in ``MapSocketError/Code``.
/// - `retryAfter` is the `Retry-After` value in seconds when the API sent one.
public struct MapSocketError: Error, Equatable, CustomStringConvertible, LocalizedError, Sendable {
    public let status: Int
    public let code: String
    public let message: String
    public let retryAfter: TimeInterval?

    public init(status: Int, code: String, message: String, retryAfter: TimeInterval? = nil) {
        self.status = status
        self.code = code
        self.message = message
        self.retryAfter = retryAfter
    }

    public var description: String {
        var s = "MapSocketError(status: \(status), code: \(code), message: \(message)"
        if let retryAfter = retryAfter {
            s += ", retryAfter: \(retryAfter)"
        }
        return s + ")"
    }

    public var errorDescription: String? { message }

    /// Whether the SDK retries this error automatically: 429 `rate_limited`, 502/503/504 and network errors.
    /// Never any other 4xx (including 429 `monthly_quota_exceeded`).
    public var isRetryable: Bool {
        switch status {
        case 429: return code == Code.rateLimited
        case 502, 503, 504: return true
        case 0: return code == Code.networkError
        default: return false
        }
    }

    /// Error codes. API codes come from the response body; the SDK's own codes always have `status == 0`.
    public enum Code {
        // From the API.
        public static let invalidRequest = "invalid_request"
        public static let invalidKey = "invalid_key"
        public static let planLimit = "plan_limit"
        public static let secretKeyRequired = "secret_key_required"
        public static let originNotAllowed = "origin_not_allowed"
        public static let notFound = "not_found"
        public static let rateLimited = "rate_limited"
        public static let monthlyQuotaExceeded = "monthly_quota_exceeded"
        public static let serverError = "server_error"
        public static let forbidden = "forbidden"
        public static let httpError = "http_error"
        /// A body field the API rejected (e.g. an unknown `timeZone`).
        public static let invalidInput = "invalid_input"
        /// Device attestation: App Attest is off for the project.
        public static let attestationOff = "attestation_off"
        /// Device attestation: the project has no Team ID / bundle ID set for App Attest.
        public static let attestationNotConfigured = "attestation_not_configured"
        /// Device attestation: the challenge nonce is unknown, used or expired.
        public static let invalidNonce = "invalid_nonce"
        /// Device attestation: the attestation or assertion didn't verify.
        public static let invalidAttestation = "invalid_attestation"
        /// Device attestation: the server doesn't know this App Attest key.
        public static let attestationKeyUnknown = "attestation_key_unknown"

        // From the SDK (status 0).
        /// The request never got an HTTP response (offline, DNS, timeout, connection reset).
        public static let networkError = "network_error"
        /// The API answered with something that isn't the JSON the SDK expects.
        public static let invalidResponse = "invalid_response"
        /// `MapSocket.initialize` was given a secret (`sk_`) key.
        public static let secretKeyNotAllowed = "secret_key_not_allowed"
        /// A call was made before `MapSocket.initialize`.
        public static let notInitialized = "not_initialized"
        /// Tracking needs a user id: call `MapSocket.setUserId` first.
        public static let missingUserId = "missing_user_id"
        /// The app doesn't hold the location permission the call needs.
        public static let permissionDenied = "permission_denied"
        /// The device couldn't produce a location fix.
        public static let locationUnavailable = "location_unavailable"
        /// The fix was too old (over 2 min) or too inaccurate (over 1,000 m) to send.
        public static let locationSkipped = "location_skipped"
        /// The request was cancelled.
        public static let cancelled = "cancelled"
        // `invalidRequest` and `invalidKey` are also used for arguments / keys rejected on the device (status 0).
    }

    static let secretKeyMessage = "Secret keys must never ship in apps; use a publishable key (pk_live_…)"

    /// Wraps any error as a `MapSocketError` (non-SDK errors become `network_error`).
    public static func from(_ error: Error) -> MapSocketError {
        if let e = error as? MapSocketError {
            return e
        }
        if error is CancellationError {
            return MapSocketError(status: 0, code: Code.cancelled, message: "The request was cancelled.")
        }
        if let urlError = error as? URLError {
            return fromTransport(urlError)
        }
        return MapSocketError(status: 0, code: Code.networkError, message: String(describing: error))
    }

    /// Maps a transport-level failure (no HTTP response) to `network_error` (or `cancelled`).
    static func fromTransport(_ error: Error) -> MapSocketError {
        if let urlError = error as? URLError {
            if urlError.code == .cancelled {
                return MapSocketError(status: 0, code: Code.cancelled, message: "The request was cancelled.")
            }
            if urlError.code == .timedOut {
                return MapSocketError(status: 0, code: Code.networkError, message: "The request timed out.")
            }
            return MapSocketError(status: 0, code: Code.networkError, message: urlError.localizedDescription)
        }
        return MapSocketError(status: 0, code: Code.networkError, message: error.localizedDescription)
    }

    /// Maps a non-2xx response: the API's `{ "error": { "code", "message" } }` when present, else a code from the status.
    static func fromResponse(status: Int, data: Data?, retryAfterHeader: String?, now: Date = Date()) -> MapSocketError {
        var code: String?
        var message: String?
        if let data = data, !data.isEmpty,
           let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) {
            code = envelope.error.code
            message = envelope.error.message
        }
        let finalCode = (code?.isEmpty == false) ? code! : defaultCode(for: status)
        var finalMessage = message ?? ""
        if finalMessage.isEmpty {
            if let data = data, let text = String(data: data, encoding: .utf8), !text.isEmpty, text.count <= 500 {
                finalMessage = text
            } else {
                finalMessage = "HTTP \(status)"
            }
        }
        return MapSocketError(
            status: status,
            code: finalCode,
            message: finalMessage,
            retryAfter: parseRetryAfter(retryAfterHeader, now: now)
        )
    }

    static func defaultCode(for status: Int) -> String {
        switch status {
        case 400, 422: return Code.invalidRequest
        case 401: return Code.invalidKey
        case 402: return Code.planLimit
        case 403: return Code.forbidden
        case 404: return Code.notFound
        case 429: return Code.rateLimited
        case 500...599: return Code.serverError
        default: return Code.httpError
        }
    }

    /// `Retry-After` is either delay-seconds or an HTTP-date.
    static func parseRetryAfter(_ header: String?, now: Date = Date()) -> TimeInterval? {
        guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let seconds = Double(raw), seconds.isFinite {
            return max(0, seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: raw) {
            return max(0, date.timeIntervalSince(now))
        }
        return nil
    }

    private struct ErrorEnvelope: Decodable {
        struct Body: Decodable {
            let code: String?
            let message: String?
        }
        let error: Body
    }
}
