import Foundation
import MapSocket

/// Listens to `MapSocket.events` and exposes what happened to the UI.
@MainActor
final class ExampleModel: ObservableObject {
    @Published var userId: String = MapSocket.getUserId() ?? "courier-118"
    @Published var permission: PermissionStatus = MapSocket.permissionStatus
    @Published var isTracking: Bool = MapSocket.isTracking
    @Published var preset: String = MapSocket.trackingOptions?.preset ?? TrackingOptions.responsiveName
    @Published var log: [String] = []

    private var listener: Task<Void, Never>?

    init() {
        listener = Task { [weak self] in
            for await event in MapSocket.events {
                let line: String
                switch event {
                case .events(let events, _):
                    line = "Events: " + events.map { "\($0.type.rawValue) \($0.geofence?.externalId ?? "")" }.joined(separator: ", ")
                case .location(let update):
                    let f = update.location
                    line = String(format: "%@ %.5f, %.5f ±%.0f m%@", update.status.rawValue, f.latitude, f.longitude, f.accuracy,
                                  update.stopped ? " (stopped)" : "")
                case .error(let error):
                    line = "Error: \(error.code) – \(error.message)"
                }
                self?.append(line)
            }
        }
    }

    func append(_ line: String) {
        log.insert(line, at: 0)
        if log.count > 100 {
            log.removeLast()
        }
    }

    func saveUser() {
        MapSocket.setUserId(userId)
        MapSocket.setMetadata(["app": "example"])
        append("userId set to \(userId)")
    }

    func requestPermissions() {
        Task {
            let status = await MapSocket.requestPermissions(background: true)
            permission = status
            append("Permission: \(status.rawValue)")
        }
    }

    func trackOnce() {
        Task {
            do {
                let r = try await MapSocket.trackOnce()
                append("trackOnce: \(r.events.count) events, in \(r.user?.geofenceIds?.count ?? 0) geofences")
            } catch {
                let e = MapSocketError.from(error)
                append("trackOnce failed: \(e.code) – \(e.message)")
            }
        }
    }

    func toggleTracking() {
        if MapSocket.isTracking {
            MapSocket.stopTracking()
        } else {
            do {
                try MapSocket.startTracking(options: TrackingOptions.preset(named: preset) ?? .responsive)
            } catch {
                append("startTracking failed: \(MapSocketError.from(error).message)")
            }
        }
        isTracking = MapSocket.isTracking
    }

    func lookAround() {
        Task {
            do {
                let context = try await MapSocket.getContext(latitude: 38.7101, longitude: -9.1405)
                let places = try await MapSocket.searchPlaces(latitude: 38.7101, longitude: -9.1405, radius: 300, limit: 3)
                let elevation = try await MapSocket.getElevation([Coordinate(latitude: 38.7101, longitude: -9.1405)])
                let line = "Context: \(context.country?.name ?? "?"), \(context.geofences.count) geofences; " +
                    "places: \(places.compactMap(\.name).joined(separator: ", ")); " +
                    "elevation: \(elevation.elevations.first?.elevation.map { String(format: "%.0f m", $0) } ?? "n/a")"
                append(line)
            } catch {
                append("Lookup failed: \(MapSocketError.from(error).code)")
            }
        }
    }
}
