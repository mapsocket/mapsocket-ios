import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import MapSocketCore

/// Serves stubbed responses, in order (the last one repeats), and records every request with its body.
final class MockURLProtocol: URLProtocol {
    struct Stub {
        var status: Int = 200
        var headers: [String: String] = ["Content-Type": "application/json"]
        var body: Data = Data("{}".utf8)
        var error: URLError?
    }

    struct Recorded {
        let request: URLRequest
        let body: Data?

        var json: [String: Any]? {
            guard let body = body else { return nil }
            return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        }

        var query: [String: String] {
            guard let url = request.url, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
                return [:]
            }
            var out: [String: String] = [:]
            for item in items {
                out[item.name] = item.value ?? ""
            }
            return out
        }
    }

    private static let lock = NSLock()
    private static var stubs: [Stub] = []
    private static var pathStubs: [String: [Stub]] = [:]
    private static var recorded: [Recorded] = []

    static func reset() {
        lock.lock()
        stubs = []
        pathStubs = [:]
        recorded = []
        lock.unlock()
    }

    /// Stubs for one path (e.g. `/v1/fraud/challenge`), served in order (the last one repeats). Checked before the
    /// shared stubs, so track and attestation calls can interleave.
    static func respond(path: String, _ status: Int, json: String = "{}", headers: [String: String] = [:]) {
        var h = ["Content-Type": "application/json"]
        for (k, v) in headers {
            h[k] = v
        }
        lock.lock()
        pathStubs[path, default: []].append(Stub(status: status, headers: h, body: Data(json.utf8), error: nil))
        lock.unlock()
    }

    static func requests(path: String) -> [Recorded] {
        requests.filter { $0.request.url?.path == path }
    }

    static func respond(_ status: Int, json: String = "{}", headers: [String: String] = [:]) {
        var h = ["Content-Type": "application/json"]
        for (k, v) in headers {
            h[k] = v
        }
        lock.lock()
        stubs.append(Stub(status: status, headers: h, body: Data(json.utf8), error: nil))
        lock.unlock()
    }

    static func fail(_ code: URLError.Code) {
        lock.lock()
        stubs.append(Stub(error: URLError(code)))
        lock.unlock()
    }

    static var requests: [Recorded] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = Self.readBody(request)
        Self.lock.lock()
        Self.recorded.append(Recorded(request: request, body: body))
        let stub: Stub
        let path = request.url?.path ?? ""
        if var forPath = Self.pathStubs[path], !forPath.isEmpty {
            stub = forPath.count > 1 ? forPath.removeFirst() : forPath[0]
            Self.pathStubs[path] = forPath
        } else if Self.stubs.count > 1 {
            stub = Self.stubs.removeFirst()
        } else {
            stub = Self.stubs.first ?? Stub()
        }
        Self.lock.unlock()

        if let error = stub.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }
}

/// A location provider that hands out whatever fix the test sets.
final class FakeLocationProvider: LocationProvider {
    var permissionStatus: PermissionStatus = .background
    var isInForeground = true
    var nextFix: Result<LocationFix, MapSocketError> = .failure(MapSocketError(status: 0, code: "location_unavailable", message: "none"))
    var started: TrackingOptions?
    var stationaryCalls: [Bool] = []
    var onFix: ((LocationFix) -> Void)?

    func requestPermissions(background: Bool, completion: @escaping (PermissionStatus) -> Void) {
        completion(permissionStatus)
    }

    func requestLocation(accuracy: TrackingOptions.Accuracy, completion: @escaping (Result<LocationFix, MapSocketError>) -> Void) {
        completion(nextFix)
    }

    func startUpdates(options: TrackingOptions, onFix: @escaping (LocationFix) -> Void, onError: @escaping (MapSocketError) -> Void) {
        started = options
        self.onFix = onFix
    }

    func stopUpdates() {
        started = nil
        onFix = nil
    }

    func setStationary(_ stationary: Bool, near fix: LocationFix?) {
        stationaryCalls.append(stationary)
    }
}

/// Records sleeps instead of sleeping.
final class SleepRecorder {
    private let lock = NSLock()
    private var _delays: [TimeInterval] = []

    var delays: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return _delays
    }

    func sleep(_ seconds: TimeInterval) async throws {
        lock.lock()
        _delays.append(seconds)
        lock.unlock()
    }
}

/// A clock tests move by hand.
final class TestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)

    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }
}

let testBaseUrl = URL(string: "https://api.mapsocket.test")!

let testDevice = DeviceInfo(deviceType: "iOS", deviceOS: "17.2.0", deviceMake: "Apple", deviceModel: "iPhone15,2")

func makeClient(
    key: String = "pk_live_example",
    provider: FakeLocationProvider = FakeLocationProvider(),
    store: KeyValueStore = InMemoryStore(),
    queueStorage: QueueStorage = InMemoryQueueStorage(),
    sleeper: SleepRecorder = SleepRecorder(),
    clock: TestClock = TestClock(),
    broadcaster: EventBroadcaster = EventBroadcaster(callbackQueue: DispatchQueue(label: "test.callbacks")),
    timeZone: @escaping () -> String? = { "Europe/Lisbon" },
    attestation: Bool = false,
    appAttest: AppAttestProvider? = nil,
    keyStore: AttestationKeyStore? = nil
) throws -> MapSocketClient {
    try MapSocketClient(
        publishableKey: key,
        options: MapSocketOptions(baseUrl: testBaseUrl, logLevel: .none, attestation: attestation),
        locationProvider: provider,
        store: store,
        queueStorage: queueStorage,
        urlSession: MockURLProtocol.session(),
        deviceInfo: testDevice,
        broadcaster: broadcaster,
        retryPolicy: .default,
        sleeper: { try await sleeper.sleep($0) },
        now: { clock.now },
        timeZone: timeZone,
        appAttestProvider: appAttest,
        attestationKeyStore: keyStore
    )
}

func fix(
    _ lat: Double = 38.7102,
    _ lng: Double = -9.1404,
    accuracy: Double = 12,
    at date: Date,
    speed: Double? = nil,
    simulated: Bool? = nil,
    course: Double? = nil
) -> LocationFix {
    LocationFix(
        latitude: lat,
        longitude: lng,
        accuracy: accuracy,
        timestamp: date,
        speed: speed,
        isSimulated: simulated,
        course: course
    )
}

/// The OpenAPI example response for POST /v1/track, plus an event type the SDK doesn't know yet.
let trackResponseJSON = """
{
  "user": { "userId": "courier-118", "geofenceIds": ["9c1e5a40"], "stopped": false },
  "events": [
    {
      "id": "8d6c2b1e", "type": "user.entered_geofence", "userId": "courier-118",
      "geofence": { "id": "9c1e5a40", "tag": "store", "externalId": "lisbon-chiado", "description": "Chiado store" },
      "location": { "type": "Point", "coordinates": [-9.1404, 38.7102] },
      "accuracy": 12, "confidence": 3, "createdAt": "2026-11-17T10:42:05Z"
    },
    { "id": "e2", "type": "user.teleported", "userId": "courier-118", "createdAt": "2026-11-17T10:42:05Z" }
  ],
  "geofences": [ { "id": "9c1e5a40", "type": "circle", "tag": "store", "externalId": "lisbon-chiado", "radius": 50 } ],
  "place": null,
  "country": { "type": "country", "code": "PT", "name": "Portugal", "flag": "🇵🇹", "allowed": true },
  "state": null
}
"""

func assertMapSocketError(
    _ error: Error?,
    status: Int,
    code: String,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let e = error as? MapSocketError else {
        XCTFail("Expected MapSocketError, got \(String(describing: error))", file: file, line: line)
        return
    }
    XCTAssertEqual(e.status, status, file: file, line: line)
    XCTAssertEqual(e.code, code, file: file, line: line)
}
