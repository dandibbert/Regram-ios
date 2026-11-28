import Foundation

public struct CinemaParsedTitle: Equatable, Sendable {
    public let displayTitle: String
    public let originalTitle: String?
    public let franchiseKey: String
    public let seriesKey: String
    public let releaseGroup: String?
    public let season: Int?
    public let arcTitle: String?
    public let episodeNumber: Double?
    public let episodeLabel: String?
    public let isSpecial: Bool
    public let year: Int?
    public let resolution: String?
    public let technicalTags: [String]
    public let hashtags: [String]
    public let scrapeQuery: String

    public init(
        displayTitle: String,
        originalTitle: String?,
        franchiseKey: String,
        seriesKey: String,
        releaseGroup: String?,
        season: Int?,
        arcTitle: String?,
        episodeNumber: Double?,
        episodeLabel: String?,
        isSpecial: Bool,
        year: Int?,
        resolution: String?,
        technicalTags: [String],
        hashtags: [String],
        scrapeQuery: String
    ) {
        self.displayTitle = displayTitle
        self.originalTitle = originalTitle
        self.franchiseKey = franchiseKey
        self.seriesKey = seriesKey
        self.releaseGroup = releaseGroup
        self.season = season
        self.arcTitle = arcTitle
        self.episodeNumber = episodeNumber
        self.episodeLabel = episodeLabel
        self.isSpecial = isSpecial
        self.year = year
        self.resolution = resolution
        self.technicalTags = technicalTags
        self.hashtags = hashtags
        self.scrapeQuery = scrapeQuery
    }
}

public struct CinemaVideoRecord: Equatable, Hashable, Sendable {
    public let messageId: Int32
    public let namespace: Int32
    public let peerId: Int64
    public let date: Int32
    public let caption: String
    public let fileName: String?
    public let duration: Double
    public let fileSize: Int64
    public let width: Int
    public let height: Int
    public let playbackPosition: Double?
    public let isCached: Bool

    public init(
        messageId: Int32,
        namespace: Int32 = 0,
        peerId: Int64,
        date: Int32,
        caption: String,
        fileName: String? = nil,
        duration: Double = 0,
        fileSize: Int64 = 0,
        width: Int = 0,
        height: Int = 0,
        playbackPosition: Double? = nil,
        isCached: Bool = false
    ) {
        self.messageId = messageId
        self.namespace = namespace
        self.peerId = peerId
        self.date = date
        self.caption = caption
        self.fileName = fileName
        self.duration = duration
        self.fileSize = fileSize
        self.width = width
        self.height = height
        self.playbackPosition = playbackPosition
        self.isCached = isCached
    }

    public var uniqueKey: String {
        return "\(peerId):\(namespace):\(messageId)"
    }

    public var inferredResolution: String? {
        let maxDim = max(width, height)
        let minDim = min(width, height)
        if maxDim >= 3800 || minDim >= 2100 { return "4K" }
        if maxDim >= 1900 || minDim >= 1060 { return "1080P" }
        if maxDim >= 1260 || minDim >= 700 { return "720P" }
        if minDim >= 460 { return "480P" }
        return nil
    }

    public var watchProgress: Double {
        guard let pos = playbackPosition, duration > 1 else { return 0 }
        return max(0, min(1, pos / duration))
    }

    public var isInProgress: Bool {
        guard let pos = playbackPosition, duration > 30 else { return false }
        let ratio = pos / duration
        return pos >= 10 && ratio < 0.94
    }

    public var isWatched: Bool {
        guard let pos = playbackPosition, duration > 30 else { return false }
        return (pos / duration) >= 0.94
    }
}

public struct CinemaEpisodeMetadata: Codable, Equatable, Sendable {
    public let number: Double
    public let title: String
    public let originalTitle: String?
    public let airDate: String?
    public let durationText: String?

    public init(
        number: Double,
        title: String,
        originalTitle: String? = nil,
        airDate: String? = nil,
        durationText: String? = nil
    ) {
        self.number = number
        self.title = title
        self.originalTitle = originalTitle
        self.airDate = airDate
        self.durationText = durationText
    }
}

public enum CinemaMetadataSource: String, Codable, Sendable {
    case bangumi
    case tmdb
    case combined
}

public struct CinemaMetadata: Codable, Equatable, Sendable {
    public let queryKey: String
    public let source: CinemaMetadataSource
    public let externalId: String
    public let title: String
    public let originalTitle: String?
    public let summary: String?
    public let rating: Double?
    public let airDate: String?
    public let totalEpisodes: Int?
    public let posterURL: String?
    public let backdropURL: String?
    public let tags: [String]
    public let episodes: [CinemaEpisodeMetadata]
    public let fetchedAt: Date

    public init(
        queryKey: String,
        source: CinemaMetadataSource,
        externalId: String,
        title: String,
        originalTitle: String? = nil,
        summary: String? = nil,
        rating: Double? = nil,
        airDate: String? = nil,
        totalEpisodes: Int? = nil,
        posterURL: String? = nil,
        backdropURL: String? = nil,
        tags: [String] = [],
        episodes: [CinemaEpisodeMetadata] = [],
        fetchedAt: Date = Date()
    ) {
        self.queryKey = queryKey
        self.source = source
        self.externalId = externalId
        self.title = title
        self.originalTitle = originalTitle
        self.summary = summary
        self.rating = rating
        self.airDate = airDate
        self.totalEpisodes = totalEpisodes
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.tags = tags
        self.episodes = episodes
        self.fetchedAt = fetchedAt
    }

    public func episodeInfo(for number: Double?) -> CinemaEpisodeMetadata? {
        guard let number else { return nil }
        return episodes.first { abs($0.number - number) < 0.01 }
    }
}

public struct CinemaEpisodeVersion: Identifiable, Equatable, Sendable {
    public var id: String { record.uniqueKey }
    public let record: CinemaVideoRecord
    public let parsed: CinemaParsedTitle

    public init(record: CinemaVideoRecord, parsed: CinemaParsedTitle) {
        self.record = record
        self.parsed = parsed
    }

    public var resolution: String? {
        return parsed.resolution ?? record.inferredResolution
    }

    public var displayBadge: String {
        var parts: [String] = []
        if let group = parsed.releaseGroup, !group.isEmpty {
            parts.append(group)
        }
        if let res = resolution {
            parts.append(res)
        }
        if let sub = parsed.technicalTags.first(where: { $0.contains("双语") || $0.contains("简") || $0.contains("繁") || $0.contains("中字") }) {
            parts.append(sub)
        }
        if parts.isEmpty {
            return CinemaFormatting.fileSize(record.fileSize)
        }
        return parts.joined(separator: " · ")
    }
}

public struct CinemaEpisode: Identifiable, Equatable, Sendable {
    public let id: String
    public let seriesKey: String
    public let season: Int?
    public let episodeNumber: Double?
    public let episodeLabel: String
    public let isSpecial: Bool
    public let versions: [CinemaEpisodeVersion]
    public let scrapedInfo: CinemaEpisodeMetadata?

    public init(
        id: String,
        seriesKey: String,
        season: Int?,
        episodeNumber: Double?,
        episodeLabel: String,
        isSpecial: Bool,
        versions: [CinemaEpisodeVersion],
        scrapedInfo: CinemaEpisodeMetadata? = nil
    ) {
        self.id = id
        self.seriesKey = seriesKey
        self.season = season
        self.episodeNumber = episodeNumber
        self.episodeLabel = episodeLabel
        self.isSpecial = isSpecial
        self.versions = versions
        self.scrapedInfo = scrapedInfo
    }

    public var primaryVersion: CinemaEpisodeVersion {
        return versions.first!
    }

    public var bestPlaybackVersion: CinemaEpisodeVersion {
        if let active = versions.first(where: { $0.record.isInProgress }) {
            return active
        }
        return primaryVersion
    }

    public var watchProgress: Double {
        return versions.map(\.record.watchProgress).max() ?? 0
    }

    public var isWatched: Bool {
        return versions.contains { $0.record.isWatched }
    }

    public var isInProgress: Bool {
        return versions.contains { $0.record.isInProgress }
    }

    public var isCached: Bool {
        return versions.contains { $0.record.isCached }
    }

    public var latestDate: Int32 {
        return versions.map(\.record.date).max() ?? 0
    }
}

public struct CinemaSeries: Identifiable, Equatable, Sendable {
    public var id: String { seriesKey }
    public let seriesKey: String
    public let sourceSeriesKeys: Set<String>
    public let franchiseKey: String
    public let title: String
    public let originalTitle: String?
    public let season: Int?
    public let arcTitle: String?
    public let year: Int?
    public let scrapeQuery: String
    public let episodes: [CinemaEpisode]
    public let latestDate: Int32
    public let representativeRecord: CinemaVideoRecord
    public let tags: [String]
    public let bestResolution: String?
    public let metadata: CinemaMetadata?

    public init(
        seriesKey: String,
        sourceSeriesKeys: Set<String>? = nil,
        franchiseKey: String,
        title: String,
        originalTitle: String?,
        season: Int?,
        arcTitle: String?,
        year: Int?,
        scrapeQuery: String,
        episodes: [CinemaEpisode],
        latestDate: Int32,
        representativeRecord: CinemaVideoRecord,
        tags: [String],
        bestResolution: String?,
        metadata: CinemaMetadata?
    ) {
        self.seriesKey = seriesKey
        self.sourceSeriesKeys = sourceSeriesKeys ?? [seriesKey]
        self.franchiseKey = franchiseKey
        self.title = title
        self.originalTitle = originalTitle
        self.season = season
        self.arcTitle = arcTitle
        self.year = year
        self.scrapeQuery = scrapeQuery
        self.episodes = episodes
        self.latestDate = latestDate
        self.representativeRecord = representativeRecord
        self.tags = tags
        self.bestResolution = bestResolution
        self.metadata = metadata
    }

    public var displayTitle: String {
        if let meta = metadata, !meta.title.isEmpty {
            return meta.title
        }
        return title
    }

    public var displayOriginalTitle: String? {
        return metadata?.originalTitle ?? originalTitle
    }

    public var isSeries: Bool {
        if episodes.count > 1 { return true }
        if let first = episodes.first, first.episodeNumber != nil { return true }
        if season != nil { return true }
        return false
    }

    public var hasUnwatched: Bool {
        return episodes.contains { !$0.isWatched }
    }

    public var hasCached: Bool {
        return episodes.contains { $0.isCached }
    }

    public var watchProgress: Double {
        guard !episodes.isEmpty else { return 0 }
        let watchedCount = episodes.filter(\.isWatched).count
        let partial = episodes.first(where: { $0.isInProgress })?.watchProgress ?? 0
        return max(0, min(1, (Double(watchedCount) + partial) / Double(episodes.count)))
    }

    public var seasonBadgeText: String? {
        var parts: [String] = []
        if let season {
            parts.append("第 \(season) 季")
        }
        if let arcTitle, !arcTitle.isEmpty {
            parts.append(arcTitle)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public var episodeCountBadge: String {
        if !isSeries {
            return CinemaFormatting.duration(representativeRecord.duration)
        }
        let numberedEpisodes = episodes.compactMap(\.episodeNumber)
        let maxEp = numberedEpisodes.max()
        if episodes.count == 1, let maxEp {
            return "第 \(CinemaFormatting.episodeNumber(maxEp)) 集"
        }
        if let total = metadata?.totalEpisodes, total > 1, episodes.count <= total {
            if let maxEp, Int(maxEp.rounded(.up)) > total {
                return "共 \(episodes.count) 集"
            }
            if episodes.count == total {
                return "全 \(total) 集"
            }
            if let maxEp {
                return "至 \(CinemaFormatting.episodeNumber(maxEp)) / \(total) 集"
            }
            return "\(episodes.count)/\(total) 集"
        }
        return "共 \(episodes.count) 集"
    }

    public var nextPlayableEpisode: CinemaEpisode? {
        if let active = episodes.first(where: { $0.isInProgress }) {
            return active
        }
        if let unwatched = episodes.first(where: { !$0.isWatched }) {
            return unwatched
        }
        return episodes.first
    }
}

public struct CinemaContinueItem: Identifiable, Equatable, Sendable {
    public var id: String { version.id }
    public let series: CinemaSeries
    public let episode: CinemaEpisode
    public let version: CinemaEpisodeVersion

    public init(series: CinemaSeries, episode: CinemaEpisode, version: CinemaEpisodeVersion) {
        self.series = series
        self.episode = episode
        self.version = version
    }
}

public struct CinemaCatalog: Equatable, Sendable {
    public let series: [CinemaSeries]
    public let continueWatching: [CinemaContinueItem]
    public let totalVideos: Int

    public init(series: [CinemaSeries], continueWatching: [CinemaContinueItem], totalVideos: Int) {
        self.series = series
        self.continueWatching = continueWatching
        self.totalVideos = totalVideos
    }

    public static let empty = CinemaCatalog(series: [], continueWatching: [], totalVideos: 0)
}

public enum CinemaFormatting {
    public static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    public static func fileSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "" }
        let value = Double(bytes)
        if value >= 1_073_741_824 {
            return String(format: "%.2f GB", value / 1_073_741_824)
        }
        if value >= 1_048_576 {
            return String(format: "%.1f MB", value / 1_048_576)
        }
        return String(format: "%.0f KB", value / 1024)
    }

    public static func episodeNumber(_ value: Double) -> String {
        if value.truncatingRemainder(dividingBy: 1) == 0 {
            let integer = Int(value)
            return integer < 10 ? String(format: "%02d", integer) : "\(integer)"
        }
        return String(format: "%.1f", value)
    }
}
