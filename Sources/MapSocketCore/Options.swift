import Foundation

/// SDK version, sent in `User-Agent: mapsocket-ios/<version>`.
public enum MapSocketVersion {
    public static let current = "0.1.2"
    public static let userAgent = "mapsocket-ios/\(current)"
}

/// How much the SDK prints to the console (prefixed `[MapSocket]`).
public enum LogLevel: Int, Codable, Comparable, Sendable {
    case none = 0
    case error = 1
    case warning = 2
    case info = 3
    case debug = 4

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Options for `MapSocket.initialize(publishableKey:options:)`.
public struct MapSocketOptions: Sendable {
    public static let defaultBaseUrl = URL(string: "https://api.mapsocket.com")!

    /// The API origin, without `/v1`.
    public var baseUrl: URL
    /// Console verbosity.
    public var logLevel: LogLevel
    /// Per-request timeout in seconds.
    public var timeout: TimeInterval
    /// Overrides `User-Agent` (wrappers send e.g. `mapsocket-react-native/0.1.0`). Nil: `mapsocket-ios/<version>`.
    public var userAgent: String?
    /// Device attestation with Apple's App Attest, for MapSocket's fraud checks. Off by default. Needs the App Attest
    /// capability in the app and the Team ID and bundle ID in the MapSocket dashboard (see the README). Runs in the
    /// background and never delays tracking; skipped silently where App Attest isn't supported (Simulator, Mac, older
    /// devices).
    public var attestation: Bool

    public init(
        baseUrl: URL = MapSocketOptions.defaultBaseUrl,
        logLevel: LogLevel = .warning,
        timeout: TimeInterval = 10,
        userAgent: String? = nil,
        attestation: Bool = false
    ) {
        self.baseUrl = baseUrl
        self.logLevel = logLevel
        self.timeout = timeout
        self.userAgent = userAgent
        self.attestation = attestation
    }
}

/// How background tracking runs. Start from a preset (``efficient``, ``responsive``, ``continuous``) and change a
/// field, or build a custom one.
public struct TrackingOptions: Codable, Equatable, Sendable {
    /// How precise fixes should be. Higher accuracy costs more battery.
    public enum Accuracy: String, Codable, Sendable {
        /// GPS (`kCLLocationAccuracyBest`).
        case high
        /// About 10 m (`kCLLocationAccuracyNearestTenMeters`).
        case medium
        /// About 100 m (`kCLLocationAccuracyHundredMeters`).
        case low
    }

    public static let efficientName = "efficient"
    public static let responsiveName = "responsive"
    public static let continuousName = "continuous"
    public static let customName = "custom"

    /// Minimum time between two sent locations while moving. Ignored with `useSignificantLocationChanges`, where
    /// iOS decides the cadence (every ~500 m, at most every ~5 min).
    public var desiredIntervalSeconds: TimeInterval
    /// Minimum movement between fixes (CoreLocation `distanceFilter`); 0 for none.
    public var distanceFilterMeters: Double
    public var desiredAccuracy: Accuracy
    /// Once a `stopped=true` location has been sent, send nothing more until the device moves (and power the GPS down
    /// meanwhile).
    public var stopWhenStationary: Bool
    /// iOS only: use the significant-change service instead of standard location updates. Lowest power; relaunches the
    /// app after it was terminated.
    public var useSignificantLocationChanges: Bool
    /// The preset this was built from (`efficient`, `responsive`, `continuous`), or `custom`.
    public var preset: String

    public init(
        desiredIntervalSeconds: TimeInterval,
        distanceFilterMeters: Double = 0,
        desiredAccuracy: Accuracy = .medium,
        stopWhenStationary: Bool = false,
        useSignificantLocationChanges: Bool = false,
        preset: String = TrackingOptions.customName
    ) {
        self.desiredIntervalSeconds = max(0, desiredIntervalSeconds)
        self.distanceFilterMeters = max(0, distanceFilterMeters)
        self.desiredAccuracy = desiredAccuracy
        self.stopWhenStationary = stopWhenStationary
        self.useSignificantLocationChanges = useSignificantLocationChanges
        self.preset = preset
    }

    /// Significant-change service (~every 500 m / ~15 min). Lowest battery use; survives app termination and reboot.
    public static let efficient = TrackingOptions(
        desiredIntervalSeconds: 900,
        distanceFilterMeters: 500,
        desiredAccuracy: .low,
        stopWhenStationary: true,
        useSignificantLocationChanges: true,
        preset: efficientName
    )

    /// About every 2.5 minutes while moving; sends one `stopped` location and then goes quiet while stationary.
    public static let responsive = TrackingOptions(
        desiredIntervalSeconds: 150,
        distanceFilterMeters: 50,
        desiredAccuracy: .high,
        stopWhenStationary: true,
        useSignificantLocationChanges: false,
        preset: responsiveName
    )

    /// About every 30 seconds at GPS accuracy. For live trips and deliveries; highest battery use.
    public static let continuous = TrackingOptions(
        desiredIntervalSeconds: 30,
        distanceFilterMeters: 10,
        desiredAccuracy: .high,
        stopWhenStationary: false,
        useSignificantLocationChanges: false,
        preset: continuousName
    )

    /// The preset with this name (`efficient`, `responsive`, `continuous`), or nil.
    public static func preset(named name: String) -> TrackingOptions? {
        switch name.lowercased() {
        case efficientName: return efficient
        case responsiveName: return responsive
        case continuousName: return continuous
        default: return nil
        }
    }
}

/// Location permission, mapped from CoreLocation's authorization status.
public enum PermissionStatus: String, Codable, Sendable {
    /// Not asked yet.
    case notDetermined
    /// Location services are off, or parental controls / MDM forbid it.
    case restricted
    /// The user said no.
    case denied
    /// While using the app (`authorizedWhenInUse`).
    case foreground
    /// Always (`authorizedAlways`).
    case background

    public var isGranted: Bool { self == .foreground || self == .background }
}

/// Starting a trip for the current user (`POST /v1/trips`).
public struct TripOptions: Equatable, Sendable {
    /// Your id for the trip, e.g. an order number (≤128 chars).
    public var externalId: String
    public var destinationGeofenceTag: String?
    public var destinationGeofenceExternalId: String?
    /// Default `car` on the server.
    public var mode: TripMode?
    /// ETA in minutes at which the trip becomes approaching (1–120).
    public var approachingThreshold: Int?
    /// When it should arrive; enables delay tracking.
    public var scheduledArrivalAt: Date?
    public var metadata: [String: JSONValue]?

    public init(
        externalId: String,
        destinationGeofenceTag: String? = nil,
        destinationGeofenceExternalId: String? = nil,
        mode: TripMode? = nil,
        approachingThreshold: Int? = nil,
        scheduledArrivalAt: Date? = nil,
        metadata: [String: JSONValue]? = nil
    ) {
        self.externalId = externalId
        self.destinationGeofenceTag = destinationGeofenceTag
        self.destinationGeofenceExternalId = destinationGeofenceExternalId
        self.mode = mode
        self.approachingThreshold = approachingThreshold
        self.scheduledArrivalAt = scheduledArrivalAt
        self.metadata = metadata
    }
}

/// Changing a trip (`PATCH /v1/trips/{id}`).
public struct TripUpdate: Equatable, Sendable {
    /// `started`, `approaching`, `arrived`, `completed` or `canceled`.
    public var status: TripStatus
    public var mode: TripMode?
    public var destinationGeofenceTag: String?
    public var destinationGeofenceExternalId: String?
    public var approachingThreshold: Int?
    public var scheduledArrivalAt: Date?
    public var metadata: [String: JSONValue]?

    public init(
        status: TripStatus,
        mode: TripMode? = nil,
        destinationGeofenceTag: String? = nil,
        destinationGeofenceExternalId: String? = nil,
        approachingThreshold: Int? = nil,
        scheduledArrivalAt: Date? = nil,
        metadata: [String: JSONValue]? = nil
    ) {
        self.status = status
        self.mode = mode
        self.destinationGeofenceTag = destinationGeofenceTag
        self.destinationGeofenceExternalId = destinationGeofenceExternalId
        self.approachingThreshold = approachingThreshold
        self.scheduledArrivalAt = scheduledArrivalAt
        self.metadata = metadata
    }
}
