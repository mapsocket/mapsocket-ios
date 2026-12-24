import Foundation

/// One location fix from the OS, before the SDK decides what to do with it.
public struct LocationFix: Codable, Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    /// Horizontal accuracy in meters; negative means invalid (CoreLocation's convention).
    public var accuracy: Double
    /// When the fix was recorded.
    public var timestamp: Date
    /// Meters per second; nil when unknown.
    public var speed: Double?
    /// iOS 15+: `CLLocation.sourceInformation.isSimulatedBySoftware`. Nil when the OS can't tell (iOS 14).
    public var isSimulated: Bool?
    /// Direction of travel in degrees from true north (0–360); nil when unknown.
    public var course: Double?

    public init(
        latitude: Double,
        longitude: Double,
        accuracy: Double,
        timestamp: Date,
        speed: Double? = nil,
        isSimulated: Bool? = nil,
        course: Double? = nil
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracy = accuracy
        self.timestamp = timestamp
        self.speed = speed
        self.isSimulated = isSimulated
        self.course = course
    }
}

/// Maps CoreLocation's raw speed and course to optional values: CoreLocation reports "unknown" as a negative number
/// (or a negative accuracy), and those are left out of the track call rather than sent.
public enum FixSignals {
    /// Meters per second, or nil when `speed` or `speedAccuracy` is negative (invalid) or not a finite number.
    public static func speed(_ speed: Double, accuracy: Double? = nil) -> Double? {
        guard speed.isFinite, speed >= 0 else { return nil }
        if let accuracy = accuracy, !(accuracy >= 0) { return nil }
        return speed
    }

    /// Degrees from true north (0–360), or nil when `course` or `courseAccuracy` is negative (invalid), out of range
    /// or not a finite number.
    public static func course(_ course: Double, accuracy: Double? = nil) -> Double? {
        guard course.isFinite, course >= 0, course <= 360 else { return nil }
        if let accuracy = accuracy, !(accuracy >= 0) { return nil }
        return course
    }
}

/// What the SDK did with one fix.
public enum LocationUpdateStatus: String, Codable, Sendable {
    /// Sent to MapSocket.
    case sent
    /// Couldn't be sent (offline, rate limited, server error); queued and replayed later in order.
    case queued
    /// Not sent: too old, too inaccurate, throttled, or stationary with `stopWhenStationary`.
    case skipped
    /// Rejected for good (bad request, bad key, plan limit); not queued.
    case failed
}

/// Why a fix wasn't sent.
public enum SkipReason: String, Codable, Sendable {
    /// Coordinates out of range or negative accuracy.
    case invalid
    /// Recorded more than 2 minutes ago.
    case tooOld = "too_old"
    /// Less accurate than 1,000 m.
    case tooInaccurate = "too_inaccurate"
    /// Less than `desiredIntervalSeconds` since the last sent location.
    case throttled
    /// Stationary: a stopped location was already sent from here.
    case stationary

    public var message: String {
        switch self {
        case .invalid: return "The location fix is invalid."
        case .tooOld: return "The location fix is more than 2 minutes old."
        case .tooInaccurate: return "The location fix is less accurate than 1,000 m."
        case .throttled: return "Less than desiredIntervalSeconds since the last location was sent."
        case .stationary: return "Stationary: a stopped location was already sent from here."
        }
    }
}

/// One fix and what the SDK did with it (delegate `didUpdateLocation` / `MapSocketEvent.location`).
public struct LocationUpdate: Codable, Equatable, Sendable {
    public let location: LocationFix
    /// The SDK judged the device stationary (`stopped=true` was or would have been sent).
    public let stopped: Bool
    public let status: LocationUpdateStatus
    /// Why it was skipped, when `status == .skipped`.
    public let skipReason: SkipReason?

    public init(location: LocationFix, stopped: Bool, status: LocationUpdateStatus, skipReason: SkipReason? = nil) {
        self.location = location
        self.stopped = stopped
        self.status = status
        self.skipReason = skipReason
    }
}

/// The spec's skip rules: never send a fix older than 2 minutes or less accurate than 1,000 m.
public enum LocationRules {
    public static let maxAge: TimeInterval = 120
    public static let maxAccuracyMeters: Double = 1000

    public static func skipReason(for fix: LocationFix, now: Date) -> SkipReason? {
        guard fix.latitude.isFinite, fix.longitude.isFinite,
              abs(fix.latitude) <= 90, abs(fix.longitude) <= 180,
              fix.accuracy.isFinite, fix.accuracy >= 0 else {
            return .invalid
        }
        if now.timeIntervalSince(fix.timestamp) > maxAge {
            return .tooOld
        }
        if fix.accuracy > maxAccuracyMeters {
            return .tooInaccurate
        }
        return nil
    }

    /// Haversine distance in meters.
    public static func distanceMeters(_ a: Coordinate, _ b: Coordinate) -> Double {
        let r = 6_371_008.8
        let toRad = Double.pi / 180
        let dLat = (b.latitude - a.latitude) * toRad
        let dLng = (b.longitude - a.longitude) * toRad
        let s = sin(dLat / 2) * sin(dLat / 2) +
            cos(a.latitude * toRad) * cos(b.latitude * toRad) * sin(dLng / 2) * sin(dLng / 2)
        return 2 * r * asin(min(1, sqrt(s)))
    }
}

/// Stationary detection. The first fix sets an anchor. A later fix within `radiusMeters` of it (or within its own
/// accuracy, capped at `maxAccuracyRadiusMeters`) and not moving faster than `movingSpeed` keeps the anchor; once the
/// device has stayed for `duration` it is stopped. Anything else moves the anchor to the new fix.
public struct StationaryDetector: Equatable {
    public var radiusMeters: Double
    public var maxAccuracyRadiusMeters: Double
    public var duration: TimeInterval
    public var movingSpeed: Double
    public private(set) var anchor: LocationFix?

    public init(
        radiusMeters: Double = 75,
        maxAccuracyRadiusMeters: Double = 200,
        duration: TimeInterval = 180,
        movingSpeed: Double = 1.0
    ) {
        self.radiusMeters = radiusMeters
        self.maxAccuracyRadiusMeters = maxAccuracyRadiusMeters
        self.duration = duration
        self.movingSpeed = movingSpeed
    }

    /// Feeds one fix; returns whether the device is stopped.
    public mutating func update(with fix: LocationFix) -> Bool {
        guard let a = anchor else {
            anchor = fix
            return false
        }
        let threshold = max(radiusMeters, min(fix.accuracy, maxAccuracyRadiusMeters))
        let distance = LocationRules.distanceMeters(
            Coordinate(latitude: a.latitude, longitude: a.longitude),
            Coordinate(latitude: fix.latitude, longitude: fix.longitude)
        )
        let moving = (fix.speed ?? 0) >= movingSpeed
        if distance > threshold || moving || fix.timestamp < a.timestamp {
            anchor = fix
            return false
        }
        return fix.timestamp.timeIntervalSince(a.timestamp) >= duration
    }

    public mutating func reset() {
        anchor = nil
    }
}

/// Decides, fix by fix, whether background tracking sends a location. Pure logic; no CoreLocation.
public struct TrackingDecider {
    public enum Decision: Equatable, Sendable {
        case skip(SkipReason, stopped: Bool)
        /// Send it. `stationaryChanged`: the stopped state differs from the last sent location.
        case send(stopped: Bool, stationaryChanged: Bool)
    }

    public let options: TrackingOptions
    public private(set) var detector: StationaryDetector
    public private(set) var lastFix: LocationFix?
    public private(set) var lastSentAt: Date?
    public private(set) var lastSentStopped: Bool?

    public init(options: TrackingOptions, detector: StationaryDetector = StationaryDetector()) {
        self.options = options
        self.detector = detector
    }

    public mutating func evaluate(_ fix: LocationFix, now: Date) -> Decision {
        if let reason = LocationRules.skipReason(for: fix, now: now) {
            return .skip(reason, stopped: lastSentStopped ?? false)
        }
        lastFix = fix
        let stopped = detector.update(with: fix)
        let changed = (lastSentStopped ?? false) != stopped
        if lastSentAt == nil || changed {
            recordSent(stopped: stopped, at: now)
            return .send(stopped: stopped, stationaryChanged: changed)
        }
        if stopped && options.stopWhenStationary {
            return .skip(.stationary, stopped: true)
        }
        if !options.useSignificantLocationChanges, let last = lastSentAt,
           now.timeIntervalSince(last) < options.desiredIntervalSeconds {
            return .skip(.throttled, stopped: stopped)
        }
        recordSent(stopped: stopped, at: now)
        return .send(stopped: stopped, stationaryChanged: false)
    }

    /// With a distance filter, a device that stays put gets no fixes, so stationary detection would never fire. When
    /// no fix has arrived for the detector's duration, this returns the last fix re-stamped to `now` (the device moved
    /// less than the distance filter since then); evaluating it yields `stopped=true`. Nil when not applicable.
    public func idleFix(now: Date) -> LocationFix? {
        guard !options.useSignificantLocationChanges, let last = lastFix else { return nil }
        guard now.timeIntervalSince(last.timestamp) >= detector.duration else { return nil }
        if options.stopWhenStationary && lastSentStopped == true { return nil }
        var fix = last
        fix.timestamp = now
        fix.speed = nil
        fix.course = nil
        return fix
    }

    /// Records a location sent outside `evaluate` (e.g. `trackOnce`), so throttling and stop transitions stay right.
    public mutating func recordSent(stopped: Bool, at date: Date) {
        lastSentAt = date
        lastSentStopped = stopped
    }

    /// Feeds a fix to the stationary detector only (used by `trackOnce`); returns whether the device is stopped.
    public mutating func observe(_ fix: LocationFix) -> Bool {
        lastFix = fix
        return detector.update(with: fix)
    }
}

/// Device fields sent with every track call.
public struct DeviceInfo: Equatable, Sendable {
    /// `iOS`, `Android`, `Web` or `Other`.
    public var deviceType: String
    public var deviceOS: String
    public var deviceMake: String
    public var deviceModel: String
    /// Running in the iOS Simulator. Nil when not checked (non-iOS platforms).
    public var emulator: Bool?
    /// Best-effort jailbreak check (known jailbreak files, or writable `/private`). Nil when not checked (Simulator,
    /// Mac, non-iOS platforms).
    public var rooted: Bool?

    public init(
        deviceType: String,
        deviceOS: String,
        deviceMake: String,
        deviceModel: String,
        emulator: Bool? = nil,
        rooted: Bool? = nil
    ) {
        self.deviceType = deviceType
        self.deviceOS = deviceOS
        self.deviceMake = deviceMake
        self.deviceModel = deviceModel
        self.emulator = emulator
        self.rooted = rooted
    }

    /// This device: OS version from `ProcessInfo`, model identifier (e.g. `iPhone15,2`) from `uname`, plus the
    /// Simulator and jailbreak signals.
    public static var current: DeviceInfo {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let os = "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        #if os(iOS)
        let type = "iOS"
        #else
        let type = "Other"
        #endif
        return DeviceInfo(
            deviceType: type,
            deviceOS: os,
            deviceMake: "Apple",
            deviceModel: modelIdentifier(),
            emulator: DeviceSignals.isSimulator,
            rooted: DeviceSignals.isJailbroken()
        )
    }

    static func modelIdentifier() -> String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !sim.isEmpty {
            return sim
        }
        #if canImport(Darwin)
        var info = utsname()
        uname(&info)
        var bytes: [UInt8] = []
        for child in Mirror(reflecting: info.machine).children {
            var byte: UInt8 = 0
            if let v = child.value as? Int8 {
                byte = UInt8(bitPattern: v)
            } else if let v = child.value as? UInt8 {
                byte = v
            }
            if byte == 0 { break }
            bytes.append(byte)
        }
        let s = String(decoding: bytes, as: UTF8.self)
        return s.isEmpty ? "unknown" : String(s.prefix(64))
        #else
        return "unknown"
        #endif
    }
}

/// The `POST /v1/track` body. Codable so failed calls can be queued on disk and replayed unchanged.
public struct TrackRequest: Codable, Equatable, Sendable {
    public var userId: String
    public var latitude: Double
    public var longitude: Double
    public var accuracy: Double?
    public var deviceId: String?
    public var stopped: Bool?
    public var foreground: Bool?
    public var description: String?
    public var metadata: [String: JSONValue]?
    public var deviceType: String?
    public var deviceOS: String?
    public var deviceMake: String?
    public var deviceModel: String?
    public var mocked: Bool?
    /// Meters per second from the fix; omitted when unknown.
    public var speed: Double?
    /// Degrees (0–360) from the fix; omitted when unknown.
    public var course: Double?
    /// Running in the iOS Simulator.
    public var emulator: Bool?
    /// Best-effort jailbreak check. A weak signal for the server's fraud score; nothing changes on the device.
    public var rooted: Bool?
    /// The device's IANA time zone (e.g. `Europe/Lisbon`), compared with the location by the server's fraud checks.
    /// The server ignores names it doesn't know; it rejects only values over 64 characters, which are never sent.
    public var timeZone: String?
    /// ISO-8601, when the fix was recorded. Replayed queue entries keep their original value.
    public var recordedAt: String?

    /// Builds the body for one fix. `mocked` comes from the OS (`isSimulated`); omitted when the OS can't tell.
    /// `speed` / `course` are omitted when unknown; `emulator` / `rooted` when they weren't checked; `timeZone` when nil,
    /// empty or longer than 64 characters.
    public static func make(
        fix: LocationFix,
        userId: String,
        stopped: Bool,
        foreground: Bool,
        deviceId: String?,
        description: String?,
        metadata: [String: JSONValue]?,
        device: DeviceInfo,
        timeZone: String? = nil
    ) -> TrackRequest {
        TrackRequest(
            userId: userId,
            latitude: fix.latitude,
            longitude: fix.longitude,
            accuracy: fix.accuracy >= 0 ? fix.accuracy : nil,
            deviceId: deviceId,
            stopped: stopped,
            foreground: foreground,
            description: description,
            metadata: metadata,
            deviceType: device.deviceType,
            deviceOS: String(device.deviceOS.prefix(64)),
            deviceMake: String(device.deviceMake.prefix(64)),
            deviceModel: String(device.deviceModel.prefix(64)),
            mocked: fix.isSimulated,
            speed: fix.speed.flatMap { FixSignals.speed($0) },
            course: fix.course.flatMap { FixSignals.course($0) },
            emulator: device.emulator,
            rooted: device.rooted,
            timeZone: timeZone.flatMap { $0.isEmpty || $0.count > 64 ? nil : $0 },
            recordedAt: ISO8601.string(from: fix.timestamp)
        )
    }
}

enum ISO8601 {
    static func string(from date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    /// Parses an ISO-8601 timestamp with or without fractional seconds.
    static func date(from string: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: string) {
            return d
        }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: string)
    }
}
