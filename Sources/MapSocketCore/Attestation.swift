import Foundation

// MARK: - Platform seams

/// Apple's App Attest (`DCAppAttestService`), behind a protocol so the flow can be tested with a fake. The SDK's
/// `AppleAppAttestProvider` (iOS) is the real one.
public protocol AppAttestProvider: AnyObject {
    /// `DCAppAttestService.isSupported`, and false in the Simulator and on a Mac.
    var isSupported: Bool { get }
    /// A new key; returns its key id (base64).
    func generateKey() async throws -> String
    /// The attestation object (CBOR) for `keyId`, binding `clientDataHash`.
    func attestKey(_ keyId: String, clientDataHash: Data) async throws -> Data
    /// An assertion (CBOR) signed by `keyId` over `clientDataHash`.
    func generateAssertion(_ keyId: String, clientDataHash: Data) async throws -> Data
}

/// Errors an `AppAttestProvider` throws, mapped from `DCError`.
public enum AppAttestError: Error, Equatable, Sendable {
    /// `DCError.invalidKey`: the key is gone or unusable (e.g. after a reinstall or restore). Generate a new one.
    case invalidKey
    /// `DCError.featureUnsupported`.
    case unsupported
    /// `DCError.serverUnavailable`: Apple couldn't be reached. Try again later with the same key.
    case serverUnavailable
    /// Anything else (`unknownSystemFailure`, `invalidInput`, …). Apple's guidance: discard the key and start again
    /// with a new one.
    case failed(String)
}

/// The install's App Attest key id, and whether MapSocket has received its attestation.
public struct AttestationKey: Codable, Equatable, Sendable {
    public var keyId: String
    /// True once `POST /v1/fraud/attest` accepted the attestation object; later runs send assertions.
    public var attested: Bool

    public init(keyId: String, attested: Bool) {
        self.keyId = keyId
        self.attested = attested
    }
}

/// Where the App Attest key id lives. The Keychain (this device only, not synced) in apps.
public protocol AttestationKeyStore: AnyObject {
    /// Nil when there is no key. Throws when the store can't be read right now (a Keychain that is locked, say), so
    /// "can't read it" is never mistaken for "there is none".
    func loadKey() throws -> AttestationKey?
    /// Nil deletes it. Throws when it couldn't be saved.
    func saveKey(_ key: AttestationKey?) throws
}

/// Thrown by an `AttestationKeyStore` that can't be read or written right now.
public enum AttestationKeyStoreError: Error, Equatable, Sendable {
    /// The Keychain's `OSStatus` (for example `errSecInteractionNotAllowed` before the first unlock after a reboot).
    case unavailable(Int32)
}

/// In-memory key store, for tests and previews.
public final class InMemoryAttestationKeyStore: AttestationKeyStore {
    private let lock = NSLock()
    private var key: AttestationKey?

    public init(key: AttestationKey? = nil) {
        self.key = key
    }

    public func loadKey() -> AttestationKey? { lock.withCriticalSection { key } }
    public func saveKey(_ key: AttestationKey?) { lock.withCriticalSection { self.key = key } }
}

// MARK: - Wire format

struct AttestationChallengeBody: Encodable, Equatable {
    var platform = "ios"
    let userId: String
    let deviceId: String
}

struct AttestationChallenge: Decodable, Equatable {
    let nonce: String
    let expiresAt: String?
}

/// `attestation` the first time for a key, `assertion` afterwards; the other is left out.
struct AttestationBody: Encodable, Equatable {
    var platform = "ios"
    let userId: String
    let deviceId: String
    let nonce: String
    let keyId: String
    let attestation: String?
    let assertion: String?
}

struct AttestationResult: Decodable, Equatable {
    let verdict: AttestationVerdict
    let expiresAt: String?
}

// MARK: - Scheduling

/// When device attestation runs again.
public enum AttestationTiming {
    /// First wait after an `unknown` verdict or an error; doubles each time.
    public static let firstBackoff: TimeInterval = 3600
    /// The longest wait between attempts.
    public static let maxBackoff: TimeInterval = 86_400
    /// Wait after `402 plan_limit`, `409 attestation_off` or `409 attestation_not_configured`.
    public static let offBackoff: TimeInterval = 86_400
    /// How long a `passed` / `failed` verdict stands when the server sent no usable `expiresAt`.
    public static let defaultValidity: TimeInterval = 86_400
    /// How long a challenge nonce lasts on the server; `challenge.expiresAt` minus this is when it was issued.
    public static let nonceLifetime: TimeInterval = 300
    /// Renew at least this long before a verdict expires.
    public static let minRenewLead: TimeInterval = 600
    /// ...or this share of the verdict's lifetime, if longer.
    public static let renewLeadFraction: Double = 0.1
    /// Slack on the "stored time is implausibly far ahead" check, so a backoff scheduled at the maximum isn't caught
    /// by a small clock correction.
    public static let futureSlack: TimeInterval = 3600

    /// How long before expiry to renew a verdict that lasts `lifetime`: `max(10 min, 10 % of the lifetime)`, but
    /// never more than half the lifetime.
    public static func renewLead(lifetime: TimeInterval) -> TimeInterval {
        min(max(minRenewLead, lifetime * renewLeadFraction), lifetime / 2)
    }

    /// The wait after `failures` consecutive failures (1-based): 1 h, 2 h, 4 h, 8 h, 16 h, then 24 h.
    public static func backoff(failures: Int) -> TimeInterval {
        let n = max(1, failures)
        guard n < 32 else { return maxBackoff }
        return min(maxBackoff, firstBackoff * pow(2, Double(n - 1)))
    }
}

/// Persisted between launches, so backoff survives a restart.
struct AttestationSchedule: Codable, Equatable {
    /// Don't try before this. Nil: try now.
    var nextAttemptAt: Date?
    /// Consecutive `unknown` verdicts and errors.
    var failures: Int = 0
    /// The user the current `passed` / `failed` verdict was for; another user id makes it due at once.
    var verifiedUserId: String?
    /// The last verdict's lifetime, from server times. Bounds how far ahead a stored time can plausibly be.
    var lifetime: TimeInterval?
    /// The project this schedule was made for: SHA-256 of "publishable key|base URL" (base64), never the key itself.
    /// A schedule saved for another key or base URL (or before this field existed) counts as a fresh setup.
    var owner: String?
}

// MARK: - The attestor

/// Runs App Attest against MapSocket in the background: one key per install, attested once, then assertions. Runs at
/// start-up and whenever a track call finds it due (the verdict expired, or the backoff after `unknown` or an error
/// ran out). Never blocks or delays tracking: `kick()` returns at once.
final class DeviceAttestor {
    /// What one attempt did. For tests and logs.
    enum Outcome: Equatable {
        case unsupported
        case noUser
        case notDue
        case cancelled
        case verdict(AttestationVerdict)
        /// Gave up for now: the error code and how long until the next attempt.
        case backedOff(String, TimeInterval)
    }

    private let owner: String
    private let provider: AppAttestProvider
    private let keyStore: AttestationKeyStore
    private let store: KeyValueStore
    private let api: APIClient
    private let logger: MapSocketLogger
    private let now: () -> Date
    private let userId: () -> String?
    private let deviceId: () -> String
    private let beginBackgroundWork: () -> () -> Void

    /// One attempt at a time per process, even across clients (re-`initialize`), since they share the Keychain key.
    private static let processLock = NSLock()
    private static var processBusy = false
    /// The latest attestor whose `kick()` found another attempt running (the old client's, after a re-`initialize`).
    /// Kicked again when that attempt ends, so its start-up attempt isn't lost. Guarded by `processLock`.
    private static weak var pendingKick: DeviceAttestor?

    private let lock = NSLock()
    private var schedule: AttestationSchedule
    private var running: Task<Outcome, Never>?
    private var unsupported = false
    /// Set by `cancel()` (its client was suspended by a re-`initialize`): no more attempts from this attestor, even if a
    /// track call still in flight on the old client kicks it.
    private var retired = false

    init(
        owner: String = "",
        provider: AppAttestProvider,
        keyStore: AttestationKeyStore,
        store: KeyValueStore,
        api: APIClient,
        logger: MapSocketLogger,
        now: @escaping () -> Date,
        userId: @escaping () -> String?,
        deviceId: @escaping () -> String,
        beginBackgroundWork: @escaping () -> () -> Void = { {} }
    ) {
        self.provider = provider
        self.keyStore = keyStore
        self.store = store
        self.api = api
        self.logger = logger
        self.now = now
        self.userId = userId
        self.deviceId = deviceId
        self.owner = owner
        self.beginBackgroundWork = beginBackgroundWork
        schedule = AttestationSchedule(owner: owner)
        reloadSchedule()
    }

    /// The saved schedule, if it was made for this project. One saved for another publishable key or base URL (after
    /// `initialize` with pk_test then pk_live, say), or before schedules had an owner, is a fresh setup: due at once.
    private func savedSchedule() -> AttestationSchedule? {
        guard let data = store.data(forKey: StoreKey.attestation),
              let saved = try? JSONDecoder().decode(AttestationSchedule.self, from: data) else { return nil }
        return saved.owner == owner ? saved : AttestationSchedule(owner: owner)
    }

    /// Takes the schedule from the store. Another attestor in this process (an older client's) writes the same key, so
    /// the copy in memory can be behind. Call with `lock` held.
    private func reloadSchedule() {
        if let saved = savedSchedule() { schedule = saved }
    }

    var currentSchedule: AttestationSchedule { lock.withCriticalSection { schedule } }

    /// Starts an attempt in the background if one is due and none is running. Cheap when nothing is due; never waits.
    func kick() {
        let started: Bool = lock.withCriticalSection {
            guard running == nil, !unsupported, !retired, let user = userId() else { return true }
            // Another attempt running in this process (an older client's) holds the schedule with its hold, so whether
            // this one is due can only be judged after it ends: wait for it first, then decide.
            let claimed: Bool = Self.processLock.withCriticalSection {
                if Self.processBusy {
                    Self.pendingKick = self
                    return false
                }
                Self.processBusy = true
                return true
            }
            guard claimed else { return true }
            reloadSchedule()
            guard isDue(userId: user, now: now()) else { return false }
            let endWork = beginBackgroundWork()
            running = Task.detached(priority: .utility) { [self] in
                let outcome = await self.attempt()
                endWork()
                self.lock.withCriticalSection { self.running = nil }
                Self.releaseProcess()
                return outcome
            }
            return true
        }
        if !started { Self.releaseProcess() }
    }

    /// Ends this process's turn at App Attest and kicks the attestor that was waiting for it, if any.
    private static func releaseProcess() {
        let next: DeviceAttestor? = processLock.withCriticalSection {
            processBusy = false
            defer { pendingKick = nil }
            return pendingKick
        }
        next?.kick()
    }

    /// Waits for the running attempt, if any (tests).
    @discardableResult
    func waitUntilIdle() async -> Outcome? {
        let task = lock.withCriticalSection { running }
        return await task?.value
    }

    /// Stops this attestor for good: cancels the running attempt, and later `kick()`s and `attempt()`s do nothing.
    func cancel() {
        let task: Task<Outcome, Never>? = lock.withCriticalSection {
            retired = true
            return running
        }
        task?.cancel()
        Self.processLock.withCriticalSection {
            if Self.pendingKick === self { Self.pendingKick = nil }
        }
    }

    private func isDue(userId: String, now: Date) -> Bool {
        if let verified = schedule.verifiedUserId, verified != userId {
            return true
        }
        guard let next = schedule.nextAttemptAt else { return true }
        // Nothing the SDK schedules is further ahead than max(1 day, the last lifetime). A time beyond that was set
        // while the clock ran ahead; once the clock is corrected, don't wait it out.
        let plausible = max(AttestationTiming.maxBackoff, schedule.lifetime ?? 0) + AttestationTiming.futureSlack
        if next.timeIntervalSince(now) > plausible {
            return true
        }
        return now >= next
    }

    /// One attempt: challenge, key, attestation or assertion, verdict. Re-keys at most once (Apple's `invalidKey` or
    /// the server's `attestation_key_unknown`) and fetches a new nonce at most once (`invalid_nonce`).
    func attempt() async -> Outcome {
        if lock.withCriticalSection({ retired }) { return .cancelled }
        if lock.withCriticalSection({ unsupported }) { return .unsupported }
        guard provider.isSupported else {
            lock.withCriticalSection { unsupported = true }
            logger.log(.debug, "App Attest isn't supported on this device; device attestation skipped.")
            return .unsupported
        }
        guard let userId = userId() else { return .noUser }
        guard let previous: AttestationSchedule = lock.withCriticalSection({
            reloadSchedule()
            return isDue(userId: userId, now: now()) ? schedule : nil
        }) else { return .notDue }

        // Hold off the next attempt for the first backoff step before starting, so a run cut short (the app suspended
        // or killed in the background before the outcome is saved) doesn't make every wake-up start a new challenge.
        // The outcome replaces the hold; an attempt that was cancelled or found App Attest unsupported gives it back.
        var hold = previous
        hold.nextAttemptAt = now().addingTimeInterval(AttestationTiming.firstBackoff)
        // For this user: a run due because the user changed would otherwise still look due after it was cut short.
        hold.verifiedUserId = userId
        update(hold)
        let outcome = await run(userId: userId)
        if outcome == .cancelled || outcome == .unsupported {
            giveBack(hold: hold, previous: previous)
        }
        return outcome
    }

    /// Puts `previous` back if `hold` is still the saved schedule (nothing else wrote one since).
    private func giveBack(hold: AttestationSchedule, previous: AttestationSchedule) {
        let stillHeld: Bool = lock.withCriticalSection {
            reloadSchedule()
            return schedule == hold
        }
        if stillHeld { update(previous) }
    }

    private func run(userId: String) async -> Outcome {
        let deviceId = self.deviceId()

        var nonce: String?
        /// The challenge behind `nonce`: its server `expiresAt` and when the device received it.
        var challengeExpiresAt: String?
        var challengeReceivedAt = now()
        var rekeyed = false
        var renewedNonce = false
        while true {
            if Task.isCancelled { return .cancelled }
            do {
                let currentNonce: String
                if let n = nonce {
                    currentNonce = n
                } else {
                    let challenge = try await api.fraudChallenge(AttestationChallengeBody(userId: userId, deviceId: deviceId))
                    currentNonce = challenge.nonce
                    nonce = currentNonce
                    challengeExpiresAt = challenge.expiresAt
                    challengeReceivedAt = now()
                }
                let hash = SHA256Digest.hash(Data(currentNonce.utf8))

                let stored: AttestationKey?
                do {
                    stored = try keyStore.loadKey()
                } catch {
                    // Not "no key": making a new one now would leave the server with a key the device can't keep.
                    logger.log(.info, "Couldn't read the App Attest key (\(error)); trying again later.")
                    return fail("key_store_unavailable")
                }
                let key: AttestationKey
                if let stored = stored {
                    key = stored
                } else {
                    key = AttestationKey(keyId: try await provider.generateKey(), attested: false)
                    do {
                        try keyStore.saveKey(key)
                    } catch {
                        // Don't attest a key that wasn't kept.
                        logger.log(.info, "Couldn't save the App Attest key (\(error)); trying again later.")
                        return fail("key_store_unavailable")
                    }
                }
                if Task.isCancelled { return .cancelled }

                let body: AttestationBody
                if key.attested {
                    let assertion = try await provider.generateAssertion(key.keyId, clientDataHash: hash)
                    body = AttestationBody(userId: userId, deviceId: deviceId, nonce: currentNonce, keyId: key.keyId,
                                           attestation: nil, assertion: assertion.base64EncodedString())
                } else {
                    let attestation = try await provider.attestKey(key.keyId, clientDataHash: hash)
                    body = AttestationBody(userId: userId, deviceId: deviceId, nonce: currentNonce, keyId: key.keyId,
                                           attestation: attestation.base64EncodedString(), assertion: nil)
                }
                if Task.isCancelled { return .cancelled }

                nonce = nil
                let result = try await api.fraudAttest(body)
                if !key.attested {
                    do {
                        try keyStore.saveKey(AttestationKey(keyId: key.keyId, attested: true))
                    } catch {
                        logger.log(.info, "Couldn't mark the App Attest key as attested (\(error)).")
                    }
                }
                return record(result, userId: userId, challengeExpiresAt: challengeExpiresAt,
                              challengeReceivedAt: challengeReceivedAt)
            } catch let error as AppAttestError {
                // A cancelled attempt (re-`initialize`) didn't fail: leave the schedule and the key as they are.
                if Task.isCancelled { return .cancelled }
                switch error {
                case .invalidKey where !rekeyed:
                    // The nonce wasn't sent, so it is still good for the new key.
                    rekeyed = true
                    discardKey()
                    logger.log(.info, "App Attest key is invalid; generating a new one.")
                case .invalidKey:
                    discardKey()
                    return fail("app_attest_invalid_key")
                case .unsupported:
                    lock.withCriticalSection { unsupported = true }
                    logger.log(.debug, "App Attest isn't supported on this device; device attestation skipped.")
                    return .unsupported
                case .serverUnavailable:
                    // Apple's guidance: try again later with the same key.
                    logger.log(.info, "App Attest: Apple's server is unavailable; trying again later.")
                    return fail("app_attest_unavailable")
                case .failed(let message):
                    // Apple's guidance for any other error: discard the key; the next attempt makes a new one.
                    discardKey()
                    logger.log(.info, "App Attest failed: \(message)")
                    return fail("app_attest_failed")
                }
            } catch {
                let e = MapSocketError.from(error)
                if Task.isCancelled || e.code == MapSocketError.Code.cancelled { return .cancelled }
                switch e.code {
                case MapSocketError.Code.invalidNonce where !renewedNonce:
                    renewedNonce = true
                    nonce = nil
                case MapSocketError.Code.attestationKeyUnknown where !rekeyed:
                    rekeyed = true
                    nonce = nil
                    discardKey()
                    logger.log(.info, "MapSocket doesn't know this App Attest key; generating a new one.")
                case MapSocketError.Code.attestationKeyUnknown, MapSocketError.Code.invalidAttestation:
                    // Start the next attempt from a fresh key.
                    discardKey()
                    logger.log(.info, "Device attestation rejected (\(e.code)).")
                    return fail(e.code)
                case MapSocketError.Code.attestationOff, MapSocketError.Code.attestationNotConfigured:
                    logger.log(.warning, "Device attestation is on in the SDK but not set up for this project (\(e.code)). "
                        + "Set the Team ID and bundle ID in the MapSocket dashboard: Settings → Geofencing → fraud → "
                        + "device integrity. Trying again in 24 h.")
                    return off(e.code)
                case MapSocketError.Code.planLimit:
                    logger.log(.info, "Device attestation isn't on the Sandbox (plan_limit; it needs pay as you go); trying again in 24 h.")
                    return off(e.code)
                case MapSocketError.Code.rateLimited:
                    return fail(e.code, atLeast: e.retryAfter ?? 0)
                default:
                    logger.log(.info, "Device attestation failed: \(e)")
                    return fail(e.code)
                }
            }
        }
    }

    private func discardKey() {
        do {
            try keyStore.saveKey(nil)
        } catch {
            logger.log(.info, "Couldn't delete the App Attest key (\(error)).")
        }
    }

    // MARK: Recording outcomes

    /// A `passed` / `failed` verdict is renewed ahead of expiry, so tracking never has a gap without one. The lifetime
    /// comes from server times only (`attest.expiresAt - challenge.expiresAt + 5 min`) and is counted from when the
    /// device received the challenge, so a wrong device clock doesn't move it.
    private func record(
        _ result: AttestationResult,
        userId: String,
        challengeExpiresAt: String?,
        challengeReceivedAt: Date
    ) -> Outcome {
        switch result.verdict {
        case .passed, .failed:
            let at = now()
            let verdictExpiry = result.expiresAt.flatMap(ISO8601.date(from:))
            let lifetime: TimeInterval
            if let expiry = verdictExpiry, let issued = challengeExpiresAt.flatMap(ISO8601.date(from:)) {
                lifetime = expiry.timeIntervalSince(issued) + AttestationTiming.nonceLifetime
            } else if let expiry = verdictExpiry {
                // No server issue time: fall back to the device clock.
                lifetime = expiry.timeIntervalSince(challengeReceivedAt)
            } else {
                lifetime = AttestationTiming.defaultValidity
            }
            var next = challengeReceivedAt.addingTimeInterval(lifetime - AttestationTiming.renewLead(lifetime: lifetime))
            if lifetime <= 0 || next <= at {
                // Already expired (bad server times): don't loop; try again after the first backoff step.
                next = at.addingTimeInterval(AttestationTiming.firstBackoff)
            }
            update(AttestationSchedule(
                nextAttemptAt: next,
                failures: 0,
                verifiedUserId: userId,
                lifetime: lifetime > 0 ? lifetime : nil
            ))
            logger.log(.info, "Device attestation: \(result.verdict).")
            return .verdict(result.verdict)
        case .unknown, .other:
            let delay = backoffDelay()
            logger.log(.info, "Device attestation: \(result.verdict); trying again in \(Int(delay / 60)) min.")
            return .verdict(result.verdict)
        }
    }

    private func fail(_ code: String, atLeast minimum: TimeInterval = 0) -> Outcome {
        .backedOff(code, backoffDelay(atLeast: minimum))
    }

    private func off(_ code: String) -> Outcome {
        let delay = AttestationTiming.offBackoff
        var s = currentSchedule
        s.nextAttemptAt = now().addingTimeInterval(delay)
        s.failures += 1
        s.verifiedUserId = nil
        update(s)
        return .backedOff(code, delay)
    }

    /// Counts a failure and schedules the next attempt on the growing backoff.
    private func backoffDelay(atLeast minimum: TimeInterval = 0) -> TimeInterval {
        var s = currentSchedule
        s.failures += 1
        let delay = min(AttestationTiming.maxBackoff, max(minimum, AttestationTiming.backoff(failures: s.failures)))
        s.nextAttemptAt = now().addingTimeInterval(delay)
        s.verifiedUserId = nil
        update(s)
        return delay
    }

    private func update(_ s: AttestationSchedule) {
        var s = s
        s.owner = owner
        lock.withCriticalSection { schedule = s }
        store.set(try? JSONEncoder().encode(s), forKey: StoreKey.attestation)
    }
}
