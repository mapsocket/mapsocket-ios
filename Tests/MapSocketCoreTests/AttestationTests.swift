import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import MapSocketCore

/// A fake App Attest: hands out key ids in order, records every call, and throws queued errors.
final class FakeAppAttest: AppAttestProvider {
    private let lock = NSLock()
    private var _calls: [String] = []
    private var _hashes: [Data] = []
    private var keyIds: [String]
    var supported = true
    var generateErrors: [AppAttestError] = []
    var attestErrors: [AppAttestError] = []
    var assertionErrors: [AppAttestError] = []
    /// When set, `attestKey` and `generateAssertion` wait for it to open.
    var gate: Gate?

    init(keyIds: [String] = ["k1", "k2", "k3"]) {
        self.keyIds = keyIds
    }

    var calls: [String] { lock.withCriticalSection { _calls } }
    var hashes: [Data] { lock.withCriticalSection { _hashes } }

    var isSupported: Bool { supported }

    func generateKey() async throws -> String {
        try lock.withCriticalSection {
            _calls.append("generateKey")
            if !generateErrors.isEmpty { throw generateErrors.removeFirst() }
            return keyIds.removeFirst()
        }
    }

    func attestKey(_ keyId: String, clientDataHash: Data) async throws -> Data {
        await gate?.wait()
        return try lock.withCriticalSection {
            _calls.append("attestKey:\(keyId)")
            _hashes.append(clientDataHash)
            if !attestErrors.isEmpty { throw attestErrors.removeFirst() }
            return Data("attestation-\(keyId)".utf8)
        }
    }

    func generateAssertion(_ keyId: String, clientDataHash: Data) async throws -> Data {
        await gate?.wait()
        return try lock.withCriticalSection {
            _calls.append("generateAssertion:\(keyId)")
            _hashes.append(clientDataHash)
            if !assertionErrors.isEmpty { throw assertionErrors.removeFirst() }
            return Data("assertion-\(keyId)".utf8)
        }
    }
}

/// A key store whose reads or writes fail on demand, like a locked Keychain.
final class ScriptedKeyStore: AttestationKeyStore {
    var key: AttestationKey?
    var loadError: Error?
    var saveError: Error?

    func loadKey() throws -> AttestationKey? {
        if let e = loadError { throw e }
        return key
    }

    func saveKey(_ key: AttestationKey?) throws {
        if let e = saveError { throw e }
        self.key = key
    }
}

/// Suspends callers until `open()`.
final class Gate {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let resumeNow: Bool = lock.withCriticalSection {
                if isOpen { return true }
                waiters.append(c)
                return false
            }
            if resumeNow { c.resume() }
        }
    }

    func open() {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withCriticalSection {
            isOpen = true
            defer { waiters = [] }
            return waiters
        }
        toResume.forEach { $0.resume() }
    }
}

private let challengePath = "/v1/fraud/challenge"
private let attestPath = "/v1/fraud/attest"
private let nonce1 = "Q2hhbGxlbmdlTm9uY2VPbmUtMTIzNDU2Nzg5MGFiY2Rl"
private let nonce2 = "Q2hhbGxlbmdlTm9uY2VUd28tMTIzNDU2Nzg5MGFiY2Rl"

/// The test clock starts at 2027-01-15T08:00:00Z, so the default nonce was issued "now" by the server's clock.
private func challengeJSON(_ nonce: String, expiresAt: String = "2027-01-15T08:05:00Z") -> String {
    #"{"nonce":"\#(nonce)","expiresAt":"\#(expiresAt)"}"#
}

private func verdictJSON(_ verdict: String, expiresAt: Date?) -> String {
    let e = expiresAt.map { "\"\(ISO8601.string(from: $0))\"" } ?? "null"
    return #"{"verdict":"\#(verdict)","expiresAt":\#(e)}"#
}

private func errorJSON(_ code: String) -> String {
    #"{"error":{"code":"\#(code)","message":"\#(code)"}}"#
}

final class AttestationTests: XCTestCase {
    var clock: TestClock!
    var store: InMemoryStore!
    var keys: InMemoryAttestationKeyStore!
    var fake: FakeAppAttest!

    override func setUp() {
        super.setUp()
        resetState()
    }

    func resetState() {
        MockURLProtocol.reset()
        clock = TestClock()
        store = InMemoryStore()
        store.set("u1", forKey: StoreKey.userId)
        keys = InMemoryAttestationKeyStore()
        fake = FakeAppAttest()
    }

    /// A client with attestation on. The user id is already in the store, so nothing kicks off on its own: tests call
    /// `attempt()` and see each step.
    func client(provider: FakeLocationProvider = FakeLocationProvider()) throws -> MapSocketClient {
        try makeClient(provider: provider, store: store, clock: clock, attestation: true, appAttest: fake, keyStore: keys)
    }

    func attestor() throws -> DeviceAttestor {
        try XCTUnwrap(try client().attestor)
    }

    func scheduledDelay(_ a: DeviceAttestor) -> TimeInterval? {
        a.currentSchedule.nextAttemptAt.map { $0.timeIntervalSince(clock.now) }
    }

    // MARK: Order

    func testGeneratesKeyAttestsOnceThenSendsAssertions() async throws {
        let c = try client()
        let a = try XCTUnwrap(c.attestor)
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce2))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(7 * 86_400)))

        let first = await a.attempt()
        XCTAssertEqual(first, .verdict(.passed))
        XCTAssertEqual(fake.calls, ["generateKey", "attestKey:k1"])
        XCTAssertEqual(keys.loadKey(), AttestationKey(keyId: "k1", attested: true))

        let challenge = try XCTUnwrap(MockURLProtocol.requests(path: challengePath).first?.json)
        XCTAssertEqual(challenge["platform"] as? String, "ios")
        XCTAssertEqual(challenge["userId"] as? String, "u1")
        XCTAssertEqual(challenge["deviceId"] as? String, c.deviceId)
        XCTAssertEqual(challenge.count, 3)

        let attest = try XCTUnwrap(MockURLProtocol.requests(path: attestPath).first?.json)
        XCTAssertEqual(attest["platform"] as? String, "ios")
        XCTAssertEqual(attest["userId"] as? String, "u1")
        XCTAssertEqual(attest["deviceId"] as? String, c.deviceId)
        XCTAssertEqual(attest["nonce"] as? String, nonce1)
        XCTAssertEqual(attest["keyId"] as? String, "k1")
        XCTAssertEqual(attest["attestation"] as? String, Data("attestation-k1".utf8).base64EncodedString())
        XCTAssertNil(attest["assertion"])
        XCTAssertEqual(fake.hashes.first, SHA256Digest.hash(Data(nonce1.utf8)))
        XCTAssertEqual(scheduledDelay(a), 7 * 86_400 * 0.9, "renewed 10 % of the lifetime before expiry")

        // Not due again until shortly before the verdict expires.
        let early = await a.attempt()
        XCTAssertEqual(early, .notDue)
        XCTAssertEqual(MockURLProtocol.requests.count, 2)

        clock.advance(7 * 86_400)
        let second = await a.attempt()
        XCTAssertEqual(second, .verdict(.passed))
        XCTAssertEqual(fake.calls, ["generateKey", "attestKey:k1", "generateAssertion:k1"])
        let assertion = try XCTUnwrap(MockURLProtocol.requests(path: attestPath).last?.json)
        XCTAssertEqual(assertion["nonce"] as? String, nonce2)
        XCTAssertEqual(assertion["keyId"] as? String, "k1")
        XCTAssertEqual(assertion["assertion"] as? String, Data("assertion-k1".utf8).base64EncodedString())
        XCTAssertNil(assertion["attestation"])
        XCTAssertEqual(fake.hashes.last, SHA256Digest.hash(Data(nonce2.utf8)))
    }

    func testFailedVerdictAlsoWaitsForExpiry() async throws {
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("failed", expiresAt: clock.now.addingTimeInterval(3 * 86_400)))
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .verdict(.failed))
        XCTAssertEqual(scheduledDelay(a), 3 * 86_400 * 0.9)
        XCTAssertEqual(a.currentSchedule.failures, 0)
    }

    func testVerdictWithoutUsableExpiryLastsADay() async throws {
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: #"{"verdict":"passed","expiresAt":null}"#)
        _ = await a.attempt()
        XCTAssertEqual(scheduledDelay(a), AttestationTiming.defaultValidity * 0.9)
    }

    // MARK: Renewal timing

    func testRenewsAheadOfExpiryUsingServerTimes() async throws {
        // The device clock is 3 days behind the server. The lifetime (7 days) comes from the two server times,
        // and renewal is counted from when the device got the challenge, so the skew doesn't matter.
        let a = try attestor()
        let serverNow = clock.now.addingTimeInterval(3 * 86_400)
        MockURLProtocol.respond(path: challengePath, 200,
                                json: challengeJSON(nonce1, expiresAt: ISO8601.string(from: serverNow.addingTimeInterval(300))))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: serverNow.addingTimeInterval(7 * 86_400)))
        _ = await a.attempt()
        XCTAssertEqual(a.currentSchedule.lifetime, 7 * 86_400)
        XCTAssertEqual(scheduledDelay(a), 7 * 86_400 - 0.1 * 7 * 86_400)

        // Due before the verdict expires, so the next track call never goes out without one.
        clock.advance(7 * 86_400 * 0.9 - 1)
        let early = await a.attempt()
        XCTAssertEqual(early, .notDue)
        clock.advance(1)
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce2))
        let renewed = await a.attempt()
        XCTAssertEqual(renewed, .verdict(.passed))
    }

    func testShortLifetimesRenewAtLeastTenMinutesEarly() async throws {
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(3600)))
        _ = await a.attempt()
        XCTAssertEqual(scheduledDelay(a), 3600 - 600)
        XCTAssertEqual(AttestationTiming.renewLead(lifetime: 600), 300, "never more than half the lifetime")
        XCTAssertEqual(AttestationTiming.renewLead(lifetime: 30 * 86_400), 3 * 86_400)
    }

    func testAlreadyExpiredVerdictDoesNotLoop() async throws {
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(-60)))
        _ = await a.attempt()
        XCTAssertEqual(scheduledDelay(a), AttestationTiming.firstBackoff)
    }

    // MARK: Clock set ahead

    func testBackoffSetWhileTheClockRanAheadIsNotTrustedAfterACorrection() async throws {
        // The clock is 90 days ahead when a 24 h off backoff is stored.
        clock.advance(90 * 86_400)
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 409, json: errorJSON("attestation_off"))
        _ = await a.attempt()
        XCTAssertEqual(scheduledDelay(a), 86_400)

        // The clock is corrected and the app restarts: the stored time is ~91 days ahead, which nothing schedules.
        clock.advance(-90 * 86_400)
        let restarted = try attestor()
        MockURLProtocol.reset()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        let outcome = await restarted.attempt()
        XCTAssertEqual(outcome, .verdict(.passed))
    }

    func testVerdictRenewalSetWhileTheClockRanAheadIsNotTrusted() async throws {
        let a = try attestor()
        let lifetime: TimeInterval = 7 * 86_400
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(lifetime)))
        _ = await a.attempt()

        // A long lifetime is a plausible distance: still not due a day later.
        clock.advance(86_400)
        let later = await a.attempt()
        XCTAssertEqual(later, .notDue)

        // The clock jumps back 60 days (it had been ahead): the stored time is now beyond max(1 day, lifetime).
        clock.advance(-60 * 86_400)
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce2))
        let corrected = await a.attempt()
        XCTAssertEqual(corrected, .verdict(.passed))
    }

    func testMaximumBackoffIsNotMistakenForAClockJump() async throws {
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 402, json: errorJSON("plan_limit"))
        _ = await a.attempt()
        // A small clock correction backwards (NTP) leaves the 24 h backoff in place.
        clock.advance(-120)
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .notDue)
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
    }

    func testAnotherUserIdMakesItDueAtOnce() async throws {
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        _ = await a.attempt()
        let same = await a.attempt()
        XCTAssertEqual(same, .notDue)
        store.set("u2", forKey: StoreKey.userId)
        let other = await a.attempt()
        XCTAssertEqual(other, .verdict(.passed))
        XCTAssertEqual(MockURLProtocol.requests(path: challengePath).last?.json?["userId"] as? String, "u2")
        XCTAssertEqual(fake.calls, ["generateKey", "attestKey:k1", "generateAssertion:k1"], "one key per install")
    }

    func testNeedsAUserId() async throws {
        store.set(nil as String?, forKey: StoreKey.userId)
        let a = try attestor()
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .noUser)
        XCTAssertTrue(MockURLProtocol.requests.isEmpty)
    }

    // MARK: Backoff

    func testUnknownVerdictBacksOffFromOneHourToADay() async throws {
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("unknown", expiresAt: nil))
        var delays: [TimeInterval] = []
        for _ in 0..<7 {
            let outcome = await a.attempt()
            XCTAssertEqual(outcome, .verdict(.unknown))
            let d = try XCTUnwrap(scheduledDelay(a))
            delays.append(d)
            clock.advance(d - 1)
            let early = await a.attempt()
            XCTAssertEqual(early, .notDue)
            clock.advance(1)
        }
        XCTAssertEqual(delays.map { $0 / 3600 }, [1, 2, 4, 8, 16, 24, 24])

        // A verdict resets the ladder.
        MockURLProtocol.reset()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce2))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        _ = await a.attempt()
        XCTAssertEqual(a.currentSchedule.failures, 0)
    }

    func testChallengeErrorsBackOff() async throws {
        let cases: [(status: Int, code: String, headers: [String: String], delay: TimeInterval)] = [
            (429, "rate_limited", [:], 3600),
            (429, "rate_limited", ["Retry-After": "7200"], 7200),
            (503, "server_error", [:], 3600),
            (401, "invalid_key", [:], 3600),
            (402, "plan_limit", [:], 86_400),
            (409, "attestation_off", [:], 86_400),
            (409, "attestation_not_configured", [:], 86_400),
        ]
        for c in cases {
            resetState()
            let a = try attestor()
            MockURLProtocol.respond(path: challengePath, c.status, json: errorJSON(c.code), headers: c.headers)
            let outcome = await a.attempt()
            XCTAssertEqual(outcome, .backedOff(c.code, c.delay), "\(c.status) \(c.code)")
            XCTAssertEqual(scheduledDelay(a), c.delay, c.code)
            XCTAssertEqual(MockURLProtocol.requests.count, 1, "no automatic retries: \(c.code)")
            XCTAssertTrue(fake.calls.isEmpty, "no key work before a nonce: \(c.code)")
        }
    }

    func testNetworkErrorBacksOff() async throws {
        let a = try attestor()
        MockURLProtocol.fail(.notConnectedToInternet)
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .backedOff("network_error", 3600))
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
    }

    func testProjectNotSetUpWaitsTwentyFourHoursAndSurvivesARestart() async throws {
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 409, json: errorJSON("attestation_not_configured"))
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .backedOff("attestation_not_configured", 86_400))

        // A new launch reads the schedule back and doesn't ask again sooner.
        let restarted = try attestor()
        clock.advance(86_400 - 60)
        let early = await restarted.attempt()
        XCTAssertEqual(early, .notDue)
        store.set("u2", forKey: StoreKey.userId)
        let otherUser = await restarted.attempt()
        XCTAssertEqual(otherUser, .notDue, "a new user id doesn't skip the off backoff")
        XCTAssertEqual(MockURLProtocol.requests.count, 1)

        clock.advance(60)
        _ = await restarted.attempt()
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
    }

    func testAttestErrorsBackOff() async throws {
        let cases: [(status: Int, code: String, delay: TimeInterval, keepsKey: Bool)] = [
            (400, "invalid_attestation", 3600, false),
            (409, "attestation_off", 86_400, true),
            (402, "plan_limit", 86_400, true),
            (429, "rate_limited", 3600, true),
            (500, "server_error", 3600, true),
        ]
        for c in cases {
            resetState()
            let a = try attestor()
            MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
            MockURLProtocol.respond(path: attestPath, c.status, json: errorJSON(c.code))
            let outcome = await a.attempt()
            XCTAssertEqual(outcome, .backedOff(c.code, c.delay), c.code)
            XCTAssertEqual(MockURLProtocol.requests(path: attestPath).count, 1, c.code)
            if c.keepsKey {
                XCTAssertEqual(keys.loadKey(), AttestationKey(keyId: "k1", attested: false), c.code)
            } else {
                XCTAssertNil(keys.loadKey(), "\(c.code): the next attempt starts from a new key")
            }
        }
    }

    func testInvalidNonceGetsANewChallengeOnce() async throws {
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce2))
        MockURLProtocol.respond(path: attestPath, 400, json: errorJSON("invalid_nonce"))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .verdict(.passed))
        XCTAssertEqual(MockURLProtocol.requests(path: challengePath).count, 2)
        XCTAssertEqual(MockURLProtocol.requests(path: attestPath).last?.json?["nonce"] as? String, nonce2)
    }

    func testInvalidNonceTwiceBacksOff() async throws {
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 400, json: errorJSON("invalid_nonce"))
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .backedOff("invalid_nonce", 3600))
        XCTAssertEqual(MockURLProtocol.requests(path: challengePath).count, 2)
        XCTAssertEqual(MockURLProtocol.requests(path: attestPath).count, 2)
    }

    func testAppleServerUnavailableBacksOffAndKeepsTheKey() async throws {
        let a = try attestor()
        fake.attestErrors = [.serverUnavailable]
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .backedOff("app_attest_unavailable", 3600))
        XCTAssertTrue(MockURLProtocol.requests(path: attestPath).isEmpty)
        XCTAssertEqual(keys.loadKey(), AttestationKey(keyId: "k1", attested: false), "kept for the next attempt")
    }

    func testOtherAppleFailuresDiscardTheKey() async throws {
        keys.saveKey(AttestationKey(keyId: "k0", attested: true))
        let a = try attestor()
        fake.assertionErrors = [.failed("DCError 0: unknownSystemFailure")]
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .backedOff("app_attest_failed", 3600))
        XCTAssertNil(keys.loadKey(), "Apple's guidance: start again with a new key")

        // The next attempt makes and attests a new key.
        clock.advance(3600)
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce2))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        let second = await a.attempt()
        XCTAssertEqual(second, .verdict(.passed))
        XCTAssertEqual(fake.calls, ["generateAssertion:k0", "generateKey", "attestKey:k1"])
        XCTAssertEqual(keys.loadKey(), AttestationKey(keyId: "k1", attested: true))
    }

    // MARK: Key store errors

    func testUnreadableKeyStoreNeverMakesANewKey() async throws {
        let locked = ScriptedKeyStore()
        locked.loadError = AttestationKeyStoreError.unavailable(-25308) // errSecInteractionNotAllowed
        let c = try makeClient(store: store, clock: clock, attestation: true, appAttest: fake, keyStore: locked)
        let a = try XCTUnwrap(c.attestor)
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .backedOff("key_store_unavailable", 3600))
        XCTAssertTrue(fake.calls.isEmpty, "no key generated or attested while the store can't be read")
        XCTAssertTrue(MockURLProtocol.requests(path: attestPath).isEmpty)
    }

    func testAKeyThatCannotBeSavedIsNotAttested() async throws {
        let full = ScriptedKeyStore()
        full.saveError = AttestationKeyStoreError.unavailable(-34018)
        let c = try makeClient(store: store, clock: clock, attestation: true, appAttest: fake, keyStore: full)
        let a = try XCTUnwrap(c.attestor)
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .backedOff("key_store_unavailable", 3600))
        XCTAssertEqual(fake.calls, ["generateKey"], "never attested")
        XCTAssertTrue(MockURLProtocol.requests(path: attestPath).isEmpty)
    }

    // MARK: Cancellation and re-initialize

    func testACancelledAttemptIsNotAFailure() async throws {
        let gate = Gate()
        fake.gate = gate
        fake.attestErrors = [.failed("cancelled underneath")]
        let c = try client()
        let a = try XCTUnwrap(c.attestor)
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        c.attestIfDue()
        try await waitUntilParkedInAppAttest()
        c.suspend()
        gate.open()
        let outcome = await a.waitUntilIdle()
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertNil(a.currentSchedule.nextAttemptAt, "no backoff, and the hold given back")
        XCTAssertEqual(a.currentSchedule.failures, 0, "no failure counted")
        let saved = try JSONDecoder().decode(AttestationSchedule.self, from: XCTUnwrap(store.data(forKey: StoreKey.attestation)))
        XCTAssertEqual(saved, a.currentSchedule)
        XCTAssertEqual(keys.loadKey(), AttestationKey(keyId: "k1", attested: false), "the key is kept")
    }

    func testReInitializeStartsTheNewClientsAttemptOnceTheOldOneEnds() async throws {
        let gate = Gate()
        fake.gate = gate
        let old = try client()
        let oldAttestor = try XCTUnwrap(old.attestor)
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce2))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        old.attestIfDue()
        try await waitUntilParkedInAppAttest()

        // What MapSocket.initialize does: a new client, the old one suspended, then the new one kicked.
        let new = try client()
        let newAttestor = try XCTUnwrap(new.attestor)
        old.suspend()
        new.attestIfDue()
        XCTAssertEqual(MockURLProtocol.requests(path: challengePath).count, 1, "the old attempt still holds App Attest")

        gate.open()
        let oldOutcome = await oldAttestor.waitUntilIdle()
        XCTAssertEqual(oldOutcome, .cancelled)
        for _ in 0..<400 where newAttestor.currentSchedule.verifiedUserId == nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        await newAttestor.waitUntilIdle()
        XCTAssertEqual(newAttestor.currentSchedule.verifiedUserId, "u1", "the new client's start-up attempt ran once the old one ended")
        XCTAssertEqual(MockURLProtocol.requests(path: attestPath).count, 1)
        XCTAssertEqual(MockURLProtocol.requests(path: challengePath).count, 2)
        XCTAssertEqual(keys.loadKey(), AttestationKey(keyId: "k1", attested: true), "the old attempt's key was reused")
    }

    func testASuspendedClientStartsNoMoreAttempts() async throws {
        let provider = FakeLocationProvider()
        provider.nextFix = .success(fix(at: clock.now))
        let old = try client(provider: provider)
        let a = try XCTUnwrap(old.attestor)
        old.suspend()
        MockURLProtocol.respond(path: "/v1/track", 200, json: trackResponseJSON)
        // A track call still in flight on the old client kicks its attestor as it finishes.
        _ = try await old.trackOnce()
        old.attestIfDue()
        _ = await a.waitUntilIdle()
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertTrue(MockURLProtocol.requests(path: challengePath).isEmpty)
        XCTAssertTrue(fake.calls.isEmpty)
    }

    func testASuspendedClientIsNotKickedWhenTheRunningAttemptEnds() async throws {
        let gate = Gate()
        fake.gate = gate
        let first = try client()
        let firstAttestor = try XCTUnwrap(first.attestor)
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("unknown", expiresAt: nil))
        first.attestIfDue()
        try await waitUntilParkedInAppAttest()

        // A second client kicks while the first attempt runs (so it waits its turn), then is itself suspended.
        let second = try client()
        let secondAttestor = try XCTUnwrap(second.attestor)
        second.attestIfDue()
        second.suspend()

        gate.open()
        let outcome = await firstAttestor.waitUntilIdle()
        XCTAssertEqual(outcome, .verdict(.unknown))
        try await Task.sleep(nanoseconds: 50_000_000)
        let secondOutcome = await secondAttestor.waitUntilIdle()
        XCTAssertNil(secondOutcome, "the suspended client never started an attempt")
        XCTAssertEqual(MockURLProtocol.requests(path: challengePath).count, 1)
    }

    // MARK: Schedule owner and the hold

    func testAnotherKeyOrBaseUrlIsAFreshSetup() async throws {
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        let first = await a.attempt()
        XCTAssertEqual(first, .verdict(.passed))
        let sameProject = try XCTUnwrap(try client().attestor)
        let notDue = await sameProject.attempt()
        XCTAssertEqual(notDue, .notDue, "same key and base URL: the verdict stands")

        // pk_test → pk_live: another project, due at once.
        let live = try XCTUnwrap(try makeClient(key: "pk_live_other", store: store, clock: clock, attestation: true,
                                                appAttest: fake, keyStore: keys).attestor)
        XCTAssertNil(live.currentSchedule.nextAttemptAt)
        XCTAssertNil(live.currentSchedule.verifiedUserId)
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce2))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        let second = await live.attempt()
        XCTAssertEqual(second, .verdict(.passed))
        XCTAssertEqual(MockURLProtocol.requests(path: challengePath).count, 2)
        let raw = try XCTUnwrap(store.data(forKey: StoreKey.attestation))
        XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("pk_live_other"), "the key itself is never stored")
    }

    func testAScheduleSavedWithoutAnOwnerIsAFreshSetupOnce() async throws {
        let legacy = #"{"nextAttemptAt":\#(clock.now.addingTimeInterval(20_000).timeIntervalSinceReferenceDate),"failures":0,"verifiedUserId":"u1"}"#
        store.set(Data(legacy.utf8), forKey: StoreKey.attestation)
        let a = try attestor()
        XCTAssertNil(a.currentSchedule.nextAttemptAt, "no owner: due at once")
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .verdict(.passed))
        let again = try XCTUnwrap(try client().attestor)
        let notDue = await again.attempt()
        XCTAssertEqual(notDue, .notDue, "saved with its owner now")
    }

    func testARunCutShortHoldsOffTheNextOneForAnHour() async throws {
        let gate = Gate()
        fake.gate = gate
        let c = try client()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        c.attestIfDue()
        try await waitUntilParkedInAppAttest()
        // The app is killed here: only what was saved before App Attest survives.
        let saved = try JSONDecoder().decode(AttestationSchedule.self, from: XCTUnwrap(store.data(forKey: StoreKey.attestation)))
        XCTAssertEqual(saved.nextAttemptAt, clock.now.addingTimeInterval(3600), "a 1 h hold")
        XCTAssertEqual(saved.failures, 0, "the hold isn't a failure")
        let relaunched = try XCTUnwrap(try client().attestor)
        let outcome = await relaunched.attempt()
        XCTAssertEqual(outcome, .notDue, "the next wake-up doesn't start a second challenge")
        XCTAssertEqual(MockURLProtocol.requests(path: challengePath).count, 1)
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        gate.open()
        _ = await c.attestor?.waitUntilIdle()
    }

    func testAHoldForANewUserHoldsOffThatUserToo() async throws {
        // The last verdict was for another user, so u1 is due at once; a run for u1 cut short must still hold off.
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        store.set("previous-user", forKey: StoreKey.userId)
        _ = await a.attempt()
        XCTAssertEqual(a.currentSchedule.verifiedUserId, "previous-user")
        store.set("u1", forKey: StoreKey.userId)
        let gate = Gate()
        fake.gate = gate
        let c = try client()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce2))
        c.attestIfDue()
        // Parked in generateAssertion (the key was attested by the first run) once the second challenge went out.
        for _ in 0..<400 where MockURLProtocol.requests(path: challengePath).count < 2 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(MockURLProtocol.requests(path: challengePath).count, 2)
        // Killed here: the saved hold is for u1, so a relaunch finds nothing due for an hour (checked on the schedule,
        // not by running another attempt, so a regression fails instead of parking at the gate).
        let saved = try JSONDecoder().decode(AttestationSchedule.self, from: XCTUnwrap(store.data(forKey: StoreKey.attestation)))
        XCTAssertEqual(saved.verifiedUserId, "u1", "the hold is for this run's user")
        XCTAssertEqual(saved.nextAttemptAt, clock.now.addingTimeInterval(3600))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        gate.open()
        _ = await c.attestor?.waitUntilIdle()
    }

    func testTheHoldKeepsTheVerdictAndIsReplacedByTheOutcome() async throws {
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        _ = await a.attempt()
        let verdict = a.currentSchedule
        // Renewal time: the hold keeps verifiedUserId and lifetime while the renewal runs, and the new verdict replaces it.
        clock.advance(86_400 - 8640)
        let gate = Gate()
        fake.gate = gate
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce2, expiresAt: ISO8601.string(from: clock.now.addingTimeInterval(300))))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        let running = Task { await a.attempt() }
        for _ in 0..<400 where fake.calls.count < 2 { try await Task.sleep(nanoseconds: 5_000_000) }
        for _ in 0..<400 where MockURLProtocol.requests(path: challengePath).count < 2 { try await Task.sleep(nanoseconds: 5_000_000) }
        let held = a.currentSchedule
        XCTAssertEqual(held.nextAttemptAt, clock.now.addingTimeInterval(3600))
        XCTAssertEqual(held.verifiedUserId, verdict.verifiedUserId)
        XCTAssertEqual(held.lifetime, verdict.lifetime)
        XCTAssertEqual(held.failures, verdict.failures)
        gate.open()
        let outcome = await running.value
        XCTAssertEqual(outcome, .verdict(.passed))
        XCTAssertNotEqual(a.currentSchedule.nextAttemptAt, clock.now.addingTimeInterval(3600), "the outcome replaced the hold")
    }

    func testAttestorsInOneProcessShareTheSavedSchedule() async throws {
        let first = try attestor()
        let second = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        let outcome = await first.attempt()
        XCTAssertEqual(outcome, .verdict(.passed))
        let again = await second.attempt()
        XCTAssertEqual(again, .notDue, "the second attestor reads the verdict the first one saved")
        XCTAssertEqual(second.currentSchedule, first.currentSchedule)
    }

    // MARK: Re-keying

    func testServerUnknownKeyReKeysAndAttests() async throws {
        keys.saveKey(AttestationKey(keyId: "k0", attested: true))
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce2))
        MockURLProtocol.respond(path: attestPath, 409, json: errorJSON("attestation_key_unknown"))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .verdict(.passed))
        XCTAssertEqual(fake.calls, ["generateAssertion:k0", "generateKey", "attestKey:k1"])
        XCTAssertEqual(MockURLProtocol.requests(path: challengePath).count, 2, "the first nonce was spent")
        let last = try XCTUnwrap(MockURLProtocol.requests(path: attestPath).last?.json)
        XCTAssertEqual(last["keyId"] as? String, "k1")
        XCTAssertNotNil(last["attestation"])
        XCTAssertEqual(keys.loadKey(), AttestationKey(keyId: "k1", attested: true))
    }

    func testServerUnknownKeyReKeysOnlyOnce() async throws {
        keys.saveKey(AttestationKey(keyId: "k0", attested: true))
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 409, json: errorJSON("attestation_key_unknown"))
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .backedOff("attestation_key_unknown", 3600))
        XCTAssertEqual(fake.calls, ["generateAssertion:k0", "generateKey", "attestKey:k1"])
        XCTAssertNil(keys.loadKey(), "discarded again; the next attempt starts fresh")
    }

    func testAppleInvalidKeyReKeysWithTheSameNonce() async throws {
        keys.saveKey(AttestationKey(keyId: "k0", attested: true))
        fake.assertionErrors = [.invalidKey]
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .verdict(.passed))
        XCTAssertEqual(fake.calls, ["generateAssertion:k0", "generateKey", "attestKey:k1"])
        XCTAssertEqual(MockURLProtocol.requests(path: challengePath).count, 1, "the nonce was never sent, so it is reused")
        XCTAssertEqual(MockURLProtocol.requests(path: attestPath).first?.json?["nonce"] as? String, nonce1)
        XCTAssertEqual(keys.loadKey(), AttestationKey(keyId: "k1", attested: true))
    }

    func testAppleInvalidKeyReKeysOnlyOnce() async throws {
        keys.saveKey(AttestationKey(keyId: "k0", attested: true))
        fake.assertionErrors = [.invalidKey]
        fake.attestErrors = [.invalidKey]
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .backedOff("app_attest_invalid_key", 3600))
        XCTAssertEqual(fake.calls, ["generateAssertion:k0", "generateKey", "attestKey:k1"])
        XCTAssertTrue(MockURLProtocol.requests(path: attestPath).isEmpty)
        XCTAssertNil(keys.loadKey())
    }

    // MARK: Unsupported and off

    func testUnsupportedDevicesSkipSilently() async throws {
        fake.supported = false
        let c = try client()
        let a = try XCTUnwrap(c.attestor)
        let outcome = await a.attempt()
        XCTAssertEqual(outcome, .unsupported)
        c.attestIfDue()
        _ = await a.waitUntilIdle()
        XCTAssertTrue(MockURLProtocol.requests.isEmpty)
        XCTAssertTrue(fake.calls.isEmpty)
    }

    func testAppleUnsupportedErrorStopsForTheSession() async throws {
        fake.generateErrors = [.unsupported]
        let a = try attestor()
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        let first = await a.attempt()
        XCTAssertEqual(first, .unsupported)
        let second = await a.attempt()
        XCTAssertEqual(second, .unsupported)
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
    }

    func testOffByDefault() async throws {
        let provider = FakeLocationProvider()
        provider.nextFix = .success(fix(at: clock.now))
        let c = try makeClient(provider: provider, store: store, clock: clock, appAttest: fake, keyStore: keys)
        XCTAssertNil(c.attestor)
        MockURLProtocol.respond(200, json: trackResponseJSON)
        c.setUserId("u1")
        c.attestIfDue()
        _ = try await c.trackOnce()
        XCTAssertEqual(MockURLProtocol.requests.map { $0.request.url?.path }, ["/v1/track"])
        XCTAssertTrue(fake.calls.isEmpty)
    }

    func testNoProviderMeansNoAttestor() throws {
        let c = try makeClient(store: store, clock: clock, attestation: true)
        XCTAssertNil(c.attestor)
    }

    // MARK: Never blocks tracking

    /// Waits until the background attempt has its nonce and key and sits in `attestKey` behind the gate.
    func waitUntilParkedInAppAttest(file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if MockURLProtocol.requests(path: challengePath).count == 1, fake.calls == ["generateKey"] { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("attestation never reached App Attest", file: file, line: line)
    }

    func testTrackingIsNeverBlockedByAttestation() async throws {
        let gate = Gate()
        fake.gate = gate
        let provider = FakeLocationProvider()
        provider.nextFix = .success(fix(at: clock.now))
        let c = try client(provider: provider)
        let a = try XCTUnwrap(c.attestor)
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        MockURLProtocol.respond(path: "/v1/track", 200, json: trackResponseJSON)

        c.attestIfDue()
        try await waitUntilParkedInAppAttest()
        // Attestation is now stuck inside App Attest; tracking goes out regardless.
        let result = try await c.trackOnce()
        XCTAssertEqual(result.user?.userId, "courier-118")
        let result2 = try await c.trackOnce()
        XCTAssertEqual(result2.events.count, 2)
        XCTAssertEqual(MockURLProtocol.requests(path: "/v1/track").count, 2)
        XCTAssertTrue(MockURLProtocol.requests(path: attestPath).isEmpty)
        XCTAssertEqual(MockURLProtocol.requests(path: challengePath).count, 1, "track calls don't start a second attempt")

        gate.open()
        let outcome = await a.waitUntilIdle()
        XCTAssertEqual(outcome, .verdict(.passed))
        XCTAssertEqual(MockURLProtocol.requests(path: attestPath).count, 1)
    }

    func testBackgroundTrackingKicksAttestationWithoutWaiting() async throws {
        let gate = Gate()
        fake.gate = gate
        let provider = FakeLocationProvider()
        let c = try client(provider: provider)
        let a = try XCTUnwrap(c.attestor)
        MockURLProtocol.respond(path: challengePath, 200, json: challengeJSON(nonce1))
        MockURLProtocol.respond(path: attestPath, 200, json: verdictJSON("passed", expiresAt: clock.now.addingTimeInterval(86_400)))
        MockURLProtocol.respond(path: "/v1/track", 200, json: trackResponseJSON)

        let stream = c.broadcaster.stream()
        var iterator = stream.makeAsyncIterator()
        try c.startTracking(options: .continuous)
        c.attestIfDue()
        try await waitUntilParkedInAppAttest()
        provider.onFix?(fix(at: clock.now))
        let next = await iterator.next()
        guard case .location(let update)? = next else {
            return XCTFail("expected a location update, got \(String(describing: next))")
        }
        XCTAssertEqual(update.status, .sent)
        c.stopTracking()
        XCTAssertEqual(MockURLProtocol.requests(path: "/v1/track").count, 1)
        XCTAssertTrue(MockURLProtocol.requests(path: attestPath).isEmpty, "attestation still waiting")

        gate.open()
        let outcome = await a.waitUntilIdle()
        XCTAssertEqual(outcome, .verdict(.passed))
    }

    // MARK: clientDataHash

    func testSHA256() {
        func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(hex(SHA256Digest.portable(Data())), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(hex(SHA256Digest.portable(Data("abc".utf8))), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(
            hex(SHA256Digest.portable(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        )
        for length in [1, 43, 55, 56, 63, 64, 65, 119, 128, 1000] {
            let data = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
            XCTAssertEqual(SHA256Digest.portable(data), SHA256Digest.hash(data), "length \(length)")
        }
        XCTAssertEqual(SHA256Digest.hash(Data(nonce1.utf8)).count, 32)
    }
}

final class TimeZoneTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    func trackClient(timeZone: @escaping () -> String?, provider: FakeLocationProvider, clock: TestClock) throws -> MapSocketClient {
        let c = try makeClient(provider: provider, clock: clock, timeZone: timeZone)
        c.setUserId("u1")
        return c
    }

    func testTimeZoneIsInEveryTrackBody() async throws {
        let clock = TestClock()
        let provider = FakeLocationProvider()
        provider.nextFix = .success(fix(at: clock.now))
        let c = try trackClient(timeZone: { "Asia/Kolkata" }, provider: provider, clock: clock)
        MockURLProtocol.respond(200, json: trackResponseJSON)
        _ = try await c.trackOnce()
        XCTAssertEqual(MockURLProtocol.requests.last?.json?["timeZone"] as? String, "Asia/Kolkata")

        // Background tracking too.
        let stream = c.broadcaster.stream()
        var iterator = stream.makeAsyncIterator()
        try c.startTracking(options: .continuous)
        clock.advance(60)
        provider.onFix?(fix(38.72, -9.15, at: clock.now))
        let next = await iterator.next()
        guard case .location(let update)? = next else {
            return XCTFail("expected a location update, got \(String(describing: next))")
        }
        XCTAssertEqual(update.status, .sent)
        c.stopTracking()
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
        XCTAssertEqual(MockURLProtocol.requests.last?.json?["timeZone"] as? String, "Asia/Kolkata")
    }

    func testDefaultSourceIsTheDeviceZone() {
        XCTAssertEqual(MapSocketClient.deviceTimeZone(), TimeZone.autoupdatingCurrent.identifier)
        XCTAssertFalse((MapSocketClient.deviceTimeZone() ?? "").isEmpty)
    }

    func testLeftOutWhenUnknown() async throws {
        let clock = TestClock()
        let provider = FakeLocationProvider()
        provider.nextFix = .success(fix(at: clock.now))
        let c = try trackClient(timeZone: { nil }, provider: provider, clock: clock)
        MockURLProtocol.respond(200, json: trackResponseJSON)
        _ = try await c.trackOnce()
        XCTAssertNil(MockURLProtocol.requests.last?.json?["timeZone"])
        func made(_ tz: String) -> String? {
            TrackRequest.make(fix: fix(at: clock.now), userId: "u", stopped: false, foreground: true, deviceId: nil,
                              description: nil, metadata: nil, device: testDevice, timeZone: tz).timeZone
        }
        XCTAssertNil(made(""))
        XCTAssertNil(made(String(repeating: "x", count: 65)), "the API rejects more than 64 characters")
        XCTAssertEqual(made(String(repeating: "x", count: 64)), String(repeating: "x", count: 64))
        XCTAssertEqual(made("America/Argentina/ComodRivadavia"), "America/Argentina/ComodRivadavia")
    }

    func testOldQueueEntriesWithoutTimeZoneStillDecode() throws {
        let json = #"[{"id":"a","body":{"userId":"u1","latitude":1,"longitude":2,"recordedAt":"2026-12-24T10:00:00.000Z"}}]"#
        let storage = InMemoryQueueStorage(data: Data(json.utf8))
        let queue = TrackQueue(storage: storage)
        XCTAssertEqual(queue.count, 1)
        XCTAssertNil(queue.first?.body.timeZone)
    }
}

final class FraudResponseTests: XCTestCase {
    func testDecodesUserFraudDevice() throws {
        let json = """
        { "user": { "userId": "u1", "fraud": { "passed": true, "device": { "platform": "ios", "verdict": "passed",
          "attestedAt": "2026-12-24T10:00:00Z", "expiresAt": "2026-12-31T10:00:00Z" } } }, "events": [] }
        """
        let result = try JSONDecoder().decode(TrackResult.self, from: Data(json.utf8))
        XCTAssertEqual(result.user?.fraud?.passed, true)
        let device = try XCTUnwrap(result.user?.fraud?.device)
        XCTAssertEqual(device.platform, "ios")
        XCTAssertEqual(device.verdict, .passed)
        XCTAssertEqual(device.attestedAt, "2026-12-24T10:00:00Z")
        XCTAssertEqual(device.expiresAt, "2026-12-31T10:00:00Z")
    }

    /// A track response to a publishable key: `user.fraud` is only `{ passed, device }`, and the user has `recordedAt`.
    func testDecodesThePublishableKeyFraudObject() throws {
        let json = """
        { "user": { "userId": "u1", "recordedAt": "2026-12-25T09:59:58.000Z", "lastSeenAt": "2026-12-25T10:00:00.000Z",
          "fraud": { "passed": false, "device": null } }, "events": [{ "id": "e1", "type": "user.failed_fraud_check",
          "userId": "u1" }], "geofences": [] }
        """
        let result = try JSONDecoder().decode(TrackResult.self, from: Data(json.utf8))
        XCTAssertEqual(result.user?.fraud, UserFraud(passed: false, device: nil))
        XCTAssertEqual(result.user?.recordedAt, "2026-12-25T09:59:58.000Z")
        XCTAssertEqual(result.user?.lastSeenAt, "2026-12-25T10:00:00.000Z")
        XCTAssertEqual(result.events.count, 1)
        let passedOnly = try JSONDecoder().decode(TrackResult.self, from: Data(#"{"user":{"userId":"u1","fraud":{"passed":true}}}"#.utf8))
        XCTAssertEqual(passedOnly.user?.fraud, UserFraud(passed: true, device: nil))
    }

    /// The whole object (secret key, webhooks) still decodes: the fields the SDK doesn't model are ignored.
    func testIgnoresTheSecretKeyFraudFields() throws {
        let json = """
        { "user": { "userId": "u1", "fraud": { "passed": false, "bypassed": false, "blocked": true,
          "blockedUntil": null, "mocked": false, "jumped": true, "inaccurate": false, "countryNotAllowed": false,
          "failureReasons": ["fraud_jumped_single_device"], "score": 70, "level": "high",
          "signals": [{ "code": "fraud_jumped_single_device", "weight": 70, "data": { "speedKmh": 4200 } }],
          "network": null, "device": null, "lastMockedAt": null, "lastJumpedAt": "2026-12-25T10:00:00Z",
          "lastInaccurateAt": null } } }
        """
        let result = try JSONDecoder().decode(TrackResult.self, from: Data(json.utf8))
        XCTAssertEqual(result.user?.fraud, UserFraud(passed: false, device: nil))
        XCTAssertNil(result.user?.recordedAt)
    }

    /// `user.fraud` is on every track response: odd shapes in it must never fail the response.
    func testMissingNullOrMistypedFraudFieldsNeverFailTheResponse() throws {
        func fraud(_ json: String) throws -> UserFraud? {
            try JSONDecoder().decode(TrackResult.self, from: Data(#"{"user":{"userId":"u1","fraud":\#(json)}}"#.utf8)).user?.fraud
        }
        XCTAssertEqual(try fraud(#"{"device":{"platform":"ios"}}"#)?.device?.verdict, .unknown, "missing verdict")
        XCTAssertEqual(try fraud(#"{"device":{"platform":"ios","verdict":null}}"#)?.device?.verdict, .unknown, "null verdict")
        XCTAssertEqual(try fraud(#"{"device":{"verdict":"expired"}}"#)?.device?.verdict, .other("expired"))
        XCTAssertEqual(try fraud(#"{"device":{"verdict":7,"platform":1,"attestedAt":false}}"#)?.device,
                       DeviceAttestation(platform: nil, verdict: .unknown, attestedAt: nil, expiresAt: nil))
        XCTAssertEqual(try fraud(#"{"passed":"yes","device":"ios"}"#), UserFraud(passed: nil, device: nil))
        XCTAssertEqual(try fraud(#""blocked""#), UserFraud(passed: nil, device: nil))
        let full = try fraud(#"{"passed":true,"device":{"platform":"ios","verdict":"passed","expiresAt":"2027-01-03T00:00:00Z"}}"#)
        XCTAssertEqual(full, UserFraud(passed: true, device: DeviceAttestation(platform: "ios", verdict: .passed, attestedAt: nil,
                                                                               expiresAt: "2027-01-03T00:00:00Z")))
        // Encodes back to the same fields (queued results and logs).
        let again = try JSONDecoder().decode(UserFraud.self, from: JSONEncoder().encode(full))
        XCTAssertEqual(again, full)
    }

    func testToleratesNullsAndNewVerdicts() throws {
        let none = try JSONDecoder().decode(TrackResult.self, from: Data(#"{"user":{"userId":"u1","fraud":{"device":null}}}"#.utf8))
        XCTAssertNotNil(none.user?.fraud)
        XCTAssertNil(none.user?.fraud?.device)
        let absent = try JSONDecoder().decode(TrackResult.self, from: Data(#"{"user":{"userId":"u1"}}"#.utf8))
        XCTAssertNil(absent.user?.fraud)
        let newer = try JSONDecoder().decode(
            TrackResult.self,
            from: Data(#"{"user":{"userId":"u1","fraud":{"device":{"platform":"ios","verdict":"revoked","attestedAt":null,"expiresAt":null}}}}"#.utf8)
        )
        XCTAssertEqual(newer.user?.fraud?.device?.verdict, .other("revoked"))
        XCTAssertEqual(AttestationVerdict(rawValue: "unknown"), .unknown)
    }
}
