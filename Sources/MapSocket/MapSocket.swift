#if canImport(MapSocketCore)
@_exported import MapSocketCore
#endif
import Foundation

/// MapSocket iOS SDK.
///
/// ```swift
/// try MapSocket.initialize(publishableKey: "pk_live_example")
/// MapSocket.setUserId("courier-118")
/// _ = await MapSocket.requestPermissions(background: true)
/// try MapSocket.startTracking(options: .responsive)
/// ```
///
/// Call `initialize` early in `application(_:didFinishLaunchingWithOptions:)`: when iOS relaunches the app for a
/// location event, that is what resumes tracking.
public enum MapSocket {
    private static let stateLock = NSLock()
    private static var client: MapSocketClient?
    private static let broadcaster = EventBroadcaster()

    private static func makeProvider() -> LocationProvider {
        #if os(iOS)
        return CoreLocationProvider.shared
        #else
        return UnavailableLocationProvider()
        #endif
    }

    private static let provider: LocationProvider = makeProvider()

    /// App Attest on iOS when `options.attestation` is on; nil elsewhere (skipped silently).
    private static func makeAttestation(_ options: MapSocketOptions) -> (AppAttestProvider, AttestationKeyStore)? {
        guard options.attestation else { return nil }
        #if os(iOS) && canImport(DeviceCheck)
        return (AppleAppAttestProvider(), KeychainAttestationKeyStore())
        #else
        return nil
        #endif
    }

    private static var current: MapSocketClient? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return client
    }

    private static func requireClient() throws -> MapSocketClient {
        guard let c = current else {
            throw MapSocketError(
                status: 0,
                code: MapSocketError.Code.notInitialized,
                message: "Call MapSocket.initialize(publishableKey:options:) first."
            )
        }
        return c
    }

    // MARK: Setup

    /// Sets the key and options, and resumes tracking if it was on when the app last ran. With
    /// `options.attestation`, also starts device attestation (App Attest) in the background.
    /// - Throws: `MapSocketError` `secret_key_not_allowed` for an `sk_` key ("Secret keys must never ship in apps; use a
    ///   publishable key (pk_live_…)"), `invalid_key` for an empty key.
    public static func initialize(publishableKey: String, options: MapSocketOptions = MapSocketOptions()) throws {
        let attestation = makeAttestation(options)
        let newClient = try MapSocketClient(
            publishableKey: publishableKey,
            options: options,
            locationProvider: provider,
            broadcaster: broadcaster,
            appAttestProvider: attestation?.0,
            attestationKeyStore: attestation?.1
        )
        stateLock.lock()
        let old = client
        client = newClient
        stateLock.unlock()
        old?.suspend()
        provider.prepare()
        newClient.resumeTrackingIfNeeded()
        newClient.attestIfDue()
    }

    public static var isInitialized: Bool { current != nil }

    // MARK: User

    /// Your id for the person or device (1–128 characters). Required before tracking. Persisted. Nil clears it.
    public static func setUserId(_ userId: String?) {
        guard let c = current else { return logNotInitialized("setUserId") }
        c.setUserId(userId)
    }

    public static func getUserId() -> String? {
        current?.getUserId()
    }

    /// Sent as `description` with every location (≤256 characters). Persisted. Nil clears it.
    public static func setDescription(_ description: String?) {
        guard let c = current else { return logNotInitialized("setDescription") }
        c.setDescription(description)
    }

    /// Sent as `metadata` with every location (≤32 keys). Persisted. Nil clears it.
    public static func setMetadata(_ metadata: [String: JSONValue]?) {
        guard let c = current else { return logNotInitialized("setMetadata") }
        c.setMetadata(metadata)
    }

    private static func logNotInitialized(_ call: String) {
        print("[MapSocket] \(call) ignored: call MapSocket.initialize(publishableKey:options:) first.")
    }

    // MARK: Permissions

    public static var permissionStatus: PermissionStatus { provider.permissionStatus }

    /// Asks for When In Use, then (with `background: true`) Always. Returns the resulting status.
    /// Doesn't need `initialize`.
    public static func requestPermissions(background: Bool) async -> PermissionStatus {
        await withCheckedContinuation { (continuation: CheckedContinuation<PermissionStatus, Never>) in
            provider.requestPermissions(background: background) { status in
                continuation.resume(returning: status)
            }
        }
    }

    /// Completion-handler variant; `completion` runs on the main thread.
    public static func requestPermissions(background: Bool, completion: @escaping (PermissionStatus) -> Void) {
        provider.requestPermissions(background: background) { status in
            DispatchQueue.main.async { completion(status) }
        }
    }

    // MARK: Tracking

    /// Gets one fresh location and sends it. See `MapSocketClient.trackOnce()` for the errors.
    public static func trackOnce() async throws -> TrackResult {
        try await requireClient().trackOnce()
    }

    /// Completion-handler variant; `completion` runs on the main thread.
    public static func trackOnce(completion: @escaping (Result<TrackResult, MapSocketError>) -> Void) {
        Task {
            let result: Result<TrackResult, MapSocketError>
            do {
                result = .success(try await requireClient().trackOnce())
            } catch {
                result = .failure(MapSocketError.from(error))
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Starts background tracking with a preset (`.efficient`, `.responsive`, `.continuous`) or custom options.
    /// Persisted: tracking resumes after the app restarts, as far as iOS allows.
    /// - Throws: `not_initialized`, `missing_user_id`.
    public static func startTracking(options: TrackingOptions = .responsive) throws {
        try requireClient().startTracking(options: options)
    }

    public static func stopTracking() {
        current?.stopTracking()
    }

    public static var isTracking: Bool { current?.isTracking ?? false }

    /// The options tracking runs with, or nil when it's off.
    public static var trackingOptions: TrackingOptions? { current?.trackingOptions }

    // MARK: Listening

    /// Delegate callbacks on the main thread. Held weakly. Can be set before `initialize`.
    public static var delegate: MapSocketDelegate? {
        get { broadcaster.delegate }
        set { broadcaster.delegate = newValue }
    }

    /// A new stream of events, locations and errors from now on. Every access returns an independent stream.
    ///
    /// ```swift
    /// for await event in MapSocket.events {
    ///     if case .events(let events, _) = event { … }
    /// }
    /// ```
    public static var events: AsyncStream<MapSocketEvent> { broadcaster.stream() }

    // MARK: Context, places, elevation

    /// The geofences, place, country and state at a point (`GET /v1/context`). Stateless.
    public static func getContext(latitude: Double, longitude: Double) async throws -> ContextResult {
        try await requireClient().getContext(latitude: latitude, longitude: longitude)
    }

    /// Places near a point, nearest first (`GET /v1/search/places`). `radius` meters (default 1000, max 10,000),
    /// `limit` default 10 (max 100).
    public static func searchPlaces(
        latitude: Double,
        longitude: Double,
        radius: Double? = nil,
        limit: Int? = nil,
        chains: [String]? = nil,
        categories: [String]? = nil
    ) async throws -> [Place] {
        try await requireClient().searchPlaces(
            latitude: latitude,
            longitude: longitude,
            radius: radius,
            limit: limit,
            chains: chains,
            categories: categories
        )
    }

    /// Ground elevation for 1–100 points (`GET /v1/elevation`).
    public static func getElevation(_ points: [Coordinate], units: ElevationUnits = .meters) async throws -> ElevationResult {
        try await requireClient().getElevation(points, units: units)
    }

    /// An elevation profile along a line of 2–1,000 points (`POST /v1/elevation/profile`), sampled by `sampling`
    /// (default 100 evenly spaced samples, at most 100).
    public static func getElevationProfile(
        _ line: [Coordinate],
        sampling: ElevationProfileSampling? = nil,
        units: ElevationUnits = .meters
    ) async throws -> ElevationProfile {
        try await requireClient().getElevationProfile(line, sampling: sampling, units: units)
    }

    /// An elevation profile along an encoded polyline (`precision` 5, the default, or 6).
    public static func getElevationProfile(
        polyline: String,
        precision: Int? = nil,
        sampling: ElevationProfileSampling? = nil,
        units: ElevationUnits = .meters
    ) async throws -> ElevationProfile {
        try await requireClient().getElevationProfile(polyline: polyline, precision: precision, sampling: sampling, units: units)
    }

    // MARK: Geofence search and checks

    /// The project's geofences near a point, nearest first, with `distance` (`GET /v1/search/geofences`). `radius`
    /// meters (default 1000, max 50,000), `limit` default 50 (max 100). Stateless.
    public static func searchGeofences(
        latitude: Double,
        longitude: Double,
        radius: Double? = nil,
        tags: [String]? = nil,
        limit: Int? = nil
    ) async throws -> [Geofence] {
        try await requireClient().searchGeofences(latitude: latitude, longitude: longitude, radius: radius, tags: tags, limit: limit)
    }

    /// Which geofences contain each of 1–1,000 points (`POST /v1/geofences/check`), in input order. Stateless: no
    /// user is updated and no events fire.
    public static func checkPoints(_ points: [CheckPoint], tag: String? = nil) async throws -> [PointCheckResult] {
        try await requireClient().checkPoints(points, tag: tag)
    }

    /// Whether a point is inside one geofence, and its distance to the edge
    /// (`GET /v1/geofences/{tag}/{externalId}/check`). Stateless.
    public static func checkGeofence(tag: String, externalId: String, latitude: Double, longitude: Double) async throws -> GeofenceCheckResult {
        try await requireClient().checkGeofence(tag: tag, externalId: externalId, latitude: latitude, longitude: longitude)
    }

    // MARK: Trips

    /// Starts a trip for the current user and remembers it as the active trip.
    public static func startTrip(_ options: TripOptions) async throws -> TripResult {
        try await requireClient().startTrip(options)
    }

    /// Updates a trip (default: the active one).
    public static func updateTrip(_ update: TripUpdate, tripId: String? = nil) async throws -> TripResult {
        try await requireClient().updateTrip(update, tripId: tripId)
    }

    /// Sets a trip (default: the active one) to `completed`.
    public static func completeTrip(tripId: String? = nil) async throws -> TripResult {
        try await requireClient().completeTrip(tripId: tripId)
    }

    /// Sets a trip (default: the active one) to `canceled`.
    public static func cancelTrip(tripId: String? = nil) async throws -> TripResult {
        try await requireClient().cancelTrip(tripId: tripId)
    }

    /// The trip started with `startTrip`, until it is completed or canceled.
    public static var activeTripId: String? { current?.activeTripId }
}
