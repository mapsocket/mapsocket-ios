import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The SDK engine: user state, tracking decisions, the offline queue and API calls. Platform-independent; the
/// `MapSocket` facade wires it to CoreLocation. Use the facade in apps; this class is public for wrappers and tests.
public final class MapSocketClient {
    public let options: MapSocketOptions
    public let broadcaster: EventBroadcaster
    let api: APIClient
    let store: KeyValueStore
    let queue: TrackQueue
    let provider: LocationProvider
    let deviceInfo: DeviceInfo
    let logger: MapSocketLogger
    let now: () -> Date
    let timeZoneSource: () -> String?
    /// Device attestation (App Attest); nil unless `options.attestation` is on and a provider was given.
    let attestor: DeviceAttestor?

    private let lock = NSLock()
    private var decider: TrackingDecider?
    private var oneShotDecider = TrackingDecider(options: .responsive)
    private var sendTail: Task<Void, Never>?
    private var heartbeatTimer: DispatchSourceTimer?

    /// How often, while tracking with standard updates, the client checks for "no fix for a while" (stationary).
    static let heartbeatInterval: TimeInterval = 30

    /// - Parameters:
    ///   - appAttestProvider: App Attest, used only when `options.attestation` is on. Nil: no device attestation.
    ///   - attestationKeyStore: Where the App Attest key id is kept (the facade uses the Keychain). Nil: in memory only.
    /// - Throws: `MapSocketError` `secret_key_not_allowed` for an `sk_` key, `invalid_key` for an empty one.
    public convenience init(
        publishableKey: String,
        options: MapSocketOptions = MapSocketOptions(),
        locationProvider: LocationProvider,
        store: KeyValueStore = UserDefaultsStore(),
        queueStorage: QueueStorage = FileQueueStorage(url: FileQueueStorage.defaultURL()),
        urlSession: URLSession? = nil,
        deviceInfo: DeviceInfo = .current,
        broadcaster: EventBroadcaster = EventBroadcaster(),
        appAttestProvider: AppAttestProvider? = nil,
        attestationKeyStore: AttestationKeyStore? = nil
    ) throws {
        try self.init(
            publishableKey: publishableKey,
            options: options,
            locationProvider: locationProvider,
            store: store,
            queueStorage: queueStorage,
            urlSession: urlSession,
            deviceInfo: deviceInfo,
            broadcaster: broadcaster,
            retryPolicy: .default,
            sleeper: { seconds in
                try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            },
            now: { Date() },
            appAttestProvider: appAttestProvider,
            attestationKeyStore: attestationKeyStore
        )
    }

    init(
        publishableKey: String,
        options: MapSocketOptions,
        locationProvider: LocationProvider,
        store: KeyValueStore,
        queueStorage: QueueStorage,
        urlSession: URLSession?,
        deviceInfo: DeviceInfo,
        broadcaster: EventBroadcaster,
        retryPolicy: RetryPolicy,
        sleeper: @escaping (TimeInterval) async throws -> Void,
        now: @escaping () -> Date,
        timeZone: @escaping () -> String? = MapSocketClient.deviceTimeZone,
        appAttestProvider: AppAttestProvider? = nil,
        attestationKeyStore: AttestationKeyStore? = nil
    ) throws {
        let key = try KeyValidator.validatePublishableKey(publishableKey)
        let logger = MapSocketLogger(level: options.logLevel)
        if !key.hasPrefix("pk_") {
            logger.log(.warning, "Publishable keys start with pk_live_…; check the key passed to initialize.")
        }
        self.options = options
        self.logger = logger
        self.api = APIClient(
            publishableKey: key,
            options: options,
            session: urlSession,
            retryPolicy: retryPolicy,
            sleeper: sleeper,
            logger: logger
        )
        self.store = store
        self.queue = TrackQueue(storage: queueStorage)
        self.provider = locationProvider
        self.deviceInfo = deviceInfo
        self.broadcaster = broadcaster
        self.now = now
        self.timeZoneSource = timeZone
        if options.attestation, let attestProvider = appAttestProvider {
            if attestationKeyStore == nil {
                logger.log(.warning, "No attestation key store given; the App Attest key lasts only until the app quits.")
            }
            // The project the schedule belongs to, without storing the key itself.
            let owner = SHA256Digest.hash(Data("\(key)|\(options.baseUrl.absoluteString)".utf8)).base64EncodedString()
            self.attestor = DeviceAttestor(
                owner: owner,
                provider: attestProvider,
                keyStore: attestationKeyStore ?? InMemoryAttestationKeyStore(),
                store: store,
                api: api,
                logger: logger,
                now: now,
                userId: { store.string(forKey: StoreKey.userId) },
                deviceId: { MapSocketClient.deviceId(in: store) },
                beginBackgroundWork: { [weak locationProvider] in locationProvider?.beginBackgroundWork() ?? {} }
            )
        } else {
            if options.attestation {
                logger.log(.debug, "Device attestation is on but App Attest isn't available here; skipped.")
            }
            self.attestor = nil
        }
    }

    /// The device's IANA time zone (`TimeZone.autoupdatingCurrent.identifier`, e.g. `Europe/Lisbon`, so it follows
    /// zone changes while the app runs); nil when empty.
    public static func deviceTimeZone() -> String? {
        let id = TimeZone.autoupdatingCurrent.identifier
        return id.isEmpty ? nil : id
    }

    // MARK: User

    public func setUserId(_ userId: String?) {
        let trimmed = userId?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let t = trimmed, t.count > 128 {
            logger.log(.error, "userId is longer than 128 characters; the API will reject it.")
        }
        store.set((trimmed?.isEmpty ?? true) ? nil : trimmed, forKey: StoreKey.userId)
        attestor?.kick()
    }

    public func getUserId() -> String? {
        store.string(forKey: StoreKey.userId)
    }

    public func setDescription(_ description: String?) {
        if let d = description, d.count > 256 {
            logger.log(.error, "description is longer than 256 characters; the API will reject it.")
        }
        store.set(description, forKey: StoreKey.description)
    }

    public func getDescription() -> String? {
        store.string(forKey: StoreKey.description)
    }

    public func setMetadata(_ metadata: [String: JSONValue]?) {
        if let m = metadata, m.count > 32 {
            logger.log(.error, "metadata has more than 32 keys; the API will reject it.")
        }
        store.set(metadata.flatMap { try? JSONEncoder().encode($0) }, forKey: StoreKey.metadata)
    }

    public func getMetadata() -> [String: JSONValue]? {
        guard let data = store.data(forKey: StoreKey.metadata) else { return nil }
        return try? JSONDecoder().decode([String: JSONValue].self, from: data)
    }

    /// A random id generated once per install and persisted (sent as `deviceId`).
    public var deviceId: String {
        Self.deviceId(in: store)
    }

    /// Read, create and save under one lock: attestation asks for the id from a background task while track calls
    /// build their bodies, and on a fresh install both must get the same id.
    private static let deviceIdLock = NSLock()

    static func deviceId(in store: KeyValueStore) -> String {
        deviceIdLock.withCriticalSection {
            if let id = store.string(forKey: StoreKey.deviceId) {
                return id
            }
            let id = UUID().uuidString
            store.set(id, forKey: StoreKey.deviceId)
            return id
        }
    }

    // MARK: Device attestation

    /// Starts device attestation in the background when `options.attestation` is on, App Attest is supported, a user
    /// id is set and an attempt is due. Returns at once; never delays tracking. `MapSocket.initialize` calls it, and so
    /// does every track call, so an expired verdict is renewed without a timer.
    public func attestIfDue() {
        attestor?.kick()
    }

    func requireUserId() throws -> String {
        guard let id = getUserId() else {
            throw MapSocketError(
                status: 0,
                code: MapSocketError.Code.missingUserId,
                message: "Call MapSocket.setUserId(_:) before tracking."
            )
        }
        return id
    }

    // MARK: trackOnce

    /// Gets one fresh fix and sends it (`POST /v1/track`).
    /// - Throws: `missing_user_id`, `permission_denied`, `location_unavailable`, `location_skipped` (fix too old or too
    ///   inaccurate), or an API / network error (retryable failures are also queued and replayed later).
    public func trackOnce() async throws -> TrackResult {
        let userId = try requireUserId()
        guard provider.permissionStatus.isGranted else {
            throw MapSocketError(
                status: 0,
                code: MapSocketError.Code.permissionDenied,
                message: "Location permission not granted; call MapSocket.requestPermissions(background:) first."
            )
        }
        let fix = try await requestFix(accuracy: .high)
        if let reason = LocationRules.skipReason(for: fix, now: now()) {
            broadcaster.emit(.location(LocationUpdate(location: fix, stopped: false, status: .skipped, skipReason: reason)))
            throw MapSocketError(status: 0, code: MapSocketError.Code.locationSkipped, message: reason.message)
        }
        let stopped: Bool = lock.withCriticalSection {
            let s = oneShotDecider.observe(fix)
            decider?.recordSent(stopped: s, at: now())
            return s
        }
        let body = makeBody(fix: fix, userId: userId, stopped: stopped)
        do {
            let result = try await sendTrack(body)
            broadcaster.emit(.location(LocationUpdate(location: fix, stopped: stopped, status: .sent)))
            emitEvents(result)
            return result
        } catch {
            let e = MapSocketError.from(error)
            broadcaster.emit(.location(LocationUpdate(location: fix, stopped: stopped, status: e.isRetryable ? .queued : .failed)))
            broadcaster.emit(.error(e))
            throw e
        }
    }

    private func requestFix(accuracy: TrackingOptions.Accuracy) async throws -> LocationFix {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<LocationFix, Error>) in
            provider.requestLocation(accuracy: accuracy) { result in
                switch result {
                case .success(let fix): continuation.resume(returning: fix)
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
        }
    }

    func makeBody(fix: LocationFix, userId: String, stopped: Bool) -> TrackRequest {
        TrackRequest.make(
            fix: fix,
            userId: userId,
            stopped: stopped,
            foreground: provider.isInForeground,
            deviceId: deviceId,
            description: getDescription(),
            metadata: getMetadata(),
            device: deviceInfo,
            timeZone: timeZoneSource()
        )
    }

    // MARK: Background tracking

    public var isTracking: Bool {
        lock.withCriticalSection { decider != nil }
    }

    public var trackingOptions: TrackingOptions? {
        lock.withCriticalSection { decider?.options }
    }

    /// Starts background tracking and persists it, so it resumes after an app restart (see `resumeTrackingIfNeeded`).
    /// - Throws: `missing_user_id`.
    public func startTracking(options: TrackingOptions) throws {
        _ = try requireUserId()
        if !provider.permissionStatus.isGranted {
            logger.log(.warning, "startTracking without location permission: no fixes until it is granted.")
        }
        lock.withCriticalSection {
            decider = TrackingDecider(options: options)
        }
        store.set(true, forKey: StoreKey.trackingEnabled)
        store.set(try? JSONEncoder().encode(options), forKey: StoreKey.trackingOptions)
        provider.startUpdates(
            options: options,
            onFix: { [weak self] fix in self?.handleFix(fix) },
            onError: { [weak self] error in self?.broadcaster.emit(.error(error)) }
        )
        startHeartbeat(options: options)
        logger.log(.info, "Tracking started (\(options.preset)).")
    }

    public func stopTracking() {
        lock.withCriticalSection {
            decider = nil
        }
        store.set(false, forKey: StoreKey.trackingEnabled)
        stopHeartbeat()
        provider.stopUpdates()
        logger.log(.info, "Tracking stopped.")
    }

    /// Restarts tracking if it was on when the app last ran (and a user id is set). Called by `initialize`.
    @discardableResult
    public func resumeTrackingIfNeeded() -> Bool {
        guard store.bool(forKey: StoreKey.trackingEnabled), getUserId() != nil else { return false }
        var options = TrackingOptions.responsive
        if let data = store.data(forKey: StoreKey.trackingOptions),
           let stored = try? JSONDecoder().decode(TrackingOptions.self, from: data) {
            options = stored
        }
        do {
            try startTracking(options: options)
            return true
        } catch {
            return false
        }
    }

    /// Stops location updates without forgetting that tracking is on (used when the facade is re-initialized).
    public func suspend() {
        attestor?.cancel()
        lock.withCriticalSection {
            decider = nil
        }
        stopHeartbeat()
        provider.stopUpdates()
    }

    /// One fix from background tracking.
    public func handleFix(_ fix: LocationFix) {
        let decision: TrackingDecider.Decision? = lock.withCriticalSection {
            decider?.evaluate(fix, now: now())
        }
        guard let decision = decision, let userId = getUserId() else { return }
        switch decision {
        case .skip(let reason, let stopped):
            logger.log(.debug, "Skipped a fix: \(reason.rawValue)")
            broadcaster.emit(.location(LocationUpdate(location: fix, stopped: stopped, status: .skipped, skipReason: reason)))
        case .send(let stopped, let stationaryChanged):
            if stationaryChanged {
                provider.setStationary(stopped, near: fix)
            }
            let body = makeBody(fix: fix, userId: userId, stopped: stopped)
            let endWork = provider.beginBackgroundWork()
            Task {
                defer { endWork() }
                do {
                    let result = try await self.sendTrack(body)
                    self.broadcaster.emit(.location(LocationUpdate(location: fix, stopped: stopped, status: .sent)))
                    self.emitEvents(result)
                } catch {
                    let e = MapSocketError.from(error)
                    self.broadcaster.emit(.location(LocationUpdate(location: fix, stopped: stopped, status: e.isRetryable ? .queued : .failed)))
                    self.broadcaster.emit(.error(e))
                }
            }
        }
    }

    /// Checks for a device that stopped behind the distance filter (see `TrackingDecider.idleFix`).
    public func heartbeat() {
        let fix: LocationFix? = lock.withCriticalSection { decider?.idleFix(now: now()) }
        if let fix = fix {
            handleFix(fix)
        }
    }

    private func startHeartbeat(options: TrackingOptions) {
        stopHeartbeat()
        guard !options.useSignificantLocationChanges else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.heartbeatInterval, repeating: Self.heartbeatInterval)
        timer.setEventHandler { [weak self] in self?.heartbeat() }
        lock.withCriticalSection { heartbeatTimer = timer }
        timer.resume()
    }

    private func stopHeartbeat() {
        let timer: DispatchSourceTimer? = lock.withCriticalSection {
            let t = heartbeatTimer
            heartbeatTimer = nil
            return t
        }
        timer?.cancel()
    }

    private func emitEvents(_ result: TrackResult) {
        if !result.events.isEmpty {
            broadcaster.emit(.events(result.events, user: result.user))
        }
    }

    // MARK: Sending + offline queue

    /// Track calls run one at a time, in order, so queued locations always reach the API before newer ones.
    private func serialized<T>(_ operation: @escaping () async throws -> T) async throws -> T {
        let task: Task<T, Error> = lock.withCriticalSection {
            let previous = sendTail
            let t = Task<T, Error> {
                await previous?.value
                return try await operation()
            }
            sendTail = Task { _ = try? await t.value }
            return t
        }
        return try await task.value
    }

    /// Replays the queue, then sends `body`. If the queue can't be emptied (still offline), `body` joins it.
    func sendTrack(_ body: TrackRequest) async throws -> TrackResult {
        attestor?.kick()
        return try await serialized { [self] in
            if let error = await self.replayQueue() {
                self.queue.enqueue(body)
                throw error
            }
            do {
                return try await self.api.track(body)
            } catch {
                let e = MapSocketError.from(error)
                if e.isRetryable {
                    self.queue.enqueue(body)
                    self.logger.log(.info, "Queued a location (\(e.code)); \(self.queue.count) waiting.")
                }
                throw e
            }
        }
    }

    /// Sends queued locations oldest first. Returns the error that stopped it, or nil when the queue is empty.
    /// Entries rejected for good (4xx) are dropped so they don't block the rest.
    private func replayQueue() async -> MapSocketError? {
        while let item = queue.first {
            do {
                let result = try await api.track(item.body)
                queue.remove(id: item.id)
                emitEvents(result)
            } catch {
                let e = MapSocketError.from(error)
                if e.isRetryable {
                    return e
                }
                logger.log(.warning, "Dropped a queued location the API rejected: \(e)")
                queue.remove(id: item.id)
            }
        }
        return nil
    }

    /// Sends anything in the offline queue now. Returns how many are still waiting.
    @discardableResult
    public func flushQueue() async -> Int {
        _ = try? await serialized { [self] in await self.replayQueue() }
        return queue.count
    }

    /// Locations waiting in the offline queue.
    public var queuedCount: Int { queue.count }

    // MARK: Context, places, elevation

    public func getContext(latitude: Double, longitude: Double) async throws -> ContextResult {
        try validate(latitude: latitude, longitude: longitude)
        return try await api.context(latitude: latitude, longitude: longitude)
    }

    public func searchPlaces(
        latitude: Double,
        longitude: Double,
        radius: Double? = nil,
        limit: Int? = nil,
        chains: [String]? = nil,
        categories: [String]? = nil
    ) async throws -> [Place] {
        try validate(latitude: latitude, longitude: longitude)
        return try await api.searchPlaces(
            latitude: latitude,
            longitude: longitude,
            radius: radius,
            limit: limit,
            chains: chains,
            categories: categories
        )
    }

    public func getElevation(_ points: [Coordinate], units: ElevationUnits = .meters) async throws -> ElevationResult {
        guard !points.isEmpty, points.count <= 100 else {
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "getElevation takes 1–100 points.")
        }
        for p in points {
            try validate(latitude: p.latitude, longitude: p.longitude)
        }
        return try await api.elevation(points: points, units: units)
    }

    /// An elevation profile along a line of 2–1,000 points (`POST /v1/elevation/profile`): `sampling` (default 100
    /// evenly spaced samples) gives at most 100 samples, each with its distance along the line and elevation, plus the
    /// length, min/max, ascent and descent. One API call whatever the line's length.
    /// - Throws: `invalid_request` before any network call for fewer than 2 or more than 1,000 points, a coordinate
    ///   out of range, or sampling outside the API's limits.
    public func getElevationProfile(
        _ line: [Coordinate],
        sampling: ElevationProfileSampling? = nil,
        units: ElevationUnits = .meters
    ) async throws -> ElevationProfile {
        guard line.count >= 2, line.count <= 1000 else {
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "getElevationProfile takes 2–1,000 points.")
        }
        for p in line {
            try validate(latitude: p.latitude, longitude: p.longitude)
        }
        try validate(sampling)
        return try await api.elevationProfile(ElevationProfileBody(line: line, polyline: nil, precision: nil, sampling: sampling, units: units))
    }

    /// The same profile for an encoded polyline (Google's encoding, 2–1,000 points, ≤20,000 characters). `precision`
    /// is the decimal places it was encoded with: 5 (the API's default) or 6.
    public func getElevationProfile(
        polyline: String,
        precision: Int? = nil,
        sampling: ElevationProfileSampling? = nil,
        units: ElevationUnits = .meters
    ) async throws -> ElevationProfile {
        guard !polyline.isEmpty, polyline.count <= 20_000 else {
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "polyline must be 1–20,000 characters.")
        }
        if let p = precision, p != 5, p != 6 {
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "precision must be 5 or 6.")
        }
        try validate(sampling)
        return try await api.elevationProfile(ElevationProfileBody(line: nil, polyline: polyline, precision: precision, sampling: sampling, units: units))
    }

    private func validate(_ sampling: ElevationProfileSampling?) throws {
        switch sampling {
        case .samples(let n)? where n < 2 || n > 100:
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "samples must be 2–100.")
        case .spacing(let m)? where !m.isFinite || m < 1:
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "spacing must be at least 1 meter.")
        default:
            return
        }
    }

    // MARK: Geofence search and checks

    /// The project's enabled geofences near a point, nearest first (`GET /v1/search/geofences`), each with its
    /// `distance` in meters to the edge. `radius` meters (default 1000, max 50,000), `limit` default 50 (max 100),
    /// `tags` to keep only those tags. Stateless: no user is updated and no events fire.
    public func searchGeofences(
        latitude: Double,
        longitude: Double,
        radius: Double? = nil,
        tags: [String]? = nil,
        limit: Int? = nil
    ) async throws -> [Geofence] {
        try validate(latitude: latitude, longitude: longitude)
        return try await api.searchGeofences(latitude: latitude, longitude: longitude, radius: radius, tags: tags, limit: limit)
    }

    /// Which enabled, live geofences contain each of 1–1,000 points (`POST /v1/geofences/check`), in input order.
    /// `tag` keeps only geofences with that tag. Stateless: no user is updated and no events fire.
    /// - Throws: `invalid_request` before any network call for no points, more than 1,000, a coordinate out of range or
    ///   an `id` over 128 characters.
    public func checkPoints(_ points: [CheckPoint], tag: String? = nil) async throws -> [PointCheckResult] {
        guard !points.isEmpty, points.count <= 1000 else {
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "checkPoints takes 1–1,000 points.")
        }
        for p in points {
            try validate(latitude: p.latitude, longitude: p.longitude)
            if let id = p.id, id.count > 128 {
                throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "A point id must be at most 128 characters.")
            }
        }
        return try await api.checkPoints(CheckPointsBody(points: points, tag: tag))
    }

    /// Whether a point is inside one geofence, and how far it is from its edge
    /// (`GET /v1/geofences/{tag}/{externalId}/check`). Checks the geofence even when it's disabled. Stateless.
    /// - Throws: `404 not_found` when the project has no such geofence.
    public func checkGeofence(tag: String, externalId: String, latitude: Double, longitude: Double) async throws -> GeofenceCheckResult {
        guard !tag.isEmpty, !externalId.isEmpty else {
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "tag and externalId are required.")
        }
        try validate(latitude: latitude, longitude: longitude)
        return try await api.checkGeofence(tag: tag, externalId: externalId, latitude: latitude, longitude: longitude)
    }

    private func validate(latitude: Double, longitude: Double) throws {
        guard latitude.isFinite, longitude.isFinite, abs(latitude) <= 90, abs(longitude) <= 180 else {
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "Coordinates out of range.")
        }
    }

    // MARK: Trips

    /// The trip started with `startTrip`, until it is completed or canceled.
    public var activeTripId: String? {
        store.string(forKey: StoreKey.tripId)
    }

    /// Starts a trip for the current user. Keep tracking on: each location updates the ETA and status.
    public func startTrip(_ options: TripOptions) async throws -> TripResult {
        let userId = try requireUserId()
        guard !options.externalId.isEmpty, options.externalId.count <= 128 else {
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "externalId must be 1–128 characters.")
        }
        guard (options.destinationGeofenceTag == nil) == (options.destinationGeofenceExternalId == nil) else {
            throw MapSocketError(
                status: 0,
                code: MapSocketError.Code.invalidRequest,
                message: "destinationGeofenceTag and destinationGeofenceExternalId go together."
            )
        }
        let result = try await api.createTrip(CreateTripBody(options: options, userId: userId))
        store.set(result.trip.id, forKey: StoreKey.tripId)
        emitTripEvents(result)
        return result
    }

    /// Updates a trip (default: the active one).
    public func updateTrip(_ update: TripUpdate, tripId: String? = nil) async throws -> TripResult {
        guard let id = tripId ?? activeTripId else {
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidRequest, message: "No active trip; pass a trip id.")
        }
        let result = try await api.updateTrip(id: id, body: UpdateTripBody(update: update))
        if update.status == .completed || update.status == .canceled,
           let active = activeTripId, active == id || active == result.trip.id {
            store.set(nil as String?, forKey: StoreKey.tripId)
        }
        emitTripEvents(result)
        return result
    }

    public func completeTrip(tripId: String? = nil) async throws -> TripResult {
        try await updateTrip(TripUpdate(status: .completed), tripId: tripId)
    }

    public func cancelTrip(tripId: String? = nil) async throws -> TripResult {
        try await updateTrip(TripUpdate(status: .canceled), tripId: tripId)
    }

    private func emitTripEvents(_ result: TripResult) {
        if !result.events.isEmpty {
            broadcaster.emit(.events(result.events, user: nil))
        }
    }

    // MARK: Permissions

    public var permissionStatus: PermissionStatus { provider.permissionStatus }

    public func requestPermissions(background: Bool) async -> PermissionStatus {
        await withCheckedContinuation { (continuation: CheckedContinuation<PermissionStatus, Never>) in
            provider.requestPermissions(background: background) { status in
                continuation.resume(returning: status)
            }
        }
    }
}

/// Key checks done before anything else.
public enum KeyValidator {
    /// Returns the trimmed key (a `Bearer ` prefix removed).
    /// - Throws: `secret_key_not_allowed` for `sk_` keys, `invalid_key` for an empty key.
    public static func validatePublishableKey(_ key: String) throws -> String {
        var k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.lowercased().hasPrefix("bearer ") {
            k = String(k.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
        if k.lowercased().hasPrefix("sk_") {
            throw MapSocketError(status: 0, code: MapSocketError.Code.secretKeyNotAllowed, message: MapSocketError.secretKeyMessage)
        }
        if k.isEmpty {
            throw MapSocketError(status: 0, code: MapSocketError.Code.invalidKey, message: "A publishable key (pk_live_…) is required.")
        }
        return k
    }
}
