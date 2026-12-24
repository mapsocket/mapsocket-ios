#if os(iOS)
import CoreLocation
import Foundation
import UIKit
#if canImport(MapSocketCore)
import MapSocketCore
#endif

/// CoreLocation + UIKit glue. All CLLocationManager work happens on the main thread.
///
/// - `efficient` (significant-change): `startMonitoringSignificantLocationChanges`.
/// - `responsive` / `continuous`: standard updates with `distanceFilter`; with Always permission the significant-change
///   service runs too, so iOS relaunches the app after it was terminated.
/// - While stationary (`stopWhenStationary`), standard updates stop; a region "bubble" around the stop and the
///   significant-change service wake tracking up again.
final class CoreLocationProvider: NSObject, LocationProvider, CLLocationManagerDelegate {
    static let shared = CoreLocationProvider()

    private static let bubbleIdentifier = "com.mapsocket.stationary"

    private var manager: CLLocationManager?
    private var oneShots: [OneShotLocationRequest] = []
    private var options: TrackingOptions?
    private var onFix: ((LocationFix) -> Void)?
    private var onError: ((MapSocketError) -> Void)?
    private var stationary = false
    private var paused = false
    private var pending: PendingPermission?
    private var alwaysPromptShown = false
    private var observersInstalled = false

    private let stateLock = NSLock()
    private var _foreground = true
    private var _status: PermissionStatus?

    private struct PendingPermission {
        enum Stage {
            case whenInUse
            case always
        }

        let background: Bool
        let stage: Stage
        let completion: (PermissionStatus) -> Void
    }

    override private init() {
        super.init()
    }

    // MARK: Threading

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    @discardableResult
    private func ensureManager() -> CLLocationManager {
        if let m = manager {
            return m
        }
        let m = CLLocationManager()
        m.delegate = self
        manager = m
        setStatus(Self.map(m.authorizationStatus))
        installObservers()
        return m
    }

    // MARK: LocationProvider

    func prepare() {
        onMain {
            self.ensureManager()
            self.setForeground(UIApplication.shared.applicationState != .background)
        }
    }

    var permissionStatus: PermissionStatus {
        if let s = locked({ _status }) {
            return s
        }
        let s = Self.map(CLLocationManager().authorizationStatus)
        setStatus(s)
        return s
    }

    var isInForeground: Bool {
        locked { _foreground }
    }

    func requestPermissions(background: Bool, completion: @escaping (PermissionStatus) -> Void) {
        onMain {
            let m = self.ensureManager()
            let status = m.authorizationStatus
            switch status {
            case .notDetermined:
                self.pending = PendingPermission(background: background, stage: .whenInUse, completion: completion)
                m.requestWhenInUseAuthorization()
            case .authorizedWhenInUse where background:
                self.requestAlways(completion)
            default:
                completion(Self.map(status))
            }
        }
    }

    func requestLocation(accuracy: TrackingOptions.Accuracy, completion: @escaping (Result<LocationFix, MapSocketError>) -> Void) {
        onMain {
            let request = OneShotLocationRequest(accuracy: Self.clAccuracy(accuracy)) { request, result in
                self.oneShots.removeAll { $0 === request }
                completion(result)
            }
            self.oneShots.append(request)
            request.start()
        }
    }

    func startUpdates(options: TrackingOptions, onFix: @escaping (LocationFix) -> Void, onError: @escaping (MapSocketError) -> Void) {
        onMain {
            let m = self.ensureManager()
            self.stopAll(m)
            self.options = options
            self.onFix = onFix
            self.onError = onError
            self.stationary = false
            self.configure(m, options: options)
            if options.useSignificantLocationChanges {
                if CLLocationManager.significantLocationChangeMonitoringAvailable() {
                    m.startMonitoringSignificantLocationChanges()
                } else {
                    m.startUpdatingLocation()
                }
            } else {
                m.startUpdatingLocation()
                self.startSignificantChangesIfAlways(m)
            }
        }
    }

    func stopUpdates() {
        onMain {
            if let m = self.manager {
                self.stopAll(m)
            }
            self.options = nil
            self.onFix = nil
            self.onError = nil
            self.stationary = false
        }
    }

    func setStationary(_ isStationary: Bool, near fix: LocationFix?) {
        onMain {
            guard let options = self.options, let m = self.manager,
                  !options.useSignificantLocationChanges, options.stopWhenStationary,
                  self.stationary != isStationary else { return }
            self.stationary = isStationary
            if isStationary {
                m.stopUpdatingLocation()
                self.startSignificantChangesIfAlways(m)
                if let fix = fix {
                    self.startBubble(m, around: fix)
                }
            } else {
                self.stopBubble(m)
                m.startUpdatingLocation()
            }
        }
    }

    func beginBackgroundWork() -> () -> Void {
        var id = UIBackgroundTaskIdentifier.invalid
        let end = {
            DispatchQueue.main.async {
                if id != .invalid {
                    UIApplication.shared.endBackgroundTask(id)
                    id = .invalid
                }
            }
        }
        id = UIApplication.shared.beginBackgroundTask(withName: "MapSocket track") {
            if id != .invalid {
                UIApplication.shared.endBackgroundTask(id)
                id = .invalid
            }
        }
        return end
    }

    // MARK: Configuration

    private func configure(_ m: CLLocationManager, options: TrackingOptions) {
        m.desiredAccuracy = Self.clAccuracy(options.desiredAccuracy)
        m.distanceFilter = options.distanceFilterMeters > 0 ? options.distanceFilterMeters : kCLDistanceFilterNone
        m.activityType = .other
        // continuous never pauses; responsive lets iOS pause when it sees no movement (the bubble and the
        // significant-change service resume it).
        m.pausesLocationUpdatesAutomatically = options.stopWhenStationary
        applyBackgroundFlag(m)
    }

    /// `allowsBackgroundLocationUpdates` only with Always permission and `UIBackgroundModes` containing `location`
    /// (setting it without the mode crashes the app).
    private func applyBackgroundFlag(_ m: CLLocationManager) {
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        let allowed = m.authorizationStatus == .authorizedAlways && modes.contains("location") && options != nil
        if m.allowsBackgroundLocationUpdates != allowed {
            m.allowsBackgroundLocationUpdates = allowed
        }
    }

    private func startSignificantChangesIfAlways(_ m: CLLocationManager) {
        if m.authorizationStatus == .authorizedAlways, CLLocationManager.significantLocationChangeMonitoringAvailable() {
            m.startMonitoringSignificantLocationChanges()
        }
    }

    private func stopAll(_ m: CLLocationManager) {
        m.stopUpdatingLocation()
        m.stopMonitoringSignificantLocationChanges()
        stopBubble(m)
    }

    private func startBubble(_ m: CLLocationManager, around fix: LocationFix) {
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { return }
        let radius = min(max(100, fix.accuracy * 2), 500, m.maximumRegionMonitoringDistance)
        let region = CLCircularRegion(
            center: CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude),
            radius: radius,
            identifier: Self.bubbleIdentifier
        )
        region.notifyOnEntry = false
        region.notifyOnExit = true
        m.startMonitoring(for: region)
    }

    private func stopBubble(_ m: CLLocationManager) {
        for region in m.monitoredRegions where region.identifier == Self.bubbleIdentifier {
            m.stopMonitoring(for: region)
        }
    }

    /// Moving again after a stop or an automatic pause: standard updates back on.
    private func resumeStandardUpdates(_ m: CLLocationManager) {
        guard let options = options, !options.useSignificantLocationChanges else { return }
        stationary = false
        paused = false
        stopBubble(m)
        m.startUpdatingLocation()
    }

    // MARK: Permissions

    private func requestAlways(_ completion: @escaping (PermissionStatus) -> Void) {
        let m = ensureManager()
        pending = PendingPermission(background: true, stage: .always, completion: completion)
        alwaysPromptShown = false
        m.requestAlwaysAuthorization()
        // iOS shows the Always prompt at most once. If the app doesn't resign active shortly, no prompt is on screen:
        // answer with the current status.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self, self.pending?.stage == .always, !self.alwaysPromptShown else { return }
            self.finishPending(Self.map(m.authorizationStatus))
        }
    }

    private func finishPending(_ status: PermissionStatus) {
        guard let p = pending else { return }
        pending = nil
        p.completion(status)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        setStatus(Self.map(status))
        if options != nil {
            applyBackgroundFlag(manager)
            if !(options?.useSignificantLocationChanges ?? false) && !stationary {
                startSignificantChangesIfAlways(manager)
            }
        }
        guard let p = pending, status != .notDetermined else { return }
        switch p.stage {
        case .whenInUse:
            if p.background && status == .authorizedWhenInUse {
                pending = nil
                requestAlways(p.completion)
            } else {
                finishPending(Self.map(status))
            }
        case .always:
            if status == .authorizedAlways || status == .denied || status == .restricted {
                finishPending(Self.map(status))
            }
        }
    }

    // MARK: Updates

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if paused, !stationary, let options = options, !options.useSignificantLocationChanges {
            // A significant-change fix after an automatic pause: standard updates back on.
            paused = false
            manager.startUpdatingLocation()
        }
        for location in locations {
            onFix?(Self.fix(from: location))
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard let clError = error as? CLError else { return }
        switch clError.code {
        case .locationUnknown:
            return
        case .denied:
            onError?(MapSocketError(
                status: 0,
                code: MapSocketError.Code.permissionDenied,
                message: "Location permission was denied."
            ))
        default:
            onError?(MapSocketError(
                status: 0,
                code: MapSocketError.Code.locationUnavailable,
                message: clError.localizedDescription
            ))
        }
    }

    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        guard region.identifier == Self.bubbleIdentifier else { return }
        resumeStandardUpdates(manager)
    }

    func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) {
        // The bubble is an optimisation; the significant-change service still wakes tracking up.
    }

    func locationManagerDidPauseLocationUpdates(_ manager: CLLocationManager) {
        guard let options = options, !options.useSignificantLocationChanges else { return }
        paused = true
        startSignificantChangesIfAlways(manager)
        if let location = manager.location {
            startBubble(manager, around: Self.fix(from: location))
        }
    }

    func locationManagerDidResumeLocationUpdates(_ manager: CLLocationManager) {
        paused = false
        stopBubble(manager)
    }

    // MARK: App state

    private func installObservers() {
        guard !observersInstalled else { return }
        observersInstalled = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    @objc private func appDidBecomeActive() {
        setForeground(true)
        if pending?.stage == .always, alwaysPromptShown, let m = manager {
            // The Always prompt was answered ("Keep Only While Using" changes nothing, so no authorization callback).
            finishPending(Self.map(m.authorizationStatus))
        }
    }

    @objc private func appWillResignActive() {
        if pending?.stage == .always {
            alwaysPromptShown = true
        }
    }

    @objc private func appDidEnterBackground() {
        setForeground(false)
    }

    @objc private func appWillEnterForeground() {
        setForeground(true)
    }

    private func locked<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    private func setForeground(_ value: Bool) {
        locked { _foreground = value }
    }

    private func setStatus(_ value: PermissionStatus) {
        locked { _status = value }
    }

    // MARK: Mapping

    static func map(_ status: CLAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorizedWhenInUse: return .foreground
        case .authorizedAlways: return .background
        @unknown default: return .denied
        }
    }

    static func clAccuracy(_ accuracy: TrackingOptions.Accuracy) -> CLLocationAccuracy {
        switch accuracy {
        case .high: return kCLLocationAccuracyBest
        case .medium: return kCLLocationAccuracyNearestTenMeters
        case .low: return kCLLocationAccuracyHundredMeters
        }
    }

    /// `mocked` comes from `sourceInformation.isSimulatedBySoftware` on iOS 15+; unknown (nil) on iOS 14.
    /// `speed` / `course` are nil when CoreLocation reports them (or their accuracy) as negative, i.e. unknown.
    static func fix(from location: CLLocation) -> LocationFix {
        var simulated: Bool?
        if #available(iOS 15.0, *) {
            simulated = location.sourceInformation?.isSimulatedBySoftware
        }
        return LocationFix(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            accuracy: location.horizontalAccuracy,
            timestamp: location.timestamp,
            speed: FixSignals.speed(location.speed, accuracy: location.speedAccuracy),
            isSimulated: simulated,
            course: FixSignals.course(location.course, accuracy: location.courseAccuracy)
        )
    }
}

/// One `requestLocation()` on its own manager, so it never disturbs background tracking.
final class OneShotLocationRequest: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var completion: ((OneShotLocationRequest, Result<LocationFix, MapSocketError>) -> Void)?
    private var timeout: DispatchWorkItem?

    init(accuracy: CLLocationAccuracy, completion: @escaping (OneShotLocationRequest, Result<LocationFix, MapSocketError>) -> Void) {
        self.completion = completion
        super.init()
        manager.desiredAccuracy = accuracy
    }

    func start() {
        manager.delegate = self
        manager.requestLocation()
        let work = DispatchWorkItem { [weak self] in
            self?.finish(.failure(MapSocketError(
                status: 0,
                code: MapSocketError.Code.locationUnavailable,
                message: "No location fix within 30 seconds."
            )))
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        finish(.success(CoreLocationProvider.fix(from: location)))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let denied = (error as? CLError)?.code == .denied
        finish(.failure(MapSocketError(
            status: 0,
            code: denied ? MapSocketError.Code.permissionDenied : MapSocketError.Code.locationUnavailable,
            message: error.localizedDescription
        )))
    }

    private func finish(_ result: Result<LocationFix, MapSocketError>) {
        guard let completion = completion else { return }
        self.completion = nil
        timeout?.cancel()
        manager.stopUpdatingLocation()
        manager.delegate = nil
        completion(self, result)
    }
}
#endif
