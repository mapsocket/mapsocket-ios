import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Automatic retries: at most `maxRetries` extra attempts, exponential backoff with jitter, `Retry-After` honoured.
/// Only for errors where ``MapSocketError/isRetryable`` is true.
public struct RetryPolicy: Equatable {
    public var maxRetries: Int
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    /// A `Retry-After` longer than this isn't waited out: the error is returned instead.
    public var maxRetryAfter: TimeInterval

    public init(maxRetries: Int = 3, baseDelay: TimeInterval = 0.5, maxDelay: TimeInterval = 30, maxRetryAfter: TimeInterval = 60) {
        self.maxRetries = maxRetries
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.maxRetryAfter = maxRetryAfter
    }

    public static let `default` = RetryPolicy()

    /// Delay before retry number `attempt + 1` (attempt 0 is the first retry). `random` in 0...1 picks the jitter:
    /// the delay is between half and all of `baseDelay * 2^attempt` (capped at `maxDelay`).
    public func delay(forAttempt attempt: Int, retryAfter: TimeInterval?, random: Double = Double.random(in: 0...1)) -> TimeInterval {
        if let retryAfter = retryAfter, retryAfter >= 0 {
            return retryAfter
        }
        let exp = min(maxDelay, baseDelay * pow(2, Double(max(0, attempt))))
        let r = min(1, max(0, random))
        return exp / 2 + exp / 2 * r
    }
}

/// HTTP layer: builds requests, maps errors, retries. Internal; the public surface is `MapSocketClient`.
final class APIClient {
    let publishableKey: String
    let baseUrl: URL
    let timeout: TimeInterval
    let userAgent: String
    let session: URLSession
    let retryPolicy: RetryPolicy
    let sleeper: (TimeInterval) async throws -> Void
    let logger: MapSocketLogger

    init(
        publishableKey: String,
        options: MapSocketOptions,
        session: URLSession?,
        retryPolicy: RetryPolicy = .default,
        sleeper: @escaping (TimeInterval) async throws -> Void,
        logger: MapSocketLogger
    ) {
        self.publishableKey = publishableKey
        self.baseUrl = options.baseUrl
        self.timeout = options.timeout
        self.userAgent = options.userAgent ?? MapSocketVersion.userAgent
        if let session = session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = options.timeout
            self.session = URLSession(configuration: config)
        }
        self.retryPolicy = retryPolicy
        self.sleeper = sleeper
        self.logger = logger
    }

    // MARK: Endpoints

    func track(_ body: TrackRequest) async throws -> TrackResult {
        try await send(method: "POST", path: "/track", body: try encode(body))
    }

    func context(latitude: Double, longitude: Double) async throws -> ContextResult {
        try await send(method: "GET", path: "/context", query: [
            URLQueryItem(name: "coordinates", value: Self.pair(latitude, longitude)),
        ])
    }

    func searchPlaces(
        latitude: Double,
        longitude: Double,
        radius: Double?,
        limit: Int?,
        chains: [String]?,
        categories: [String]?
    ) async throws -> [Place] {
        var query = [URLQueryItem(name: "near", value: Self.pair(latitude, longitude))]
        if let radius = radius {
            query.append(URLQueryItem(name: "radius", value: Self.number(radius)))
        }
        if let limit = limit {
            query.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        if let chains = chains, !chains.isEmpty {
            query.append(URLQueryItem(name: "chains", value: chains.joined(separator: ",")))
        }
        if let categories = categories, !categories.isEmpty {
            query.append(URLQueryItem(name: "categories", value: categories.joined(separator: ",")))
        }
        let response: PlacesResponse = try await send(method: "GET", path: "/search/places", query: query)
        return response.places
    }

    func elevation(points: [Coordinate], units: ElevationUnits) async throws -> ElevationResult {
        let locations = points.map { Self.pair($0.latitude, $0.longitude) }.joined(separator: "|")
        return try await send(method: "GET", path: "/elevation", query: [
            URLQueryItem(name: "locations", value: locations),
            URLQueryItem(name: "units", value: units.rawValue),
        ])
    }

    func elevationProfile(_ body: ElevationProfileBody) async throws -> ElevationProfile {
        try await send(method: "POST", path: "/elevation/profile", body: try encode(body))
    }

    func searchGeofences(
        latitude: Double,
        longitude: Double,
        radius: Double?,
        tags: [String]?,
        limit: Int?
    ) async throws -> [Geofence] {
        var query = [URLQueryItem(name: "near", value: Self.pair(latitude, longitude))]
        if let radius = radius {
            query.append(URLQueryItem(name: "radius", value: Self.number(radius)))
        }
        if let tags = tags, !tags.isEmpty {
            query.append(URLQueryItem(name: "tags", value: tags.joined(separator: ",")))
        }
        if let limit = limit {
            query.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        let response: GeofencesResponse = try await send(method: "GET", path: "/search/geofences", query: query)
        return response.geofences
    }

    func checkPoints(_ body: CheckPointsBody) async throws -> [PointCheckResult] {
        let response: PointCheckResponse = try await send(method: "POST", path: "/geofences/check", body: try encode(body))
        return response.results
    }

    func checkGeofence(tag: String, externalId: String, latitude: Double, longitude: Double) async throws -> GeofenceCheckResult {
        try await send(
            method: "GET",
            path: "/geofences/" + Self.pathSegment(tag) + "/" + Self.pathSegment(externalId) + "/check",
            query: [URLQueryItem(name: "coordinates", value: Self.pair(latitude, longitude))]
        )
    }

    func createTrip(_ body: CreateTripBody) async throws -> TripResult {
        try await send(method: "POST", path: "/trips", body: try encode(body))
    }

    func updateTrip(id: String, body: UpdateTripBody) async throws -> TripResult {
        try await send(method: "PATCH", path: "/trips/" + Self.pathSegment(id), body: try encode(body))
    }

    /// `POST /v1/fraud/challenge`. One attempt: the attestor schedules its own backoff.
    func fraudChallenge(_ body: AttestationChallengeBody) async throws -> AttestationChallenge {
        try await send(method: "POST", path: "/fraud/challenge", body: try encode(body), retries: false)
    }

    /// `POST /v1/fraud/attest`. One attempt: the attestor schedules its own backoff.
    func fraudAttest(_ body: AttestationBody) async throws -> AttestationResult {
        try await send(method: "POST", path: "/fraud/attest", body: try encode(body), retries: false)
    }

    // MARK: Request building

    func makeRequest(method: String, path: String, query: [URLQueryItem] = [], body: Data? = nil) throws -> URLRequest {
        var base = baseUrl.absoluteString
        while base.hasSuffix("/") {
            base.removeLast()
        }
        guard var components = URLComponents(string: base + "/v1" + path) else {
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "Invalid URL: \(base)/v1\(path)")
        }
        if !query.isEmpty {
            components.queryItems = query
        }
        guard let url = components.url else {
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "Invalid URL: \(base)/v1\(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue(publishableKey, forHTTPHeaderField: "Authorization")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body = body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    func encode<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try JSONEncoder().encode(value)
        } catch {
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "Couldn't encode the request: \(error)")
        }
    }

    /// `latitude,longitude` without exponent notation (the API rejects `1e-05`).
    static func pair(_ latitude: Double, _ longitude: Double) -> String {
        number(latitude) + "," + number(longitude)
    }

    static func number(_ value: Double) -> String {
        var s = String(format: "%.7f", value)
        while s.hasSuffix("0") {
            s.removeLast()
        }
        if s.hasSuffix(".") {
            s.removeLast()
        }
        if s == "-0" {
            s = "0"
        }
        return s
    }

    static func pathSegment(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    // MARK: Sending

    func send<T: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        retries: Bool = true
    ) async throws -> T {
        let request = try makeRequest(method: method, path: path, query: query, body: body)
        let data = try await execute(request, retries: retries)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidResponse, message: "Unexpected response from \(path): \(error)")
        }
    }

    /// Sends with retries (unless `retries` is false); returns the body of a 2xx response or throws a `MapSocketError`.
    func execute(_ request: URLRequest, retries: Bool = true) async throws -> Data {
        var attempt = 0
        while true {
            let error: MapSocketError
            do {
                let (data, response) = try await performOnce(request)
                if (200..<300).contains(response.statusCode) {
                    return data
                }
                error = MapSocketError.fromResponse(
                    status: response.statusCode,
                    data: data,
                    retryAfterHeader: response.value(forHTTPHeaderField: "Retry-After")
                )
            } catch let e as MapSocketError {
                error = e
            }
            let tooLong = (error.retryAfter ?? 0) > retryPolicy.maxRetryAfter
            guard retries, error.isRetryable, attempt < retryPolicy.maxRetries, !tooLong else {
                logger.log(.debug, "\(request.httpMethod ?? "") \(request.url?.path ?? ""): \(error)")
                throw error
            }
            let delay = retryPolicy.delay(forAttempt: attempt, retryAfter: error.retryAfter)
            attempt += 1
            logger.log(.info, "\(error.code) on \(request.url?.path ?? ""); retry \(attempt) in \(String(format: "%.1f", delay)) s")
            try await sleeper(delay)
        }
    }

    private func performOnce(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) in
            let task = session.dataTask(with: request) { data, response, error in
                if let error = error {
                    continuation.resume(throwing: MapSocketError.fromTransport(error))
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    continuation.resume(throwing: MapSocketError(
                        status: 0,
                        code: MapSocketError.Code.invalidResponse,
                        message: "No HTTP response."
                    ))
                    return
                }
                continuation.resume(returning: (data ?? Data(), http))
            }
            task.resume()
        }
    }
}

struct CreateTripBody: Encodable, Equatable {
    let externalId: String
    let userId: String
    let mode: String?
    let destinationGeofenceTag: String?
    let destinationGeofenceExternalId: String?
    let approachingThreshold: Int?
    let scheduledArrivalAt: String?
    let metadata: [String: JSONValue]?

    init(options: TripOptions, userId: String) {
        externalId = options.externalId
        self.userId = userId
        mode = options.mode?.rawValue
        destinationGeofenceTag = options.destinationGeofenceTag
        destinationGeofenceExternalId = options.destinationGeofenceExternalId
        approachingThreshold = options.approachingThreshold
        scheduledArrivalAt = options.scheduledArrivalAt.map(ISO8601.string(from:))
        metadata = options.metadata
    }
}

struct UpdateTripBody: Encodable, Equatable {
    let status: String
    let mode: String?
    let destinationGeofenceTag: String?
    let destinationGeofenceExternalId: String?
    let approachingThreshold: Int?
    let scheduledArrivalAt: String?
    let metadata: [String: JSONValue]?

    init(update: TripUpdate) {
        status = update.status.rawValue
        mode = update.mode?.rawValue
        destinationGeofenceTag = update.destinationGeofenceTag
        destinationGeofenceExternalId = update.destinationGeofenceExternalId
        approachingThreshold = update.approachingThreshold
        scheduledArrivalAt = update.scheduledArrivalAt.map(ISO8601.string(from:))
        metadata = update.metadata
    }
}

/// `POST /v1/elevation/profile` body: `line` (GeoJSON LineString) or `polyline`, never both.
struct ElevationProfileBody: Encodable, Equatable {
    struct LineString: Encodable, Equatable {
        let type = "LineString"
        /// `[longitude, latitude]` positions.
        let coordinates: [[Double]]

        enum CodingKeys: String, CodingKey { case type, coordinates }
    }

    let line: LineString?
    let polyline: String?
    let precision: Int?
    let samples: Int?
    let spacing: Double?
    let units: String

    init(line: [Coordinate]?, polyline: String?, precision: Int?, sampling: ElevationProfileSampling?, units: ElevationUnits) {
        self.line = line.map { LineString(coordinates: $0.map { [$0.longitude, $0.latitude] }) }
        self.polyline = polyline
        self.precision = precision
        switch sampling {
        case .samples(let n)?:
            samples = n
            spacing = nil
        case .spacing(let m)?:
            samples = nil
            spacing = m
        case nil:
            samples = nil
            spacing = nil
        }
        self.units = units.rawValue
    }
}

/// `POST /v1/geofences/check` body.
struct CheckPointsBody: Encodable, Equatable {
    let points: [CheckPoint]
    let tag: String?
}

/// Console logging gated by `LogLevel`.
public struct MapSocketLogger {
    public var level: LogLevel

    public init(level: LogLevel) {
        self.level = level
    }

    public func log(_ messageLevel: LogLevel, _ message: @autoclosure () -> String) {
        guard messageLevel != .none, messageLevel <= level else { return }
        print("[MapSocket] \(message())")
    }
}
