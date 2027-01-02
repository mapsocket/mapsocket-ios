# Changelog

## 0.3.0 — 2027-01-02

- Track calls send `timeZone`, the device's IANA time zone (`TimeZone.autoupdatingCurrent.identifier`, which
  follows zone changes while the app runs), for MapSocket's time-zone mismatch check; left out when empty.
- Device attestation with Apple's App Attest, opt-in with `MapSocketOptions(attestation: true)` (default off; nothing
  changes for existing apps). One key per install, its key id in the Keychain (this device only); attested once, then
  assertions, against `POST /v1/fraud/challenge` and `POST /v1/fraud/attest`. Runs in the background at start-up and
  shortly before the verdict expires (`max(10 min, 10 %` of its lifetime, from server times), with backoff (1 h
  doubling to 24 h; 24 h when the project isn't set up or is on the free Sandbox), re-keys once on
  `DCError.invalidKey` or `409 attestation_key_unknown`, never delays tracking, and skips silently in the Simulator,
  on a Mac and on unsupported devices. Needs the App Attest capability and the
  Team ID and bundle ID in the MapSocket dashboard (see the README).
- Track responses decode `user.fraud` as `TrackedUser.fraud`: `passed` and `device` (`platform`, `verdict`,
  `attestedAt`, `expiresAt`). That is all a publishable key now gets in `user.fraud`; both are optional and other
  fields are ignored, so the reduced object and the whole one (secret key, webhooks) both decode.
- `TrackedUser.recordedAt`: the stored location's own time. `lastSeenAt` is documented as the server's clock when
  the fix arrived.
- README: a `429 rate_limited` from `POST /v1/fraud/challenge` (10 a minute per device, 60 per client address) or
  `/attest` backs off (the usual ladder from 1 h, or `Retry-After` if longer) and keeps the key; this was already the
  behaviour.
- New public API: `MapSocketOptions.attestation`, `MapSocketClient.attestIfDue()`, `AppAttestProvider`,
  `AppAttestError`, `AppleAppAttestProvider`, `AttestationKey`, `AttestationKeyStore`, `KeychainAttestationKeyStore`,
  `InMemoryAttestationKeyStore`, `AttestationKeyStoreError`, `AttestationTiming`, `UserFraud`, `DeviceAttestation`,
  `AttestationVerdict`, `TrackRequest.timeZone`, and new error codes (`invalid_input`, `attestation_off`,
  `attestation_not_configured`, `invalid_nonce`, `invalid_attestation`, `attestation_key_unknown`).
- Attestation and its key: the key is kept after Apple's `serverUnavailable` (`AppAttestError.serverUnavailable`) and
  discarded after any other App Attest error, so the next attempt starts from a new key. `AttestationKeyStore`'s
  methods throw: the Keychain store reports a Keychain it can't read (for example before the first unlock after a
  reboot) instead of treating it as "no key", and the attempt backs off without making a new key. A cancelled attempt
  (a second `initialize` while one runs) isn't counted as a failure, and the new client's attempt starts as soon as the
  old one ends, while the suspended client's attestor starts no more attempts. The install's `deviceId` is created
  once even when attestation and a track call first ask for it at the same time. The Keychain store changes its item
  in place, so a failed write never loses the key it had.
- The attestation schedule belongs to the project: after `initialize` with another publishable key or `baseUrl`
  (pk_test then pk_live, say) the device attests again at once instead of waiting for the old verdict's renewal. Only a
  SHA-256 of "key|baseUrl" is saved, never the key. Each attempt first saves a 1 h hold, which its outcome replaces,
  so an attempt cut short in the background doesn't start a new challenge on every wake-up; a cancelled attempt gives
  the hold back.
- `user.fraud` never fails a track response: a missing or null `device.verdict` decodes as `.unknown`, other missing,
  null or mistyped fields as nil, and a `device` that isn't an object as no device.
- The podspec's `source` and the README's CocoaPods line use the repository's tag names (`v0.3.0`); they said `0.2.0`,
  which isn't a tag.
- **Tested with fakes only.** The App Attest flow is covered by unit tests with a fake App Attest provider and a
  mocked HTTP layer; the `DCAppAttestService` code compiles for iOS devices but has not yet run on a real device
  against the live API. A real-device check (development and production App Attest environments) is needed before
  relying on it.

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
