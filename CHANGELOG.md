# Changelog

## 0.2.0 — 2026-12-28

- `getElevationProfile(_:sampling:units:)` and `getElevationProfile(polyline:precision:sampling:units:)`
  (`POST /v1/elevation/profile`): elevation along a line of 2–1,000 coordinates or an encoded polyline, sampled by
  `ElevationProfileSampling` (`.samples(2–100)` or `.spacing(meters)`; default 100 samples). Returns
  `ElevationProfile` (`units`, `length`, `minElevation`, `maxElevation`, `ascent`, `descent`, and
  `ElevationProfilePoint`s with `distance` and `elevation`).
- `searchGeofences(latitude:longitude:radius:tags:limit:)` (`GET /v1/search/geofences`): the project's geofences near
  a point, nearest first. `Geofence` gains `distance` (filled by this call), `externalProjectId` and `externalTaskId`.
- `checkPoints(_:tag:)` (`POST /v1/geofences/check`): which geofences contain each of 1–1,000 `CheckPoint`s, as
  `PointCheckResult`s in input order. `checkGeofence(tag:externalId:latitude:longitude:)`
  (`GET /v1/geofences/{tag}/{externalId}/check`): `GeofenceCheckResult` with `inside`, `distance` to the edge and the
  geofence. Both stateless; checked on the device first (counts, coordinates, id length) and retried like other calls.
  `GeofenceRef` gains `externalProjectId` and `externalTaskId`.
- Trips with stops: `Trip.stops` (`TripStop`, `TripStopStatus`), `Trip.currentStopIndex`, `Trip.currentStop`,
  `Trip.externalProjectId`, `Trip.externalTaskId`; `TrackedUser.trip` (the user's active trip on track responses);
  `GeoEvent.data` and `GeoEvent.tripStop` (`TripStopEventData`); event types `.approachingTripStop` and
  `.arrivedAtTripStop`. All new fields are optional, so responses from an API that leaves them out still decode.
  A switch over `EventType` without a `default` needs the two new cases.
- Creating a trip with stops or external ids needs a secret key, so `TripOptions` has no inputs for them; create
  those trips from your backend. The README lists the `403 secret_key_required` cases an app can meet.

## 0.1.2 — 2026-12-24

- Track calls now send `speed` (m/s) and `course` (degrees) from the fix, left out when CoreLocation reports them as
  unknown. `speed` was already read from the fix but not sent. `LocationFix` gains `course`.
- Track calls send `emulator` (iOS Simulator) and `rooted` (best-effort jailbreak check) for MapSocket's fraud score.
  They never block or change anything on the device. `DeviceInfo` gains `emulator` and `rooted`.

## 0.1.1 — 2026-12-11

- Minimum iOS is now 15. Current Xcode can no longer build for iOS 14, so CocoaPods could not validate 0.1.0.
- Live API test (`LiveAPITests`), run only when `MAPSOCKET_LIVE_PK` is set.

## 0.1.0 — 2026-12-11

First release.

- `MapSocket.initialize(publishableKey:options:)` with `baseUrl`, `logLevel`, `timeout`; refuses secret (`sk_`) keys.
- User state: `setUserId`, `getUserId`, `setDescription`, `setMetadata`, persisted in `UserDefaults`.
- `requestPermissions(background:)` (When In Use, then Always), async and completion-handler variants.
- `trackOnce()` (async and completion-handler variants) and background tracking with `startTracking(options:)` /
  `stopTracking()` / `isTracking`: presets `efficient` (significant-change), `responsive`, `continuous`, or custom
  `desiredIntervalSeconds` / `distanceFilterMeters` / `desiredAccuracy`. Tracking resumes after an app restart.
- Skip rules (fixes older than 2 minutes or less accurate than 1,000 m are not sent), stationary detection
  (`stopped=true`), `foreground` from app state, `mocked` from `isSimulatedBySoftware` (iOS 15+), device fields filled in.
- Offline queue: failed track calls (up to 50, oldest dropped) are kept in Application Support and replayed in order
  with their original `recordedAt`.
- Retries with exponential backoff and jitter on 429 `rate_limited` (honouring `Retry-After`), 502/503/504 and network
  errors.
- `MapSocketDelegate` and `MapSocket.events` (`AsyncStream`).
- `getContext`, `searchPlaces`, `getElevation`, `startTrip`, `updateTrip`, `completeTrip`, `cancelTrip`.
- Swift Package (iOS 14+, Swift 5.9) and CocoaPods podspec.
