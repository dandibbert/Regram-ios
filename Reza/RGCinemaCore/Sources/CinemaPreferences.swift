import Foundation

public enum CinemaPosterAspect: String, Codable, CaseIterable, Sendable {
    case poster
    case landscape
}

public enum CinemaSortOrder: String, Codable, CaseIterable, Sendable {
    case latest
    case rating
    case episodeCount
    case title
}

public enum CinemaFilterKind: String, Codable, CaseIterable, Sendable {
    case all
    case series
    case movies
    case unwatched
    case cached
}

public enum CinemaMetadataProviderPreference: String, Codable, CaseIterable, Sendable {
    case auto
    case bangumi
    case tmdb
}

public struct CinemaWatchHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(accountId):\(peerId):\(namespace):\(messageId)" }
    public let accountId: Int64
    public let peerId: Int64
    public let messageId: Int32
    public let namespace: Int32
    public let seriesKey: String
    public let seriesTitle: String
    public let episodeLabel: String
    public var duration: Double
    public var position: Double
    public var watchedAt: Date

    public init(
        accountId: Int64,
        peerId: Int64,
        messageId: Int32,
        namespace: Int32 = 0,
        seriesKey: String,
        seriesTitle: String,
        episodeLabel: String,
        duration: Double,
        position: Double = 0,
        watchedAt: Date = Date()
    ) {
        self.accountId = accountId
        self.peerId = peerId
        self.messageId = messageId
        self.namespace = namespace
        self.seriesKey = seriesKey
        self.seriesTitle = seriesTitle
        self.episodeLabel = episodeLabel
        self.duration = duration
        self.position = position
        self.watchedAt = watchedAt
    }

    public var recordUniqueKey: String {
        return "\(peerId):\(namespace):\(messageId)"
    }

    public var progress: Double {
        guard duration > 1 else { return 0 }
        return max(0, min(1, position / duration))
    }
}

public struct CinemaPreferences: Codable, Equatable, Sendable {
    public var cinemaChannelKeys: Set<String>
    public var scrapingEnabled: Bool
    public var metadataProvider: CinemaMetadataProviderPreference
    public var tmdbAPIKey: String
    public var posterAspect: CinemaPosterAspect
    public var autoPlayNextEpisode: Bool
    public var sortOrder: CinemaSortOrder
    public var customQueryOverrides: [String: String]
    public var searchHistory: [String]
    public var watchHistory: [CinemaWatchHistoryEntry]

    public init(
        cinemaChannelKeys: Set<String> = [],
        scrapingEnabled: Bool = true,
        metadataProvider: CinemaMetadataProviderPreference = .auto,
        tmdbAPIKey: String = "",
        posterAspect: CinemaPosterAspect = .poster,
        autoPlayNextEpisode: Bool = true,
        sortOrder: CinemaSortOrder = .latest,
        customQueryOverrides: [String: String] = [:],
        searchHistory: [String] = [],
        watchHistory: [CinemaWatchHistoryEntry] = []
    ) {
        self.cinemaChannelKeys = cinemaChannelKeys
        self.scrapingEnabled = scrapingEnabled
        self.metadataProvider = metadataProvider
        self.tmdbAPIKey = tmdbAPIKey
        self.posterAspect = posterAspect
        self.autoPlayNextEpisode = autoPlayNextEpisode
        self.sortOrder = sortOrder
        self.customQueryOverrides = customQueryOverrides
        self.searchHistory = searchHistory
        self.watchHistory = watchHistory
    }

    private enum CodingKeys: String, CodingKey {
        case cinemaChannelKeys
        case scrapingEnabled
        case metadataProvider
        case tmdbAPIKey
        case posterAspect
        case autoPlayNextEpisode
        case sortOrder
        case customQueryOverrides
        case searchHistory
        case watchHistory
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.cinemaChannelKeys = try c.decodeIfPresent(Set<String>.self, forKey: .cinemaChannelKeys) ?? []
        self.scrapingEnabled = try c.decodeIfPresent(Bool.self, forKey: .scrapingEnabled) ?? true
        self.metadataProvider = try c.decodeIfPresent(CinemaMetadataProviderPreference.self, forKey: .metadataProvider) ?? .auto
        self.tmdbAPIKey = try c.decodeIfPresent(String.self, forKey: .tmdbAPIKey) ?? ""
        self.posterAspect = try c.decodeIfPresent(CinemaPosterAspect.self, forKey: .posterAspect) ?? .poster
        self.autoPlayNextEpisode = try c.decodeIfPresent(Bool.self, forKey: .autoPlayNextEpisode) ?? true
        self.sortOrder = try c.decodeIfPresent(CinemaSortOrder.self, forKey: .sortOrder) ?? .latest
        self.customQueryOverrides = try c.decodeIfPresent([String: String].self, forKey: .customQueryOverrides) ?? [:]
        self.searchHistory = try c.decodeIfPresent([String].self, forKey: .searchHistory) ?? []
        self.watchHistory = try c.decodeIfPresent([CinemaWatchHistoryEntry].self, forKey: .watchHistory) ?? []
    }

    public static func channelKey(accountId: Int64, peerId: Int64) -> String {
        return "\(accountId):\(peerId)"
    }
}

public final class CinemaPreferencesStore: @unchecked Sendable {
    public static let shared = CinemaPreferencesStore()
    public static let didChange = Notification.Name("RegramCinemaPreferencesDidChange")
    public static let storageKey = "RezaCinema.preferences.v1"

    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()
    private var cached: CinemaPreferences

    public init(defaults: UserDefaults = .standard, key: String = CinemaPreferencesStore.storageKey) {
        self.defaults = defaults
        self.key = key
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode(CinemaPreferences.self, from: data) {
            self.cached = decoded
        } else {
            self.cached = CinemaPreferences()
        }
    }

    public var preferences: CinemaPreferences {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    public func update(_ transform: (inout CinemaPreferences) -> Void) {
        lock.lock()
        var next = cached
        transform(&next)
        let changed = next != cached
        cached = next
        if changed, let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: key)
        }
        lock.unlock()
        if changed {
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    public func isCinemaChannel(accountId: Int64, peerId: Int64) -> Bool {
        let key = CinemaPreferences.channelKey(accountId: accountId, peerId: peerId)
        return preferences.cinemaChannelKeys.contains(key)
    }

    @discardableResult
    public func toggleCinemaChannel(accountId: Int64, peerId: Int64) -> Bool {
        let key = CinemaPreferences.channelKey(accountId: accountId, peerId: peerId)
        var enabled = false
        update { prefs in
            if prefs.cinemaChannelKeys.contains(key) {
                prefs.cinemaChannelKeys.remove(key)
                enabled = false
            } else {
                prefs.cinemaChannelKeys.insert(key)
                enabled = true
            }
        }
        return enabled
    }

    public func setCinemaChannel(_ enabled: Bool, accountId: Int64, peerId: Int64) {
        let key = CinemaPreferences.channelKey(accountId: accountId, peerId: peerId)
        update { prefs in
            if enabled {
                prefs.cinemaChannelKeys.insert(key)
            } else {
                prefs.cinemaChannelKeys.remove(key)
            }
        }
    }

    public func setCustomQuery(_ query: String?, for seriesKey: String) {
        update { prefs in
            let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty {
                prefs.customQueryOverrides.removeValue(forKey: seriesKey)
            } else {
                prefs.customQueryOverrides[seriesKey] = trimmed
            }
        }
    }

    public func addSearchHistory(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update { prefs in
            prefs.searchHistory.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
            prefs.searchHistory.insert(trimmed, at: 0)
            if prefs.searchHistory.count > 16 {
                prefs.searchHistory = Array(prefs.searchHistory.prefix(16))
            }
        }
    }

    public func removeSearchHistory(_ query: String) {
        update { prefs in
            prefs.searchHistory.removeAll { $0 == query }
        }
    }

    public func clearSearchHistory() {
        update { prefs in
            prefs.searchHistory.removeAll()
        }
    }

    public func recordWatchHistory(_ entry: CinemaWatchHistoryEntry) {
        update { prefs in
            prefs.watchHistory.removeAll { $0.id == entry.id }
            prefs.watchHistory.insert(entry, at: 0)
            if prefs.watchHistory.count > 80 {
                prefs.watchHistory = Array(prefs.watchHistory.prefix(80))
            }
        }
    }

    public func updateWatchHistoryPosition(accountId: Int64, peerId: Int64, namespace: Int32, messageId: Int32, position: Double) {
        let targetId = "\(accountId):\(peerId):\(namespace):\(messageId)"
        update { prefs in
            if let idx = prefs.watchHistory.firstIndex(where: { $0.id == targetId }) {
                prefs.watchHistory[idx].position = position
                prefs.watchHistory[idx].watchedAt = Date()
            }
        }
    }

    public func updateWatchProgress(accountId: Int64, channelPeerId: Int64, messageId: Int32, position: Double, duration: Double? = nil) {
        update { prefs in
            if let idx = prefs.watchHistory.firstIndex(where: {
                $0.accountId == accountId && $0.peerId == channelPeerId && $0.messageId == messageId
            }) {
                prefs.watchHistory[idx].position = position
                if let duration, duration > 0 {
                    prefs.watchHistory[idx].duration = duration
                }
                prefs.watchHistory[idx].watchedAt = Date()
            }
        }
    }

    public func removeWatchHistory(id: String) {
        update { prefs in
            prefs.watchHistory.removeAll { $0.id == id }
        }
    }

    public func clearWatchHistory(accountId: Int64, peerId: Int64) {
        update { prefs in
            prefs.watchHistory.removeAll { $0.accountId == accountId && $0.peerId == peerId }
        }
    }

    public func watchHistory(accountId: Int64, peerId: Int64) -> [CinemaWatchHistoryEntry] {
        return preferences.watchHistory.filter { $0.accountId == accountId && $0.peerId == peerId }
    }
}
