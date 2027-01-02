import Foundation

// Response models. They decode leniently (most fields optional) so an API that adds fields, or leaves one out, never
// breaks an app. Timestamps are kept as the ISO-8601 strings the API sends.

/// A latitude/longitude pair.
public struct Coordinate: Codable, Equatable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// A GeoJSON Point. Note GeoJSON order: `coordinates` is `[longitude, latitude]`.
public struct GeoPoint: Codable, Equatable, Hashable, Sendable {
    public let type: String?
    public let coordinates: [Double]

    public init(longitude: Double, latitude: Double) {
        self.type = "Point"
        self.coordinates = [longitude, latitude]
    }

    public var longitude: Double? { coordinates.count >= 2 ? coordinates[0] : nil }
    public var latitude: Double? { coordinates.count >= 2 ? coordinates[1] : nil }

    public var coordinate: Coordinate? {
        guard let lat = latitude, let lng = longitude else { return nil }
        return Coordinate(latitude: lat, longitude: lng)
    }
}

/// Event types. Unknown values (types added to the API later) decode as `.unknown(rawValue)` instead of failing.
public enum EventType: Equatable, Hashable, Codable, CustomStringConvertible, Sendable {
    case enteredGeofence
    case exitedGeofence
    case dwelledInGeofence
    case enteredPlace
    case exitedPlace
    case enteredRegionCountry
    case exitedRegionCountry
    case enteredRegionState
    case exitedRegionState
    case enteredBeacon
    case exitedBeacon
    case startedTrip
    case updatedTrip
    case approachingTripDestination
    case arrivedAtTripDestination
    case arrivedAtWrongTripDestination
    case approachingTripStop
    case arrivedAtTripStop
    case stoppedTrip
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "user.entered_geofence": self = .enteredGeofence
        case "user.exited_geofence": self = .exitedGeofence
        case "user.dwelled_in_geofence": self = .dwelledInGeofence
        case "user.entered_place": self = .enteredPlace
        case "user.exited_place": self = .exitedPlace
        case "user.entered_region_country": self = .enteredRegionCountry
        case "user.exited_region_country": self = .exitedRegionCountry
        case "user.entered_region_state": self = .enteredRegionState
        case "user.exited_region_state": self = .exitedRegionState
        case "user.entered_beacon": self = .enteredBeacon
        case "user.exited_beacon": self = .exitedBeacon
        case "user.started_trip": self = .startedTrip
        case "user.updated_trip": self = .updatedTrip
        case "user.approaching_trip_destination": self = .approachingTripDestination
        case "user.arrived_at_trip_destination": self = .arrivedAtTripDestination
        case "user.arrived_at_wrong_trip_destination": self = .arrivedAtWrongTripDestination
        case "user.approaching_trip_stop": self = .approachingTripStop
        case "user.arrived_at_trip_stop": self = .arrivedAtTripStop
        case "user.stopped_trip": self = .stoppedTrip
        default: self = .unknown(rawValue)
        }
    }

    /// The API string, e.g. `user.entered_geofence`.
    public var rawValue: String {
        switch self {
        case .enteredGeofence: return "user.entered_geofence"
        case .exitedGeofence: return "user.exited_geofence"
        case .dwelledInGeofence: return "user.dwelled_in_geofence"
        case .enteredPlace: return "user.entered_place"
        case .exitedPlace: return "user.exited_place"
        case .enteredRegionCountry: return "user.entered_region_country"
        case .exitedRegionCountry: return "user.exited_region_country"
        case .enteredRegionState: return "user.entered_region_state"
        case .exitedRegionState: return "user.exited_region_state"
        case .enteredBeacon: return "user.entered_beacon"
        case .exitedBeacon: return "user.exited_beacon"
        case .startedTrip: return "user.started_trip"
        case .updatedTrip: return "user.updated_trip"
        case .approachingTripDestination: return "user.approaching_trip_destination"
        case .arrivedAtTripDestination: return "user.arrived_at_trip_destination"
        case .arrivedAtWrongTripDestination: return "user.arrived_at_wrong_trip_destination"
        case .approachingTripStop: return "user.approaching_trip_stop"
        case .arrivedAtTripStop: return "user.arrived_at_trip_stop"
        case .stoppedTrip: return "user.stopped_trip"
        case .unknown(let raw): return raw
        }
    }

    public var description: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// A place chain (brand), e.g. `{ "slug": "starbucks", "name": "Starbucks" }`.
public struct Chain: Codable, Equatable, Hashable, Sendable {
    public let slug: String?
    public let name: String?
}

/// A geofence as embedded in events, users and geofence checks.
public struct GeofenceRef: Codable, Equatable, Sendable {
    public let id: String
    public let tag: String?
    public let externalId: String?
    /// Your project and task ids; only there when the geofence has them.
    public let externalProjectId: String?
    public let externalTaskId: String?
    public let description: String?
    /// Not in geofence check results.
    public let metadata: [String: JSONValue]?
}

/// A geofence.
public struct Geofence: Codable, Equatable, Sendable {
    public let id: String
    /// `circle`, `polygon` or `isochrone`.
    public let type: String?
    public let tag: String?
    public let externalId: String?
    /// Your project and task ids, or nil.
    public let externalProjectId: String?
    public let externalTaskId: String?
    public let description: String?
    public let metadata: [String: JSONValue]?
    /// GeoJSON: a Point center for circles, a Polygon or MultiPolygon otherwise.
    public let geometry: JSONValue?
    /// Circles: meters.
    public let radius: Double?
    public let center: GeoPoint?
    /// Isochrones: travel minutes.
    public let minutes: Int?
    /// Isochrones: travel mode.
    public let mode: String?
    public let dwellThresholdMinutes: Int?
    public let enabled: Bool?
    public let userIds: [String]?
    public let stopDetection: Bool?
    public let operatingHours: JSONValue?
    public let timezone: String?
    public let currentlyOperating: Bool?
    public let disableAfter: String?
    public let deleteAfter: String?
    public let createdAt: String?
    public let updatedAt: String?
    /// `searchGeofences` only: meters from `near` to the geofence's edge (0 inside).
    public let distance: Double?
}

/// A place as embedded in track results, users and events.
public struct PlaceRef: Codable, Equatable, Sendable {
    public let id: String?
    public let name: String?
    public let chain: Chain?
    public let categories: [String]?
}

/// A country or state.
public struct Region: Codable, Equatable, Sendable {
    /// `country` or `state`.
    public let type: String?
    public let code: String
    public let name: String
    public let flag: String?
    public let allowed: Bool?
}

/// One geofence, place, region, beacon or trip event.
public struct GeoEvent: Codable, Equatable, Sendable {
    public let id: String
    public let type: EventType
    public let userId: String
    public let deviceId: String?
    public let geofence: GeofenceRef?
    public let place: PlaceRef?
    public let region: Region?
    /// Beacon events: the beacon (free-form; not in the OpenAPI yet).
    public let beacon: JSONValue?
    /// Trip events: the trip (free-form; not in the OpenAPI yet).
    public let trip: JSONValue?
    public let location: GeoPoint?
    public let accuracy: Double?
    /// 3: fully inside allowing for accuracy; 2: inside, the accuracy circle crosses the edge; 1: outside, within accuracy.
    public let confidence: Int?
    /// Dwell and exit events: minutes inside.
    public let duration: Double?
    public let currentlyOperating: Bool?
    /// `unverified`, `accepted` or `rejected`.
    public let verification: String?
    /// When the location was recorded.
    public let createdAt: String?
    /// When the server received it.
    public let actualCreatedAt: String?
    /// Extra data for some event types, e.g. `stopIndex`, `stopCount` and `stop` on trip stop events (see
    /// ``tripStop``). Free-form.
    public let data: JSONValue?

    /// `data` of `user.approaching_trip_stop` and `user.arrived_at_trip_stop`, and of the `user.updated_trip` a
    /// skipped stop sends; nil for other events.
    public var tripStop: TripStopEventData? {
        guard let data = data, data.objectValue?["stop"] != nil,
              let encoded = try? JSONEncoder().encode(data) else { return nil }
        return try? JSONDecoder().decode(TripStopEventData.self, from: encoded)
    }
}

/// ``GeoEvent/tripStop``: which stop a trip stop event is about.
public struct TripStopEventData: Codable, Equatable, Sendable {
    /// From 0.
    public let stopIndex: Int?
    public let stopCount: Int?
    public let stop: TripStop
}

/// The tracked user after a location.
public struct TrackedUser: Codable, Equatable, Sendable {
    public let userId: String
    public let deviceId: String?
    public let description: String?
    public let location: GeoPoint?
    public let accuracy: Double?
    public let stopped: Bool?
    public let geofenceIds: [String]?
    public let geofences: [GeofenceRef]?
    public let place: PlaceRef?
    public let country: Region?
    public let state: Region?
    /// The user's active trip (started, approaching or arrived), or nil. With the SDK's publishable key its stops
    /// have no `metadata`.
    public let trip: Trip?
    public let metadata: [String: JSONValue]?
    /// ISO-8601. The stored location's own time: the `recordedAt` the fix was sent with (taken as now if it was more
    /// than 5 minutes ahead). Nil from servers that don't send it.
    public let recordedAt: String?
    /// ISO-8601. When MapSocket last received a fix for this user, by the server's clock (not the fix's `recordedAt`).
    public let lastSeenAt: String?
    public let updatedAt: String?
    /// Fraud check state for this user; nil when the API didn't send it.
    public let fraud: UserFraud?
}

/// `user.fraud` in a track response.
///
/// The SDK's publishable key gets only `passed` and `device` here; the score, level, signals, reasons, block and
/// bypass state and network facts go to secret-key calls, webhooks and `GET /v1/fraud/users/{userId}` on your server.
/// Both fields are optional and anything else in the object is ignored, so decoding never fails on what the server
/// leaves out or adds.
public struct UserFraud: Codable, Equatable, Sendable {
    /// The user's overall fraud check result, when the API sends one.
    public let passed: Bool?
    /// The latest device attestation (App Attest on iOS); nil when the device hasn't been attested.
    public let device: DeviceAttestation?
}

/// `user.fraud.device`: the server's verdict on the device's last attestation.
public struct DeviceAttestation: Codable, Equatable, Sendable {
    /// `ios` or `android`.
    public let platform: String?
    public let verdict: AttestationVerdict
    /// ISO-8601.
    public let attestedAt: String?
    /// ISO-8601; nil for `unknown`.
    public let expiresAt: String?
}

// Lenient decoding for `user.fraud`: it rides on every track response, so a field that is missing, null or of an
// unexpected type must never make the whole response (or a queued replay) fail to decode. Each field is read on its
// own and falls back to nil (or `.unknown` for a missing verdict); a `device` that isn't an object is nil, and a
// `fraud` that isn't one decodes as empty.
extension UserFraud {
    private enum CodingKeys: String, CodingKey {
        case passed, device
    }

    public init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        self.init(
            passed: (try? c?.decodeIfPresent(Bool.self, forKey: .passed)) ?? nil,
            device: (try? c?.decodeIfPresent(DeviceAttestation.self, forKey: .device)) ?? nil
        )
    }
}

extension DeviceAttestation {
    private enum CodingKeys: String, CodingKey {
        case platform, verdict, attestedAt, expiresAt
    }

    /// A missing or null `verdict` decodes as `.unknown`; a string this SDK doesn't know stays `.other(raw)`. Throws
    /// only when `device` isn't an object at all, which `UserFraud` then reads as no device.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            platform: (try? c.decodeIfPresent(String.self, forKey: .platform)) ?? nil,
            verdict: ((try? c.decodeIfPresent(String.self, forKey: .verdict)) ?? nil).map(AttestationVerdict.init(rawValue:))
                ?? .unknown,
            attestedAt: (try? c.decodeIfPresent(String.self, forKey: .attestedAt)) ?? nil,
            expiresAt: (try? c.decodeIfPresent(String.self, forKey: .expiresAt)) ?? nil
        )
    }
}

/// A device attestation verdict. Unknown values decode as `.other(rawValue)` instead of failing.
public enum AttestationVerdict: Equatable, Hashable, Codable, CustomStringConvertible, Sendable {
    case passed
    case failed
    case unknown
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "passed": self = .passed
        case "failed": self = .failed
        case "unknown": self = .unknown
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .passed: return "passed"
        case .failed: return "failed"
        case .unknown: return "unknown"
        case .other(let raw): return raw
        }
    }

    public var description: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// `POST /v1/track` response: the user after this location and what changed.
public struct TrackResult: Codable, Equatable, Sendable {
    public let user: TrackedUser?
    public let events: [GeoEvent]
    public let geofences: [Geofence]
    public let place: PlaceRef?
    public let country: Region?
    public let state: Region?

    public init(
        user: TrackedUser?,
        events: [GeoEvent] = [],
        geofences: [Geofence] = [],
        place: PlaceRef? = nil,
        country: Region? = nil,
        state: Region? = nil
    ) {
        self.user = user
        self.events = events
        self.geofences = geofences
        self.place = place
        self.country = country
        self.state = state
    }

    enum CodingKeys: String, CodingKey {
        case user, events, geofences, place, country, state
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        user = try c.decodeIfPresent(TrackedUser.self, forKey: .user)
        events = try c.decodeIfPresent([GeoEvent].self, forKey: .events) ?? []
        geofences = try c.decodeIfPresent([Geofence].self, forKey: .geofences) ?? []
        place = try c.decodeIfPresent(PlaceRef.self, forKey: .place)
        country = try c.decodeIfPresent(Region.self, forKey: .country)
        state = try c.decodeIfPresent(Region.self, forKey: .state)
    }
}

/// `GET /v1/context` response: what's at a point. Stateless: no user is updated and no events fire.
public struct ContextResult: Codable, Equatable, Sendable {
    public let geofences: [Geofence]
    public let place: PlaceRef?
    public let country: Region?
    public let state: Region?

    enum CodingKeys: String, CodingKey {
        case geofences, place, country, state
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        geofences = try c.decodeIfPresent([Geofence].self, forKey: .geofences) ?? []
        place = try c.decodeIfPresent(PlaceRef.self, forKey: .place)
        country = try c.decodeIfPresent(Region.self, forKey: .country)
        state = try c.decodeIfPresent(Region.self, forKey: .state)
    }
}

/// A point of interest from `GET /v1/search/places`.
public struct Place: Codable, Equatable, Sendable {
    public let id: String
    public let name: String?
    public let chain: Chain?
    public let categories: [String]?
    /// GeoJSON Point or Polygon.
    public let geometry: JSONValue?
    /// `osm` or `custom`.
    public let source: String?
    /// Meters from `near`.
    public let distance: Double?
}

struct PlacesResponse: Decodable {
    let places: [Place]
}

/// Units for `getElevation`.
public enum ElevationUnits: String, Codable, Sendable {
    case meters = "m"
    case feet = "ft"
}

/// One elevation sample. `elevation` is nil where there's no data.
public struct Elevation: Codable, Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public let elevation: Double?
}

/// `GET /v1/elevation` response, one result per point, in order.
public struct ElevationResult: Codable, Equatable, Sendable {
    /// `m` or `ft`.
    public let units: String
    public let elevations: [Elevation]
}

/// How `getElevationProfile` samples the line. Without one, the API takes 100 evenly spaced samples.
public enum ElevationProfileSampling: Equatable, Sendable {
    /// This many evenly spaced samples, 2–100.
    case samples(Int)
    /// One sample every this many meters (at least 1), plus one at the end; at most 100 samples that way.
    case spacing(Double)
}

/// One sample along an elevation profile.
public struct ElevationProfilePoint: Codable, Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double
    /// Meters along the line from its start.
    public let distance: Double?
    /// Nil where there's no data.
    public let elevation: Double?
}

/// `POST /v1/elevation/profile` response.
public struct ElevationProfile: Codable, Equatable, Sendable {
    /// `m` or `ft`: elevations, min/max, ascent and descent. Distances are always meters.
    public let units: String
    /// The line's length, meters.
    public let length: Double?
    /// The four totals skip samples without data, and are nil when no sample has any.
    public let minElevation: Double?
    public let maxElevation: Double?
    /// Rises of 2 m or more between counted samples, added up.
    public let ascent: Double?
    public let descent: Double?
    public let elevations: [ElevationProfilePoint]

    enum CodingKeys: String, CodingKey {
        case units, length, minElevation, maxElevation, ascent, descent, elevations
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        units = try c.decodeIfPresent(String.self, forKey: .units) ?? "m"
        length = try c.decodeIfPresent(Double.self, forKey: .length)
        minElevation = try c.decodeIfPresent(Double.self, forKey: .minElevation)
        maxElevation = try c.decodeIfPresent(Double.self, forKey: .maxElevation)
        ascent = try c.decodeIfPresent(Double.self, forKey: .ascent)
        descent = try c.decodeIfPresent(Double.self, forKey: .descent)
        elevations = try c.decodeIfPresent([ElevationProfilePoint].self, forKey: .elevations) ?? []
    }
}

/// A point for `checkPoints`.
public struct CheckPoint: Codable, Equatable, Sendable {
    /// Yours, echoed back in the result (≤128 chars).
    public var id: String?
    public var latitude: Double
    public var longitude: Double

    public init(id: String? = nil, latitude: Double, longitude: Double) {
        self.id = id
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// One point's result from `checkPoints` (`POST /v1/geofences/check`), in input order.
public struct PointCheckResult: Codable, Equatable, Sendable {
    public let id: String?
    public let latitude: Double
    public let longitude: Double
    public let inside: Bool
    /// The enabled, live geofences that contain the point.
    public let geofences: [GeofenceRef]

    enum CodingKeys: String, CodingKey {
        case id, latitude, longitude, inside, geofences
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        latitude = try c.decode(Double.self, forKey: .latitude)
        longitude = try c.decode(Double.self, forKey: .longitude)
        geofences = try c.decodeIfPresent([GeofenceRef].self, forKey: .geofences) ?? []
        inside = try c.decodeIfPresent(Bool.self, forKey: .inside) ?? !geofences.isEmpty
    }
}

struct PointCheckResponse: Decodable {
    let results: [PointCheckResult]
}

/// `checkGeofence` (`GET /v1/geofences/{tag}/{externalId}/check`) response.
public struct GeofenceCheckResult: Codable, Equatable, Sendable {
    public let inside: Bool
    /// Meters to the geofence's edge; 0 inside.
    public let distance: Double?
    /// `id`, `tag`, `externalId`, `description`, and `externalProjectId` / `externalTaskId` when it has them.
    public let geofence: GeofenceRef?
}

struct GeofencesResponse: Decodable {
    let geofences: [Geofence]
}

/// Travel modes for trips.
public enum TripMode: String, Codable, Sendable {
    case foot, bike, car, truck, motorbike
}

/// Trip statuses. `expired` is only ever set by the server.
public enum TripStatus: String, Codable, Sendable {
    case started, approaching, arrived, completed, canceled, expired
}

/// A trip's ETA to its destination.
public struct TripETA: Codable, Equatable, Sendable {
    /// Minutes.
    public let duration: Double?
    /// Meters.
    public let distance: Double?
    /// `routing` or `estimate`.
    public let source: String?
}

/// A trip's delay against its scheduled arrival.
public struct TripDelay: Codable, Equatable, Sendable {
    /// Minutes late (negative: early).
    public let scheduledArrivalTimeDelay: Double?
    public let delayed: Bool?
}

/// Trip stop statuses.
public enum TripStopStatus: String, Codable, Sendable {
    case pending, approaching, arrived, skipped
}

/// One of a trip's stops. Stops are set by your backend with its secret key; the app only reads them.
public struct TripStop: Codable, Equatable, Sendable {
    /// From 0.
    public let index: Int
    /// Yours, or nil.
    public let externalId: String?
    /// Geofence stops; nil for a point.
    public let geofenceTag: String?
    public let geofenceExternalId: String?
    /// Where the stop is: the point given, a circle geofence's center, or a point on another geofence.
    public let location: GeoPoint?
    /// Point stops: meters from the point that count as there. Nil for geofence stops.
    public let radius: Double?
    /// See ``TripStopStatus``; kept as a string so new statuses never break decoding.
    public let status: String
    public let approachingAt: String?
    public let arrivedAt: String?
    public let skippedAt: String?
    /// The current stop only: the ETA from the user's last location.
    public let eta: TripETA?

    public var stopStatus: TripStopStatus? { TripStopStatus(rawValue: status) }
}

/// A trip.
public struct Trip: Codable, Equatable, Sendable {
    public let id: String
    public let externalId: String
    public let userId: String
    /// Your project and task ids, or nil. Set by your backend (secret key); the app can't set them.
    public let externalProjectId: String?
    public let externalTaskId: String?
    public let mode: String?
    /// See ``TripStatus``; kept as a string so new statuses never break decoding.
    public let status: String
    public let destinationGeofenceTag: String?
    public let destinationGeofenceExternalId: String?
    public let destinationLocation: GeoPoint?
    public let approachingThreshold: Int?
    public let scheduledArrivalAt: String?
    public let metadata: [String: JSONValue]?
    public let eta: TripETA?
    public let delay: TripDelay?
    public let startedAt: String?
    public let approachingAt: String?
    public let arrivedAt: String?
    public let endedAt: String?
    /// Trips with stops only (nil for a single-destination trip). The last stop is the destination: the trip's
    /// destination fields, `status`, `eta` and `delay` are about it. Stops are set by your backend (secret key).
    public let stops: [TripStop]?
    /// Trips with stops: the first stop still pending or approaching; nil once every stop is done, and for a
    /// single-destination trip.
    public let currentStopIndex: Int?

    public var tripStatus: TripStatus? { TripStatus(rawValue: status) }

    /// The stop at ``currentStopIndex``, if any.
    public var currentStop: TripStop? {
        guard let i = currentStopIndex, let stops = stops, stops.indices.contains(i) else { return nil }
        return stops[i]
    }
}

/// `POST /v1/trips` and `PATCH /v1/trips/{id}` response.
public struct TripResult: Codable, Equatable, Sendable {
    public let trip: Trip
    public let events: [GeoEvent]

    enum CodingKeys: String, CodingKey {
        case trip, events
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trip = try c.decode(Trip.self, forKey: .trip)
        events = try c.decodeIfPresent([GeoEvent].self, forKey: .events) ?? []
    }
}
