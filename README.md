# MapSocket iOS SDK

Location tracking, geofence events, trips, places and elevation for iOS apps, on the
[MapSocket API](https://mapsocket.com/docs/api/).

- Background tracking with battery-aware presets: `efficient`, `responsive`, `continuous`
- Geofence, place, country/state and trip events, through a delegate or an `AsyncStream`
- Offline queue (replayed in order), automatic retries, stationary detection, mock-location flag
- `getContext`, `searchPlaces`, `getElevation`, trips
- iOS 15+, Swift 5.9, no dependencies

## Install

**Swift Package Manager.** In Xcode: File → Add Package Dependencies… →
`https://github.com/mapsocket/mapsocket-ios`, then add the `MapSocket` library. Or in `Package.swift`:

```swift
.package(url: "https://github.com/mapsocket/mapsocket-ios", from: "0.1.2")
```

**CocoaPods.**

```ruby
pod 'MapSocket', :git => 'https://github.com/mapsocket/mapsocket-ios.git', :tag => '0.1.2'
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

### Context, places, elevation, trips

```swift
let context = try await MapSocket.getContext(latitude: 38.7101, longitude: -9.1405)
let cafes = try await MapSocket.searchPlaces(latitude: 51.5072, longitude: -0.1276, radius: 500, limit: 10,
                                             categories: ["cafe"])
let heights = try await MapSocket.getElevation([Coordinate(latitude: 27.9881, longitude: 86.925)], units: .meters)

let trip = try await MapSocket.startTrip(TripOptions(
    externalId: "order-5521",
    destinationGeofenceTag: "store",
    destinationGeofenceExternalId: "lisbon-chiado",
    mode: .bike
))
// Keep tracking on: each location updates the ETA; arrival events come through MapSocket.events.
_ = try await MapSocket.completeTrip()      // or cancelTrip(), or updateTrip(TripUpdate(status: .arrived))
```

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
- `emulator`: `true` in the iOS Simulator. `rooted`: a best-effort jailbreak check (files such as
  `/Applications/Cydia.app`, `/bin/bash`, `/var/jb`, or the app being able to write to `/private`); not sent from the
  Simulator or when an iPad app runs on a Mac. Both only add to MapSocket's server-side fraud score: the SDK never
  blocks or behaves differently on the device because of them. No extra permissions or Info.plist entries needed.
- Failed calls that can succeed later (offline, 429 `rate_limited`, 502/503/504) are queued — up to 50, oldest dropped,
  in `Application Support/MapSocket/queue.json` — and replayed in order, with their original `recordedAt`, before the
  next location is sent. Calls the API rejects for good (4xx) are not queued.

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
    timeout: 10                                            // seconds per request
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
