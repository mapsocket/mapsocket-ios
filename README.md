# MapSocket iOS SDK

Location tracking, geofence events, trips, places and elevation for iOS apps, on the
[MapSocket API](https://mapsocket.com/docs/api/).

- Background tracking with battery-aware presets: `efficient`, `responsive`, `continuous`
- Geofence, place, country/state and trip events, through a delegate or an `AsyncStream`
- Offline queue (replayed in order), automatic retries, stationary detection, mock-location flag
- Optional device attestation with Apple's App Attest, for MapSocket's fraud checks
- `getContext`, `searchPlaces`, `getElevation`, `getElevationProfile`, `searchGeofences`, `checkPoints`,
  `checkGeofence`, trips (with stops your backend sets)
- iOS 15+, Swift 5.9, no dependencies

## Install

**Swift Package Manager.** In Xcode: File → Add Package Dependencies… →
`https://github.com/mapsocket/mapsocket-ios`, then add the `MapSocket` library. Or in `Package.swift`:

```swift
.package(url: "https://github.com/mapsocket/mapsocket-ios", from: "0.3.0")
```

**CocoaPods.**

```ruby
pod 'MapSocket', :git => 'https://github.com/mapsocket/mapsocket-ios.git', :tag => 'v0.3.0'
```

(Nothing is published to a registry yet.)

### Info.plist

Add these keys to your app's Info.plist (see [`Examples/MapSocketExample/Info.plist`](Examples/MapSocketExample/Info.plist)):

| Key | Why |
|---|---|
| `NSLocationWhenInUseUsageDescription` | Shown when asking for location while the app is in use. Required. |
| `NSLocationAlwaysAndWhenInUseUsageDescription` | Shown when asking for Always (background) access. Required for background tracking. |
| `UIBackgroundModes` → `location` | Lets `responsive` and `continuous` keep tracking in the background (Xcode: Signing & Capabilities → Background Modes → Location updates). |

Without `UIBackgroundModes` → `location`, the SDK never sets `allowsBackgroundLocationUpdates` (it would crash), so
standard updates stop when the app goes to the background; `efficient` (significant-change) still works.

## Quick start

Use your **publishable** key (`pk_live_…`). The SDK refuses secret keys: `initialize` throws
`secret_key_not_allowed` ("Secret keys must never ship in apps; use a publishable key (pk_live_…)").

```swift
import MapSocket
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Call this at launch, every launch: when iOS relaunches the app for a location event,
        // this is what resumes tracking.
        try? MapSocket.initialize(publishableKey: "pk_live_example")
        return true
    }
}
```

```swift
MapSocket.setUserId("courier-118")                  // required before tracking; persisted
MapSocket.setDescription("Courier 118")
MapSocket.setMetadata(["vehicle": "bike", "shift": 2])

let status = await MapSocket.requestPermissions(background: true)   // .foreground / .background / .denied …

// One location now
let result = try await MapSocket.trackOnce()
for event in result.events where event.type == .enteredGeofence {
    print("Entered", event.geofence?.externalId ?? "")
}

// Background tracking (persisted: resumes after an app restart)
try MapSocket.startTracking(options: .responsive)
MapSocket.isTracking        // true
MapSocket.stopTracking()
```

### Listening

```swift
// AsyncStream — every access returns an independent stream
Task {
    for await event in MapSocket.events {
        switch event {
        case .events(let events, let user): print(events.map(\.type.rawValue), user?.geofenceIds ?? [])
        case .location(let update):         print(update.status, update.location.latitude, update.stopped)
        case .error(let error):             print(error.code, error.message)
        }
    }
}

// Or a delegate (held weakly; called on the main thread; every method is optional)
final class Listener: MapSocketDelegate {
    func didReceiveEvents(_ events: [GeoEvent], user: TrackedUser?) { }
    func didUpdateLocation(_ update: LocationUpdate) { }
    func didFail(_ error: MapSocketError) { }
}
MapSocket.delegate = listener
```

### Context, places, elevation, geofences, trips

```swift
let context = try await MapSocket.getContext(latitude: 38.7101, longitude: -9.1405)
let cafes = try await MapSocket.searchPlaces(latitude: 51.5072, longitude: -0.1276, radius: 500, limit: 10,
                                             categories: ["cafe"])
let heights = try await MapSocket.getElevation([Coordinate(latitude: 27.9881, longitude: 86.925)], units: .meters)

// Elevation along a line: 2–1,000 points (or an encoded polyline), at most 100 samples
let profile = try await MapSocket.getElevationProfile(
    [Coordinate(latitude: 46.5197, longitude: 6.6323), Coordinate(latitude: 46.0207, longitude: 7.7491)],
    sampling: .samples(50)                       // or .spacing(250) meters; default 100 samples
)
print(profile.length ?? 0, profile.ascent ?? 0, profile.elevations.map(\.elevation))
let fromPolyline = try await MapSocket.getElevationProfile(polyline: "_p~iF~ps|U_ulLnnqC", precision: 5)

// The project's geofences near a point, nearest first, each with `distance` to its edge (0 inside)
let nearby = try await MapSocket.searchGeofences(latitude: 38.7102, longitude: -9.1404, radius: 2000,
                                                 tags: ["store"], limit: 20)

// Stateless checks: no user is updated and no events fire
let results = try await MapSocket.checkPoints([
    CheckPoint(id: "order-1", latitude: 38.7102, longitude: -9.1404),
    CheckPoint(id: "order-2", latitude: 38.7369, longitude: -9.1427),
], tag: "zone")                                  // 1–1,000 points, results in input order
let check = try await MapSocket.checkGeofence(tag: "store", externalId: "lisbon-chiado",
                                              latitude: 38.7102, longitude: -9.1404)
print(check.inside, check.distance ?? 0)         // meters to the edge; a 404 not_found if there's no such geofence

let trip = try await MapSocket.startTrip(TripOptions(
    externalId: "order-5521",
    destinationGeofenceTag: "store",
    destinationGeofenceExternalId: "lisbon-chiado",
    mode: .bike
))
// Keep tracking on: each location updates the ETA; arrival events come through MapSocket.events.
_ = try await MapSocket.completeTrip()      // or cancelTrip(), or updateTrip(TripUpdate(status: .arrived))
```

#### Trips with stops

Your backend can create a trip with up to 25 stops (geofences or points), and link a trip to your own project and
task ids (`externalProjectId`, `externalTaskId`). Both need a secret key, so the SDK has no inputs for them:
`TripOptions` can't carry `stops` or external ids, and must not, since secret keys never ship in apps. Create those
trips on your server; the app then just keeps tracking and reads their progress:

```swift
let result = try await MapSocket.trackOnce()
if let trip = result.user?.trip, let stops = trip.stops {        // the user's active trip, if any
    print("Stop \((trip.currentStopIndex ?? stops.count) + 1) of \(stops.count)", trip.currentStop?.eta?.duration ?? 0)
}
for event in result.events where event.type == .arrivedAtTripStop {
    print("Arrived at stop", event.tripStop?.stopIndex ?? 0, event.tripStop?.stop.externalId ?? "")
}
```

- `Trip.stops` (`TripStop`: `index`, `externalId`, `geofenceTag`, `geofenceExternalId`, `location`, `radius`,
  `status` / `stopStatus`, `approachingAt`, `arrivedAt`, `skippedAt`, `eta`), `Trip.currentStopIndex`,
  `Trip.currentStop`, `Trip.externalProjectId`, `Trip.externalTaskId`. All nil for a single-destination trip, and
  when the API doesn't send them. A publishable key sees stops without their `metadata`.
- `TrackedUser.trip`: the user's active trip (started, approaching or arrived), on every track response.
- Events `.approachingTripStop` and `.arrivedAtTripStop`; `GeoEvent.tripStop` reads their `data` (`stopIndex`,
  `stopCount`, `stop`), and that of the `user.updated_trip` a skipped stop sends. `GeoEvent.data` has it raw.
- With the SDK's key, the API answers `403 secret_key_required` to `startTrip` with the `externalId` of a trip that
  has stops or is linked to a task, and to `updateTrip(TripUpdate(status: .arrived))` on a trip with stops (it would
  skip the stops still ahead). Changing the destination of a trip with stops is a `400`. Completing and canceling work as
  usual.

Completion-handler variants exist for `trackOnce(completion:)` and `requestPermissions(background:completion:)`
(called on the main thread).

## Tracking presets

| Preset | iOS mechanism | Cadence | Stationary |
|---|---|---|---|
| `.efficient` | Significant-change service | iOS decides: ~every 500 m, at most ~every 5 min | — |
| `.responsive` | Standard updates, `distanceFilter` 50 m, best accuracy, auto-pause on | ~every 2.5 min while moving | Sends one `stopped=true`, then stops GPS until the device leaves a ~100 m region |
| `.continuous` | Standard updates, `distanceFilter` 10 m, best accuracy, never pauses | ~every 30 s | Keeps sending |

Custom: `TrackingOptions(desiredIntervalSeconds:distanceFilterMeters:desiredAccuracy:stopWhenStationary:useSignificantLocationChanges:)`,
or copy a preset and change a field. `desiredAccuracy` is `.high` (GPS), `.medium` (~10 m) or `.low` (~100 m).

With Always permission, `responsive` and `continuous` also run the significant-change service, so iOS relaunches the
app after it was terminated; the app's `initialize` call then resumes tracking. `allowsBackgroundLocationUpdates` is
set only with Always permission and the `location` background mode.

### What gets sent

- Fixes older than 2 minutes or less accurate than 1,000 m are never sent (`trackOnce` throws `location_skipped`).
- `stopped=true` once the device has stayed within ~75 m for 3 minutes.
- `foreground` from the app state; `mocked` from `CLLocation.sourceInformation.isSimulatedBySoftware`;
  `deviceType`, `deviceOS`, `deviceMake`, `deviceModel` and a per-install `deviceId` filled in.
- `speed` (m/s) and `course` (degrees, 0–360) from the fix; left out when CoreLocation reports them as unknown
  (negative value or negative accuracy).
- `timeZone`: the device's IANA time zone (`TimeZone.autoupdatingCurrent.identifier`, e.g. `Europe/Lisbon`, so it
  follows zone changes while the app runs), which the server compares with the location. Left out when empty.
- `emulator`: `true` in the iOS Simulator. `rooted`: a best-effort jailbreak check (files such as
  `/Applications/Cydia.app`, `/bin/bash`, `/var/jb`, or the app being able to write to `/private`); not sent from the
  Simulator or when an iPad app runs on a Mac. Both only add to MapSocket's server-side fraud score: the SDK never
  blocks or behaves differently on the device because of them. No extra permissions or Info.plist entries needed.
- Failed calls that can succeed later (offline, 429 `rate_limited`, 502/503/504) are queued — up to 50, oldest dropped,
  in `Application Support/MapSocket/queue.json` — and replayed in order, with their original `recordedAt`, before the
  next location is sent. Calls the API rejects for good (4xx) are not queued.

## Device attestation (App Attest)

Off by default. Turn it on to have the SDK prove to MapSocket that track calls come from your genuine app on a real
Apple device, using Apple's [App Attest](https://developer.apple.com/documentation/devicecheck/establishing-your-app-s-integrity):

```swift
try MapSocket.initialize(publishableKey: "pk_live_example", options: MapSocketOptions(attestation: true))
```

Set up, once:

1. **Xcode:** Signing & Capabilities → + Capability → **App Attest**. This adds the entitlement
   `com.apple.developer.devicecheck.appattest-environment` (`development` or `production`; MapSocket accepts both).
2. **MapSocket dashboard:** Settings → Geofencing → fraud → device integrity: set your **Team ID** and your app's
   **bundle ID**.

What the SDK does:

- Generates one App Attest key per install and keeps its key id in the Keychain (this device only, not synced).
- Attests the key once (`POST /v1/fraud/attest` with an attestation), then sends assertions. Each attempt starts with
  a one-time challenge (`POST /v1/fraud/challenge`); `clientDataHash` is the SHA-256 of the nonce.
- Runs at start-up (`initialize`, or `setUserId` if no user id was set yet) and again on the first track call once a
  verdict is close to expiring: `max(10 min, 10 % of its lifetime)` before `expiresAt`, so there is no gap without a
  verdict. The lifetime comes from server times, so a wrong device clock doesn't shift it, and a stored retry time
  implausibly far ahead (left by a clock that was set ahead) is ignored. After an `unknown` verdict or an error it waits 1 h, doubling up to 24 h. If the project
  isn't set up (`409 attestation_off` / `attestation_not_configured`) or the plan doesn't include it
  (`402 plan_limit`), it waits 24 h; the SDK logs a warning for the 409s. A `429 rate_limited` from either call (the
  server allows 10 challenges a minute per device and 60 per client address) is a backoff, not a failed attestation:
  it waits the usual backoff (from 1 h) or the `Retry-After`, whichever is longer, and keeps the key.
- If Apple reports the key invalid (`DCError.invalidKey`, e.g. after a restore) or MapSocket doesn't know it
  (`409 attestation_key_unknown`), it discards the key and starts again with a new one, once per attempt.
- Never blocks or delays tracking: it runs in the background and track calls go out regardless.
- Skips silently in the Simulator, on a Mac (Mac Catalyst or an iPad app on a Mac) and on devices without App Attest.
- Needs no permission or Info.plist entry.

The verdict comes back on track responses as `result.user?.fraud?.device`: `platform`, `verdict` (`.passed`,
`.failed`, `.unknown`), `attestedAt`, `expiresAt`. Like `emulator` and `rooted`, it only feeds MapSocket's
server-side fraud checks; the SDK doesn't change behaviour on the device because of it. With the SDK's publishable
key, `user.fraud` holds only `passed` and `device`; the score, signals and block state are for your server (secret
key, webhooks, `GET /v1/fraud/users/{userId}`).

## Errors

Everything throws or reports one type:

```swift
public struct MapSocketError: Error {
    public let status: Int            // HTTP status; 0 for errors on the device
    public let code: String           // API code (invalid_request, plan_limit, rate_limited, …) or SDK code
    public let message: String
    public let retryAfter: TimeInterval?
}
```

SDK codes (`status == 0`): `secret_key_not_allowed`, `invalid_key`, `not_initialized`, `missing_user_id`,
`permission_denied`, `location_unavailable`, `location_skipped`, `invalid_request`, `network_error`,
`invalid_response`, `cancelled`. Requests are retried automatically (up to 3 times, exponential backoff with jitter,
honouring `Retry-After`) only on 429 `rate_limited`, 502/503/504 and network errors.

## Options

```swift
try MapSocket.initialize(publishableKey: "pk_live_example", options: MapSocketOptions(
    baseUrl: URL(string: "https://api.mapsocket.com")!,   // default
    logLevel: .warning,                                    // .none, .error, .warning, .info, .debug
    timeout: 10,                                           // seconds per request
    attestation: false                                     // App Attest device attestation (see above)
))
```

## Package layout

- `Sources/MapSocketCore` — networking, retries, offline queue, skip rules, stationary detection, models. Pure Swift:
  builds and tests on macOS and Linux.
- `Sources/MapSocket` — the `MapSocket` facade and the CoreLocation / UIKit glue (`#if os(iOS)`).
- `Tests/` — XCTest against a mocked `URLProtocol`; no live calls.
- `Examples/MapSocketExample` — SwiftUI example app.

```sh
swift test                                                                     # macOS / Linux
xcodebuild test -scheme MapSocket -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

## Links

- API reference: https://mapsocket.com/docs/api/
- Licence: MIT
