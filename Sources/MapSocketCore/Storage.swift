import Foundation

extension NSLock {
    @discardableResult
    func withCriticalSection<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

/// Small key-value persistence for user id, tracking state and the like. `UserDefaultsStore` in apps.
public protocol KeyValueStore: AnyObject {
    func string(forKey key: String) -> String?
    func data(forKey key: String) -> Data?
    func bool(forKey key: String) -> Bool
    func set(_ value: String?, forKey key: String)
    func set(_ value: Data?, forKey key: String)
    func set(_ value: Bool, forKey key: String)
}

/// `UserDefaults`-backed store (keys prefixed `mapsocket.`).
public final class UserDefaultsStore: KeyValueStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func string(forKey key: String) -> String? { defaults.string(forKey: key) }
    public func data(forKey key: String) -> Data? { defaults.data(forKey: key) }
    public func bool(forKey key: String) -> Bool { defaults.bool(forKey: key) }

    public func set(_ value: String?, forKey key: String) {
        if let value = value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    public func set(_ value: Data?, forKey key: String) {
        if let value = value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    public func set(_ value: Bool, forKey key: String) {
        defaults.set(value, forKey: key)
    }
}

/// In-memory store, for tests and previews.
public final class InMemoryStore: KeyValueStore {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    public init() {}

    public func string(forKey key: String) -> String? { lock.withCriticalSection { values[key] as? String } }
    public func data(forKey key: String) -> Data? { lock.withCriticalSection { values[key] as? Data } }
    public func bool(forKey key: String) -> Bool { lock.withCriticalSection { values[key] as? Bool ?? false } }
    public func set(_ value: String?, forKey key: String) { lock.withCriticalSection { values[key] = value } }
    public func set(_ value: Data?, forKey key: String) { lock.withCriticalSection { values[key] = value } }
    public func set(_ value: Bool, forKey key: String) { lock.withCriticalSection { values[key] = value } }
}

enum StoreKey {
    static let userId = "mapsocket.userId"
    static let description = "mapsocket.description"
    static let metadata = "mapsocket.metadata"
    static let deviceId = "mapsocket.deviceId"
    static let trackingEnabled = "mapsocket.trackingEnabled"
    static let trackingOptions = "mapsocket.trackingOptions"
    static let tripId = "mapsocket.tripId"
    /// Device attestation schedule (next attempt, backoff). The App Attest key id itself is in the Keychain.
    static let attestation = "mapsocket.attestation"
}

/// Where the offline queue lives.
public protocol QueueStorage: AnyObject {
    func load() -> Data?
    func save(_ data: Data?)
}

/// A JSON file, by default `Application Support/MapSocket/queue.json`.
public final class FileQueueStorage: QueueStorage {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static func defaultURL() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return base.appendingPathComponent("MapSocket", isDirectory: true).appendingPathComponent("queue.json")
    }

    public func load() -> Data? {
        try? Data(contentsOf: url)
    }

    public func save(_ data: Data?) {
        let fm = FileManager.default
        guard let data = data else {
            try? fm.removeItem(at: url)
            return
        }
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            print("[MapSocket] Couldn't write the offline queue: \(error)")
        }
    }
}

/// In-memory queue storage, for tests.
public final class InMemoryQueueStorage: QueueStorage {
    private let lock = NSLock()
    private var data: Data?

    public init(data: Data? = nil) {
        self.data = data
    }

    public func load() -> Data? { lock.withCriticalSection { data } }
    public func save(_ data: Data?) { lock.withCriticalSection { self.data = data } }
}

struct QueuedTrack: Codable, Equatable {
    let id: String
    let body: TrackRequest
}

/// Failed track calls, oldest first. Capped (drop oldest) and persisted after every change.
final class TrackQueue {
    static let defaultCapacity = 50

    let capacity: Int
    private let storage: QueueStorage
    private let lock = NSLock()
    private var items: [QueuedTrack]

    init(storage: QueueStorage, capacity: Int = TrackQueue.defaultCapacity) {
        self.storage = storage
        self.capacity = capacity
        if let data = storage.load(), let decoded = try? JSONDecoder().decode([QueuedTrack].self, from: data) {
            items = Array(decoded.suffix(capacity))
        } else {
            items = []
        }
    }

    var count: Int { lock.withCriticalSection { items.count } }
    var isEmpty: Bool { count == 0 }
    var all: [QueuedTrack] { lock.withCriticalSection { items } }
    var first: QueuedTrack? { lock.withCriticalSection { items.first } }

    func enqueue(_ body: TrackRequest) {
        lock.withCriticalSection {
            items.append(QueuedTrack(id: UUID().uuidString, body: body))
            if items.count > capacity {
                items.removeFirst(items.count - capacity)
            }
            persist()
        }
    }

    func remove(id: String) {
        lock.withCriticalSection {
            items.removeAll { $0.id == id }
            persist()
        }
    }

    func clear() {
        lock.withCriticalSection {
            items.removeAll()
            persist()
        }
    }

    private func persist() {
        if items.isEmpty {
            storage.save(nil)
        } else {
            storage.save(try? JSONEncoder().encode(items))
        }
    }
}
