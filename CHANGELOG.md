# Changelog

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
