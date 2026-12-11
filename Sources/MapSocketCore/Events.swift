import Foundation

/// Everything the SDK reports, as one value: what `MapSocket.events` yields.
public enum MapSocketEvent: Sendable {
    /// Events (geofence entries, trip arrivals…) from one track call, and the user after it.
    case events([GeoEvent], user: TrackedUser?)
    /// Every fix the SDK handled, sent or not.
    case location(LocationUpdate)
    /// Tracking errors (including `trackOnce` failures).
    case error(MapSocketError)
}

/// Delegate callbacks, on the main thread. All methods are optional.
public protocol MapSocketDelegate: AnyObject {
    /// Events (geofence entries, trip arrivals…) from one track call.
    func didReceiveEvents(_ events: [GeoEvent], user: TrackedUser?)
    /// Every fix the SDK handled, sent or not.
    func didUpdateLocation(_ update: LocationUpdate)
    /// Tracking errors.
    func didFail(_ error: MapSocketError)
}

public extension MapSocketDelegate {
    func didReceiveEvents(_ events: [GeoEvent], user: TrackedUser?) {}
    func didUpdateLocation(_ update: LocationUpdate) {}
    func didFail(_ error: MapSocketError) {}
}

/// Fans events out to the delegate (on `callbackQueue`) and to any number of `AsyncStream`s.
public final class EventBroadcaster {
    private let lock = NSLock()
    private weak var _delegate: MapSocketDelegate?
    private var continuations: [UUID: AsyncStream<MapSocketEvent>.Continuation] = [:]
    /// Where delegate methods run. Main by default.
    public var callbackQueue: DispatchQueue

    public init(callbackQueue: DispatchQueue = .main) {
        self.callbackQueue = callbackQueue
    }

    public var delegate: MapSocketDelegate? {
        get { lock.withCriticalSection { _delegate } }
        set { lock.withCriticalSection { _delegate = newValue } }
    }

    /// A new stream of every event from now on. Each call returns an independent stream; it ends when the consuming
    /// task is cancelled. Buffers the newest 100 events if not consumed.
    public func stream() -> AsyncStream<MapSocketEvent> {
        AsyncStream(MapSocketEvent.self, bufferingPolicy: .bufferingNewest(100)) { continuation in
            let id = UUID()
            self.lock.withCriticalSection { self.continuations[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                guard let self = self else { return }
                self.lock.withCriticalSection { self.continuations[id] = nil }
            }
        }
    }

    public func emit(_ event: MapSocketEvent) {
        let (targets, delegate) = lock.withCriticalSection { (Array(continuations.values), _delegate) }
        for c in targets {
            c.yield(event)
        }
        guard let delegate = delegate else { return }
        callbackQueue.async {
            switch event {
            case .events(let events, let user): delegate.didReceiveEvents(events, user: user)
            case .location(let update): delegate.didUpdateLocation(update)
            case .error(let error): delegate.didFail(error)
            }
        }
    }
}

/// The platform's location source. `CoreLocationProvider` on iOS; tests use a fake.
public protocol LocationProvider: AnyObject {
    var permissionStatus: PermissionStatus { get }
    /// The app is in the foreground (sent as `foreground`).
    var isInForeground: Bool { get }
    /// Called once from `initialize`.
    func prepare()
    func requestPermissions(background: Bool, completion: @escaping (PermissionStatus) -> Void)
    /// One fresh fix.
    func requestLocation(accuracy: TrackingOptions.Accuracy, completion: @escaping (Result<LocationFix, MapSocketError>) -> Void)
    func startUpdates(options: TrackingOptions, onFix: @escaping (LocationFix) -> Void, onError: @escaping (MapSocketError) -> Void)
    func stopUpdates()
    /// The SDK decided the device stopped (true) or moved again (false): power down / up accordingly.
    func setStationary(_ stationary: Bool, near fix: LocationFix?)
    /// Keeps the app alive while a request finishes in the background; call the returned closure when done.
    func beginBackgroundWork() -> () -> Void
}

public extension LocationProvider {
    func prepare() {}
    func setStationary(_ stationary: Bool, near fix: LocationFix?) {}
    func beginBackgroundWork() -> () -> Void { {} }
}

/// For platforms without CoreLocation: every location call fails with `location_unavailable`.
public final class UnavailableLocationProvider: LocationProvider {
    public init() {}

    public var permissionStatus: PermissionStatus { .restricted }
    public var isInForeground: Bool { true }

    public func requestPermissions(background: Bool, completion: @escaping (PermissionStatus) -> Void) {
        completion(.restricted)
    }

    public func requestLocation(accuracy: TrackingOptions.Accuracy, completion: @escaping (Result<LocationFix, MapSocketError>) -> Void) {
        completion(.failure(Self.error))
    }

    public func startUpdates(options: TrackingOptions, onFix: @escaping (LocationFix) -> Void, onError: @escaping (MapSocketError) -> Void) {
        onError(Self.error)
    }

    public func stopUpdates() {}

    static let error = MapSocketError(
        status: 0,
        code: MapSocketError.Code.locationUnavailable,
        message: "Location isn't available on this platform."
    )
}
