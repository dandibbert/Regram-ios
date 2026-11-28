import Foundation

public enum CinemaCatalogBuilder {
    public static func buildCatalog(
        from records: [CinemaVideoRecord],
        metadataMap: [String: CinemaMetadata] = [:],
        sortOrder: CinemaSortOrder = .latest,
        filter: CinemaFilterKind = .all
    ) -> CinemaCatalog {
        let grouped = groupRecords(records, metadataMap: metadataMap)
        let continueItems = buildContinueWatching(from: grouped)
        let filtered = applyFilter(grouped, filter: filter)
        let sorted = applySort(filtered, sortOrder: sortOrder)
        return CinemaCatalog(
            series: sorted,
            continueWatching: continueItems,
            totalVideos: records.count
        )
    }

    public static func buildSearchCatalog(
        from records: [CinemaVideoRecord],
        query: String,
        metadataMap: [String: CinemaMetadata] = [:]
    ) -> CinemaCatalog {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return buildCatalog(from: records, metadataMap: metadataMap)
        }
        let tokens = trimmed
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        let matching = records.filter { record in
            let parsed = CinemaTitleParser.parse(caption: record.caption, fileName: record.fileName)
            let meta = metadataMap[parsed.seriesKey]
            let haystack = [
                record.caption,
                record.fileName ?? "",
                parsed.displayTitle,
                parsed.originalTitle ?? "",
                parsed.releaseGroup ?? "",
                parsed.arcTitle ?? "",
                parsed.hashtags.joined(separator: " "),
                meta?.title ?? "",
                meta?.originalTitle ?? ""
            ].joined(separator: " ").lowercased()
            return tokens.allSatisfy { haystack.contains($0) }
        }
        let grouped = groupRecords(matching, metadataMap: metadataMap)
        let sorted = grouped.sorted { lhs, rhs in
            let lExact = lhs.displayTitle.lowercased().contains(trimmed.lowercased())
            let rExact = rhs.displayTitle.lowercased().contains(trimmed.lowercased())
            if lExact != rExact { return lExact }
            if lhs.isSeries != rhs.isSeries { return lhs.isSeries }
            if lhs.episodes.count != rhs.episodes.count { return lhs.episodes.count > rhs.episodes.count }
            return lhs.latestDate > rhs.latestDate
        }
        return CinemaCatalog(
            series: sorted,
            continueWatching: [],
            totalVideos: matching.count
        )
    }

    private static func groupRecords(
        _ records: [CinemaVideoRecord],
        metadataMap: [String: CinemaMetadata]
    ) -> [CinemaSeries] {
        let orderedRecords = records.sorted { lhs, rhs in
            if lhs.peerId != rhs.peerId { return lhs.peerId < rhs.peerId }
            if lhs.namespace != rhs.namespace { return lhs.namespace < rhs.namespace }
            return lhs.messageId < rhs.messageId
        }

        var buckets: [String: [(CinemaVideoRecord, CinemaParsedTitle)]] = [:]
        var bucketMetadata: [String: CinemaMetadata] = [:]
        var bucketSourceKeys: [String: Set<String>] = [:]
        var seenRecordKeys: Set<String> = []

        for record in orderedRecords {
            guard seenRecordKeys.insert(record.uniqueKey).inserted else { continue }
            let parsed = CinemaTitleParser.parse(caption: record.caption, fileName: record.fileName)
            let meta = metadataMap[parsed.seriesKey]
            let targetKey: String
            if let meta {
                let effectiveSeason = parsed.season ?? 1
                targetKey = "ext:\(meta.externalId)#s\(effectiveSeason)"
                if bucketMetadata[targetKey] == nil {
                    bucketMetadata[targetKey] = meta
                }
            } else {
                targetKey = parsed.seriesKey
            }
            buckets[targetKey, default: []].append((record, parsed))
            bucketSourceKeys[targetKey, default: []].insert(parsed.seriesKey)
            bucketSourceKeys[targetKey, default: []].insert(targetKey)
        }

        var result: [CinemaSeries] = []
        result.reserveCapacity(buckets.count)

        for (seriesKey, items) in buckets {
            guard let first = items.first else { continue }
            let metadata = bucketMetadata[seriesKey] ?? metadataMap[seriesKey]
            let sourceKeys = bucketSourceKeys[seriesKey] ?? [seriesKey]
            var episodeBuckets: [String: [CinemaEpisodeVersion]] = [:]

            for (record, parsed) in items {
                let epKey: String
                if let num = parsed.episodeNumber {
                    let prefix = parsed.isSpecial ? "sp" : "ep"
                    epKey = "\(prefix):\(String(format: "%.1f", num))"
                } else if parsed.isSpecial {
                    epKey = "sp:msg:\(record.messageId)"
                } else {
                    epKey = "single:msg:\(record.messageId)"
                }
                episodeBuckets[epKey, default: []].append(CinemaEpisodeVersion(record: record, parsed: parsed))
            }

            var episodes: [CinemaEpisode] = []
            for (epKey, rawVersions) in episodeBuckets {
                let sortedVersions = rawVersions.sorted { lhs, rhs in
                    let lScore = qualityRank(lhs.resolution)
                    let rScore = qualityRank(rhs.resolution)
                    if lScore != rScore { return lScore > rScore }
                    if lhs.record.isCached != rhs.record.isCached { return lhs.record.isCached }
                    return lhs.record.date > rhs.record.date
                }
                let primary = sortedVersions[0]
                let epNum = primary.parsed.episodeNumber
                let label = primary.parsed.episodeLabel ?? (items.count > 1 ? primary.parsed.displayTitle : "正片")
                let scrapedInfo = metadata?.episodeInfo(for: epNum)
                episodes.append(CinemaEpisode(
                    id: "\(seriesKey):\(epKey)",
                    seriesKey: seriesKey,
                    season: primary.parsed.season,
                    episodeNumber: epNum,
                    episodeLabel: label,
                    isSpecial: primary.parsed.isSpecial,
                    versions: sortedVersions,
                    scrapedInfo: scrapedInfo
                ))
            }

            episodes.sort { lhs, rhs in
                if lhs.isSpecial != rhs.isSpecial { return !lhs.isSpecial }
                switch (lhs.episodeNumber, rhs.episodeNumber) {
                case let (l?, r?):
                    if l != r { return l < r }
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    break
                }
                return lhs.latestDate < rhs.latestDate
            }

            let latestRecord = items.max(by: { $0.0.date < $1.0.date })?.0 ?? first.0
            let bestParsed = items.max(by: { lhs, rhs in
                let lScore = (lhs.1.originalTitle != nil ? 2 : 0) + (lhs.1.arcTitle != nil ? 1 : 0)
                let rScore = (rhs.1.originalTitle != nil ? 2 : 0) + (rhs.1.arcTitle != nil ? 1 : 0)
                if lScore != rScore { return lScore < rScore }
                return lhs.0.date < rhs.0.date
            })?.1 ?? first.1

            var allTags: [String] = []
            for (_, p) in items {
                for tag in p.hashtags + p.technicalTags where !allTags.contains(tag) {
                    allTags.append(tag)
                }
            }
            let bestResolution = items
                .compactMap { $0.1.resolution ?? $0.0.inferredResolution }
                .max(by: { qualityRank($0) < qualityRank($1) })

            result.append(CinemaSeries(
                seriesKey: seriesKey,
                sourceSeriesKeys: sourceKeys,
                franchiseKey: bestParsed.franchiseKey,
                title: bestParsed.displayTitle,
                originalTitle: items.compactMap(\.1.originalTitle).first,
                season: bestParsed.season ?? items.compactMap(\.1.season).first,
                arcTitle: bestParsed.arcTitle ?? items.compactMap(\.1.arcTitle).first,
                year: items.compactMap(\.1.year).first,
                scrapeQuery: bestParsed.scrapeQuery,
                episodes: episodes,
                latestDate: latestRecord.date,
                representativeRecord: latestRecord,
                tags: Array(allTags.prefix(8)),
                bestResolution: bestResolution,
                metadata: metadata
            ))
        }

        return result
    }

    private static func buildContinueWatching(from seriesList: [CinemaSeries]) -> [CinemaContinueItem] {
        var items: [CinemaContinueItem] = []
        for series in seriesList {
            for episode in series.episodes {
                if let version = episode.versions.first(where: { $0.record.isInProgress }) {
                    items.append(CinemaContinueItem(series: series, episode: episode, version: version))
                    break
                }
            }
        }
        return items.sorted { $0.version.record.date > $1.version.record.date }
    }

    private static func applyFilter(_ seriesList: [CinemaSeries], filter: CinemaFilterKind) -> [CinemaSeries] {
        switch filter {
        case .all:
            return seriesList
        case .series:
            return seriesList.filter(\.isSeries)
        case .movies:
            return seriesList.filter { !$0.isSeries }
        case .unwatched:
            return seriesList.filter(\.hasUnwatched)
        case .cached:
            return seriesList.filter(\.hasCached)
        }
    }

    private static func applySort(_ seriesList: [CinemaSeries], sortOrder: CinemaSortOrder) -> [CinemaSeries] {
        switch sortOrder {
        case .latest:
            return seriesList.sorted { lhs, rhs in
                if lhs.latestDate != rhs.latestDate { return lhs.latestDate > rhs.latestDate }
                return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
            }
        case .rating:
            return seriesList.sorted { lhs, rhs in
                let lr = lhs.metadata?.rating ?? -1
                let rr = rhs.metadata?.rating ?? -1
                if lr != rr { return lr > rr }
                return lhs.latestDate > rhs.latestDate
            }
        case .title:
            return seriesList.sorted {
                $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending
            }
        case .episodeCount:
            return seriesList.sorted { lhs, rhs in
                if lhs.episodes.count != rhs.episodes.count { return lhs.episodes.count > rhs.episodes.count }
                return lhs.latestDate > rhs.latestDate
            }
        }
    }

    private static func qualityRank(_ resolution: String?) -> Int {
        switch resolution?.uppercased() {
        case "4K", "2160P": return 5
        case "2K", "1440P": return 4
        case "1080P": return 3
        case "720P": return 2
        case "480P": return 1
        default: return 0
        }
    }
}
