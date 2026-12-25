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

/// A geofence as embedded in events and users.
public struct GeofenceRef: Codable, Equatable, Sendable {
    public let id: String
    public let tag: String?
    public let externalId: String?
    public let description: String?
    public let metadata: [String: JSONValue]?
}

/// A geofence.
public struct Geofence: Codable, Equatable, Sendable {
    public let id: String
    /// `circle`, `polygon` or `isochrone`.
    public let type: String?
    public let tag: String?
    public let externalId: String?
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

/// A trip.
public struct Trip: Codable, Equatable, Sendable {
    public let id: String
    public let externalId: String
    public let userId: String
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

    public var tripStatus: TripStatus? { TripStatus(rawValue: status) }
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
