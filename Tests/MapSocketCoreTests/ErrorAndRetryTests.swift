import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import MapSocketCore

final class ErrorMappingTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    private func contextError(_ client: MapSocketClient) async -> Error? {
        do {
            _ = try await client.getContext(latitude: 1, longitude: 2)
            return nil
        } catch {
            return error
        }
    }

    func testApiErrorBodyIsMapped() async throws {
        let client = try makeClient()
        MockURLProtocol.respond(402, json: #"{ "error": { "code": "plan_limit", "message": "Over the plan's geofence limit." } }"#)
        let error = await contextError(client)
        assertMapSocketError(error, status: 402, code: "plan_limit")
        XCTAssertEqual((error as? MapSocketError)?.message, "Over the plan's geofence limit.")
        XCTAssertNil((error as? MapSocketError)?.retryAfter)
        XCTAssertEqual(MockURLProtocol.requests.count, 1, "4xx is never retried")
    }

    func testStatusCodesWithoutBody() {
        let cases: [(Int, String)] = [
            (400, "invalid_request"), (401, "invalid_key"), (402, "plan_limit"), (403, "forbidden"),
            (404, "not_found"), (429, "rate_limited"), (500, "server_error"), (503, "server_error"), (418, "http_error"),
        ]
        for (status, code) in cases {
            let e = MapSocketError.fromResponse(status: status, data: Data(), retryAfterHeader: nil)
            XCTAssertEqual(e.status, status)
            XCTAssertEqual(e.code, code, "status \(status)")
            XCTAssertEqual(e.message, "HTTP \(status)")
        }
        let html = MapSocketError.fromResponse(status: 502, data: Data("Bad gateway".utf8), retryAfterHeader: nil)
        XCTAssertEqual(html.code, "server_error")
        XCTAssertEqual(html.message, "Bad gateway")
    }

    func testForbiddenCodesAndQuota() {
        let secret = MapSocketError.fromResponse(
            status: 403,
            data: Data(#"{"error":{"code":"secret_key_required","message":"needs sk"}}"#.utf8),
            retryAfterHeader: nil
        )
        XCTAssertEqual(secret.code, "secret_key_required")
        XCTAssertFalse(secret.isRetryable)

        let quota = MapSocketError.fromResponse(
            status: 429,
            data: Data(#"{"error":{"code":"monthly_quota_exceeded","message":"Used up"}}"#.utf8),
            retryAfterHeader: nil
        )
        XCTAssertEqual(quota.code, "monthly_quota_exceeded")
        XCTAssertFalse(quota.isRetryable)
    }

    func testRetryAfterParsing() {
        XCTAssertEqual(MapSocketError.parseRetryAfter("7"), 7)
        XCTAssertEqual(MapSocketError.parseRetryAfter(" 2.5 "), 2.5)
        XCTAssertNil(MapSocketError.parseRetryAfter(nil))
        XCTAssertNil(MapSocketError.parseRetryAfter("soon"))
        let now = Date(timeIntervalSince1970: 1_800_000_000) // Fri, 15 Jan 2027 08:00:00 GMT
        XCTAssertEqual(MapSocketError.parseRetryAfter("Fri, 15 Jan 2027 08:00:30 GMT", now: now), 30)

        let e = MapSocketError.fromResponse(
            status: 429,
            data: Data(#"{"error":{"code":"rate_limited","message":"Too many requests for this key. Retry in 7s."}}"#.utf8),
            retryAfterHeader: "7"
        )
        XCTAssertEqual(e.retryAfter, 7)
        XCTAssertTrue(e.isRetryable)
    }

    func testTransportErrors() async throws {
        XCTAssertEqual(MapSocketError.fromTransport(URLError(.notConnectedToInternet)).code, "network_error")
        XCTAssertEqual(MapSocketError.fromTransport(URLError(.timedOut)).code, "network_error")
        XCTAssertTrue(MapSocketError.fromTransport(URLError(.timedOut)).isRetryable)
        XCTAssertEqual(MapSocketError.fromTransport(URLError(.cancelled)).code, "cancelled")
        XCTAssertFalse(MapSocketError.fromTransport(URLError(.cancelled)).isRetryable)

        let client = try makeClient()
        MockURLProtocol.fail(.notConnectedToInternet)
        let error = await contextError(client)
        assertMapSocketError(error, status: 0, code: "network_error")
    }

    func testInvalidJSONIsInvalidResponse() async throws {
        let client = try makeClient()
        MockURLProtocol.respond(200, json: "not json")
        let error = await contextError(client)
        assertMapSocketError(error, status: 0, code: "invalid_response")
    }
}

final class RetryTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    private let okContext = #"{ "geofences": [] }"#

    func testServerErrorsAreRetriedWithBackoff() async throws {
        let sleeper = SleepRecorder()
        let client = try makeClient(sleeper: sleeper)
        MockURLProtocol.respond(503)
        MockURLProtocol.respond(502)
        MockURLProtocol.respond(200, json: okContext)
        _ = try await client.getContext(latitude: 1, longitude: 2)
        XCTAssertEqual(MockURLProtocol.requests.count, 3)
        XCTAssertEqual(sleeper.delays.count, 2)
        // Attempt 0: 0.25–0.5 s; attempt 1: 0.5–1 s.
        XCTAssertTrue((0.25...0.5).contains(sleeper.delays[0]), "\(sleeper.delays)")
        XCTAssertTrue((0.5...1.0).contains(sleeper.delays[1]), "\(sleeper.delays)")
    }

    func testGivesUpAfterThreeRetries() async throws {
        let sleeper = SleepRecorder()
        let client = try makeClient(sleeper: sleeper)
        MockURLProtocol.respond(504)
        do {
            _ = try await client.getContext(latitude: 1, longitude: 2)
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 504, code: "server_error")
        }
        XCTAssertEqual(MockURLProtocol.requests.count, 4, "1 attempt + 3 retries")
        XCTAssertEqual(sleeper.delays.count, 3)
    }

    func testRateLimitHonoursRetryAfter() async throws {
        let sleeper = SleepRecorder()
        let client = try makeClient(sleeper: sleeper)
        MockURLProtocol.respond(429, json: #"{"error":{"code":"rate_limited","message":"slow down"}}"#, headers: ["Retry-After": "2"])
        MockURLProtocol.respond(200, json: okContext)
        _ = try await client.getContext(latitude: 1, longitude: 2)
        XCTAssertEqual(sleeper.delays, [2])
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
    }

    func testRetryAfterLongerThanCapIsNotWaitedOut() async throws {
        let sleeper = SleepRecorder()
        let client = try makeClient(sleeper: sleeper)
        MockURLProtocol.respond(429, json: #"{"error":{"code":"rate_limited","message":"slow down"}}"#, headers: ["Retry-After": "3600"])
        do {
            _ = try await client.getContext(latitude: 1, longitude: 2)
            XCTFail("expected an error")
        } catch {
            assertMapSocketError(error, status: 429, code: "rate_limited")
            XCTAssertEqual((error as? MapSocketError)?.retryAfter, 3600)
        }
        XCTAssertTrue(sleeper.delays.isEmpty)
    }

    func testNoRetryOnOtherClientErrors() async throws {
        for (status, body) in [
            (400, #"{"error":{"code":"invalid_request","message":"bad"}}"#),
            (401, #"{"error":{"code":"invalid_key","message":"bad key"}}"#),
            (403, #"{"error":{"code":"origin_not_allowed","message":"no"}}"#),
            (429, #"{"error":{"code":"monthly_quota_exceeded","message":"used up"}}"#),
        ] {
            MockURLProtocol.reset()
            let sleeper = SleepRecorder()
            let client = try makeClient(sleeper: sleeper)
            MockURLProtocol.respond(status, json: body)
            do {
                _ = try await client.getContext(latitude: 1, longitude: 2)
                XCTFail("expected an error")
            } catch {
                XCTAssertEqual((error as? MapSocketError)?.status, status)
            }
            XCTAssertEqual(MockURLProtocol.requests.count, 1, "status \(status)")
            XCTAssertTrue(sleeper.delays.isEmpty)
        }
    }

    func testNetworkErrorsAreRetried() async throws {
        let sleeper = SleepRecorder()
        let client = try makeClient(sleeper: sleeper)
        MockURLProtocol.fail(.networkConnectionLost)
        MockURLProtocol.respond(200, json: okContext)
        _ = try await client.getContext(latitude: 1, longitude: 2)
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
        XCTAssertEqual(sleeper.delays.count, 1)
    }

    func testBackoffShape() {
        let policy = RetryPolicy()
        XCTAssertEqual(policy.delay(forAttempt: 0, retryAfter: nil, random: 0), 0.25)
        XCTAssertEqual(policy.delay(forAttempt: 0, retryAfter: nil, random: 1), 0.5)
        XCTAssertEqual(policy.delay(forAttempt: 2, retryAfter: nil, random: 1), 2)
        XCTAssertEqual(policy.delay(forAttempt: 20, retryAfter: nil, random: 1), 30, "capped at maxDelay")
        XCTAssertEqual(policy.delay(forAttempt: 2, retryAfter: 9, random: 0), 9, "Retry-After wins")
    }
}

final class KeyValidationTests: XCTestCase {
    func testSecretKeysAreRefused() {
        for key in ["sk_live_example", "  sk_live_example  ", "Bearer sk_live_example", "SK_LIVE_EXAMPLE"] {
            XCTAssertThrowsError(try makeClient(key: key), key) { error in
                assertMapSocketError(error, status: 0, code: "secret_key_not_allowed")
                XCTAssertEqual(
                    (error as? MapSocketError)?.message,
                    "Secret keys must never ship in apps; use a publishable key (pk_live_…)"
                )
            }
        }
    }

    func testEmptyKeyIsRefused() {
        XCTAssertThrowsError(try makeClient(key: "  ")) { error in
            assertMapSocketError(error, status: 0, code: "invalid_key")
        }
    }

    func testPublishableKeyIsAcceptedAndTrimmed() async throws {
        MockURLProtocol.reset()
        XCTAssertEqual(try KeyValidator.validatePublishableKey(" Bearer pk_live_example "), "pk_live_example")
        let client = try makeClient(key: "Bearer pk_live_example")
        MockURLProtocol.respond(200, json: #"{ "geofences": [] }"#)
        _ = try await client.getContext(latitude: 1, longitude: 2)
        XCTAssertEqual(MockURLProtocol.requests.first?.request.value(forHTTPHeaderField: "Authorization"), "pk_live_example")
    }
}
