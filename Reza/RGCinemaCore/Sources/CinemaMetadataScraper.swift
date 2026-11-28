import Foundation

public protocol CinemaHTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public final class URLSessionCinemaHTTPClient: CinemaHTTPClient, @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 20
            self.session = URLSession(configuration: config)
        }
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }
}

public actor CinemaMetadataCache {
    private let cacheDirectory: URL
    private let indexFileURL: URL
    private var entries: [String: CinemaMetadata] = [:]
    private var missedAt: [String: Date] = [:]
    private var loaded = false

    public init(directory: URL? = nil) {
        if let directory {
            self.cacheDirectory = directory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.cacheDirectory = base.appendingPathComponent("RegramCinema", isDirectory: true)
        }
        self.indexFileURL = self.cacheDirectory.appendingPathComponent("metadata-cache-v3.json")
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: indexFileURL),
              let decoded = try? JSONDecoder().decode([String: CinemaMetadata].self, from: data) else {
            return
        }
        entries = decoded
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: indexFileURL, options: .atomic)
        }
    }

    public func cachedMetadata(for seriesKey: String) -> CinemaMetadata? {
        loadIfNeeded()
        return entries[seriesKey]
    }

    public func allCached() -> [String: CinemaMetadata] {
        loadIfNeeded()
        return entries
    }

    public func isRecentlyMissed(_ seriesKey: String, ttl: TimeInterval = 3600) -> Bool {
        if let date = missedAt[seriesKey], Date().timeIntervalSince(date) < ttl {
            return true
        }
        return false
    }

    public func store(_ metadata: CinemaMetadata, for seriesKey: String) {
        loadIfNeeded()
        entries[seriesKey] = metadata
        missedAt.removeValue(forKey: seriesKey)
        persist()
    }

    public func markMissed(_ seriesKey: String) {
        missedAt[seriesKey] = Date()
    }

    public func remove(for seriesKey: String) {
        loadIfNeeded()
        entries.removeValue(forKey: seriesKey)
        missedAt.removeValue(forKey: seriesKey)
        persist()
    }

    public func clearAll() {
        loaded = true
        entries.removeAll()
        missedAt.removeAll()
        try? FileManager.default.removeItem(at: indexFileURL)
        let imagesDir = cacheDirectory.appendingPathComponent("images", isDirectory: true)
        try? FileManager.default.removeItem(at: imagesDir)
    }

    public func cachedImageData(for urlString: String) -> Data? {
        let path = imageFileURL(for: urlString)
        return try? Data(contentsOf: path)
    }

    public func storeImageData(_ data: Data, for urlString: String) {
        let imagesDir = cacheDirectory.appendingPathComponent("images", isDirectory: true)
        try? FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        let path = imageFileURL(for: urlString)
        try? data.write(to: path, options: .atomic)
    }

    private func imageFileURL(for urlString: String) -> URL {
        let imagesDir = cacheDirectory.appendingPathComponent("images", isDirectory: true)
        let hash = fnv1aHex(urlString)
        return imagesDir.appendingPathComponent("\(hash).img")
    }

    private func fnv1aHex(_ string: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(format: "%016llx", hash)
    }
}

public actor CinemaMetadataScraper {
    public static let shared = CinemaMetadataScraper()

    private let http: CinemaHTTPClient
    public let cache: CinemaMetadataCache
    private var inFlight: [String: Task<CinemaMetadata?, Never>] = [:]
    private let userAgent = "RezaCinema/1.0 (https://github.com/dandibbert/Regram-ios)"

    public init(http: CinemaHTTPClient = URLSessionCinemaHTTPClient(), cache: CinemaMetadataCache = CinemaMetadataCache()) {
        self.http = http
        self.cache = cache
    }

    private static func normalizedHTTPS(_ urlString: String?) -> String? {
        guard let raw = urlString?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.lowercased().hasPrefix("http://") {
            return "https://" + raw.dropFirst("http://".count)
        }
        return raw
    }

    public func metadata(
        for series: CinemaSeries,
        customQuery: String? = nil,
        tmdbAPIKey: String = "",
        provider: CinemaMetadataProviderPreference = .auto,
        forceRefresh: Bool = false
    ) async -> CinemaMetadata? {
        if !forceRefresh {
            if let existing = await cache.cachedMetadata(for: series.seriesKey) {
                return existing
            }
            if await cache.isRecentlyMissed(series.seriesKey) {
                return nil
            }
        } else {
            await cache.remove(for: series.seriesKey)
        }

        if let task = inFlight[series.seriesKey] {
            return await task.value
        }

        let task = Task<CinemaMetadata?, Never> {
            let result = await performScrape(
                series: series,
                customQuery: customQuery,
                tmdbAPIKey: tmdbAPIKey,
                provider: provider
            )
            if let result {
                await cache.store(result, for: series.seriesKey)
            } else {
                await cache.markMissed(series.seriesKey)
            }
            return result
        }
        inFlight[series.seriesKey] = task
        let value = await task.value
        inFlight.removeValue(forKey: series.seriesKey)
        return value
    }

    public func fetchImageData(urlString: String) async -> Data? {
        let normalized = Self.normalizedHTTPS(urlString) ?? urlString
        if let cached = await cache.cachedImageData(for: normalized) {
            return cached
        }
        guard let url = URL(string: normalized) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await http.data(for: request),
              (200..<300).contains(response.statusCode),
              !data.isEmpty else {
            return nil
        }
        await cache.storeImageData(data, for: normalized)
        return data
    }

    private func performScrape(
        series: CinemaSeries,
        customQuery: String?,
        tmdbAPIKey: String,
        provider: CinemaMetadataProviderPreference
    ) async -> CinemaMetadata? {
        let queries = candidateQueries(for: series, customQuery: customQuery)
        let referenceTitles = ([customQuery, series.title, series.originalTitle, series.scrapeQuery])
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let trimmedTMDB = tmdbAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)

        var bgmResult: CinemaMetadata?
        if provider != .tmdb {
            for query in queries {
                if let hit = await scrapeBangumi(
                    query: query,
                    referenceTitles: referenceTitles,
                    season: series.season,
                    seriesKey: series.seriesKey,
                    allowLooseMatch: customQuery != nil
                ) {
                    bgmResult = hit
                    break
                }
            }
        }

        if provider == .bangumi {
            return bgmResult
        }

        if !trimmedTMDB.isEmpty {
            for query in queries {
                if let tmdbHit = await scrapeTMDB(query: query, year: series.year, apiKey: trimmedTMDB, seriesKey: series.seriesKey) {
                    if let bgm = bgmResult {
                        return CinemaMetadata(
                            queryKey: series.seriesKey,
                            source: .combined,
                            externalId: bgm.externalId,
                            title: bgm.title,
                            originalTitle: bgm.originalTitle ?? tmdbHit.originalTitle,
                            summary: (bgm.summary?.isEmpty == false) ? bgm.summary : tmdbHit.summary,
                            rating: bgm.rating ?? tmdbHit.rating,
                            airDate: bgm.airDate ?? tmdbHit.airDate,
                            totalEpisodes: bgm.totalEpisodes ?? tmdbHit.totalEpisodes,
                            posterURL: bgm.posterURL ?? tmdbHit.posterURL,
                            backdropURL: tmdbHit.backdropURL ?? bgm.backdropURL,
                            tags: bgm.tags.isEmpty ? tmdbHit.tags : bgm.tags,
                            episodes: bgm.episodes,
                            fetchedAt: Date()
                        )
                    }
                    return tmdbHit
                }
            }
        }

        return bgmResult
    }

    private func candidateQueries(for series: CinemaSeries, customQuery: String?) -> [String] {
        var list: [String] = []
        func appendUnique(_ value: String?) {
            guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return }
            if !list.contains(v) { list.append(v) }
        }
        appendUnique(customQuery)
        appendUnique(series.scrapeQuery)
        if let season = series.season, season > 1 {
            appendUnique("\(series.title) 第\(season)季")
        }
        appendUnique(series.title)
        if let orig = series.originalTitle {
            if let season = series.season, season > 1 {
                appendUnique("\(orig) Season \(season)")
            }
            appendUnique(orig)
        }
        return list
    }

    private func scrapeBangumi(
        query: String,
        referenceTitles: [String],
        season: Int?,
        seriesKey: String,
        allowLooseMatch: Bool
    ) async -> CinemaMetadata? {
        guard let url = URL(string: "https://api.bgm.tv/v0/search/subjects?limit=8") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let payload = BangumiSearchRequest(keyword: query, filter: .init(type: [2]))
        request.httpBody = try? JSONEncoder().encode(payload)

        guard let (data, response) = try? await http.data(for: request),
              (200..<300).contains(response.statusCode),
              let decoded = try? JSONDecoder().decode(BangumiSearchResponse.self, from: data),
              !decoded.data.isEmpty else {
            return nil
        }

        guard let best = pickBestBangumiSubject(
            decoded.data,
            query: query,
            referenceTitles: referenceTitles,
            season: season,
            allowLooseMatch: allowLooseMatch
        ) else {
            return nil
        }
        let episodes = await fetchBangumiEpisodes(subjectId: best.id)
        let title = (best.name_cn?.isEmpty == false) ? best.name_cn! : best.name
        let orig = best.name == title ? nil : best.name
        let poster = Self.normalizedHTTPS(best.images?.large ?? best.images?.common ?? best.images?.medium)
        let score = (best.score ?? best.rating?.score).flatMap { $0 > 0 ? $0 : nil }
        let tags = (best.tags ?? []).prefix(5).map(\.name)

        return CinemaMetadata(
            queryKey: seriesKey,
            source: .bangumi,
            externalId: "bgm:\(best.id)",
            title: title,
            originalTitle: orig,
            summary: best.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
            rating: score,
            airDate: best.date,
            totalEpisodes: best.eps,
            posterURL: poster,
            backdropURL: poster,
            tags: tags,
            episodes: episodes,
            fetchedAt: Date()
        )
    }

    private func pickBestBangumiSubject(
        _ subjects: [BangumiSubject],
        query: String,
        referenceTitles: [String],
        season: Int?,
        allowLooseMatch: Bool
    ) -> BangumiSubject? {
        let normalizedRefs = ([query] + referenceTitles)
            .map { CinemaTitleParser.normalizeKey($0) }
            .filter { $0.count >= 2 }
        var bestSubject: BangumiSubject?
        var bestTotal = Int.min
        for subject in subjects {
            let nameScore = bangumiNameRelevance(subject, normalizedRefs: normalizedRefs)
            if !allowLooseMatch && nameScore < 25 {
                continue
            }
            let total = nameScore + bangumiBonusScore(subject, season: season)
            if total > bestTotal {
                bestTotal = total
                bestSubject = subject
            }
        }
        return bestSubject
    }

    private func bangumiNameRelevance(_ subject: BangumiSubject, normalizedRefs: [String]) -> Int {
        let rawCandidates = [subject.name_cn ?? "", subject.name].filter { !$0.isEmpty }
        var best = 0
        for ref in normalizedRefs {
            let refCJK = cjkCharacters(ref)
            let refWords = latinWords(ref)
            for rawCand in rawCandidates {
                let cand = CinemaTitleParser.normalizeKey(rawCand)
                guard cand.count >= 2 else { continue }
                if cand == ref {
                    best = max(best, 120)
                    continue
                }
                let candCJK = cjkCharacters(cand)
                if !refCJK.isEmpty && !candCJK.isEmpty {
                    let refCJKStr = String(refCJK)
                    let candCJKStr = String(candCJK)
                    if candCJKStr == refCJKStr {
                        best = max(best, 115)
                    } else if (candCJKStr.contains(refCJKStr) && refCJKStr.count >= 2) || (refCJKStr.contains(candCJKStr) && candCJKStr.count >= 2) {
                        let ratio = Double(min(candCJKStr.count, refCJKStr.count)) / Double(max(candCJKStr.count, refCJKStr.count))
                        best = max(best, Int(55 + ratio * 50))
                    } else {
                        let common = Set(refCJK).intersection(Set(candCJK)).count
                        let minCount = min(Set(refCJK).count, Set(candCJK).count)
                        if minCount >= 3 {
                            let overlap = Double(common) / Double(minCount)
                            if overlap >= 0.72 {
                                best = max(best, Int(overlap * 50))
                            }
                        }
                    }
                    continue
                }
                let candWords = latinWords(rawCand)
                if !refWords.isEmpty && !candWords.isEmpty {
                    if cand.contains(ref) && ref.count >= 4 {
                        best = max(best, 80)
                    } else if ref.contains(cand) && cand.count >= 4 {
                        best = max(best, 75)
                    } else {
                        let common = refWords.intersection(candWords).count
                        let denom = max(1, min(refWords.count, candWords.count))
                        let ratio = Double(common) / Double(denom)
                        if common >= 1 && ratio >= 0.6 {
                            best = max(best, Int(45 + ratio * 40))
                        }
                    }
                }
            }
        }
        return best
    }

    private func cjkCharacters(_ text: String) -> [Character] {
        return text.filter { ch in
            ch.unicodeScalars.contains { s in
                let v = s.value
                return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0x3040...0x30FF).contains(v)
            }
        }
    }

    private func latinWords(_ text: String) -> Set<String> {
        let lower = text.lowercased()
        let parts = lower.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
        return Set(parts.filter { $0.count >= 2 })
    }

    private func bangumiBonusScore(_ subject: BangumiSubject, season: Int?) -> Int {
        var score = 0
        if let season {
            let combined = (subject.name_cn ?? "") + " " + subject.name
            let markers = ["第\(season)季", "Season \(season)", "\(season)th Season", "\(season)rd Season", "\(season)nd Season"]
            if season == 1 {
                if !combined.contains("第2季") && !combined.contains("第二季") && !combined.contains("第3季") && !combined.contains("第4季") {
                    score += 15
                }
            } else {
                let cnDigit = ["", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十"]
                var seasonHit = markers.contains { combined.localizedCaseInsensitiveContains($0) }
                if season < cnDigit.count && combined.contains("第\(cnDigit[season])季") {
                    seasonHit = true
                }
                if seasonHit { score += 60 }
            }
        }
        if subject.type == 2 { score += 10 }
        if subject.images?.large != nil { score += 5 }
        return score
    }

    private func fetchBangumiEpisodes(subjectId: Int) async -> [CinemaEpisodeMetadata] {
        guard let url = URL(string: "https://api.bgm.tv/v0/episodes?subject_id=\(subjectId)&type=0&limit=100") else {
            return []
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await http.data(for: request),
              (200..<300).contains(response.statusCode),
              let decoded = try? JSONDecoder().decode(BangumiEpisodesResponse.self, from: data) else {
            return []
        }
        return decoded.data.map { ep in
            let title = (ep.name_cn?.isEmpty == false) ? ep.name_cn! : (ep.name ?? "")
            let orig = (ep.name != nil && ep.name != title) ? ep.name : nil
            return CinemaEpisodeMetadata(
                number: ep.sort ?? Double(ep.ep ?? 0),
                title: title,
                originalTitle: orig,
                airDate: ep.airdate,
                durationText: ep.duration
            )
        }
    }

    private func scrapeTMDB(query: String, year: Int?, apiKey: String, seriesKey: String) async -> CinemaMetadata? {
        var components = URLComponents(string: "https://api.themoviedb.org/3/search/multi")
        let isBearer = apiKey.count > 40 && apiKey.contains(".")
        var items = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "language", value: "zh-CN"),
            URLQueryItem(name: "include_adult", value: "false")
        ]
        if !isBearer {
            items.append(URLQueryItem(name: "api_key", value: apiKey))
        }
        components?.queryItems = items
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if isBearer {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        guard let (data, response) = try? await http.data(for: request),
              (200..<300).contains(response.statusCode),
              let decoded = try? JSONDecoder().decode(TMDBSearchResponse.self, from: data) else {
            return nil
        }

        let candidates = decoded.results.filter { $0.media_type == "tv" || $0.media_type == "movie" }
        guard let best = candidates.first(where: { item in
            guard let year else { return true }
            let dateStr = item.first_air_date ?? item.release_date ?? ""
            return dateStr.hasPrefix("\(year)")
        }) ?? candidates.first else {
            return nil
        }

        let title = best.name ?? best.title ?? query
        let orig = best.original_name ?? best.original_title
        let posterURL = best.poster_path.map { "https://image.tmdb.org/t/p/w500\($0)" }
        let backdropURL = best.backdrop_path.map { "https://image.tmdb.org/t/p/w1280\($0)" }

        return CinemaMetadata(
            queryKey: seriesKey,
            source: .tmdb,
            externalId: "tmdb:\(best.media_type ?? "tv"):\(best.id)",
            title: title,
            originalTitle: orig == title ? nil : orig,
            summary: best.overview?.trimmingCharacters(in: .whitespacesAndNewlines),
            rating: best.vote_average.flatMap { $0 > 0 ? ($0 * 10).rounded() / 10 : nil },
            airDate: best.first_air_date ?? best.release_date,
            totalEpisodes: nil,
            posterURL: posterURL,
            backdropURL: backdropURL ?? posterURL,
            tags: [],
            episodes: [],
            fetchedAt: Date()
        )
    }
}

private struct BangumiSearchRequest: Encodable {
    struct Filter: Encodable {
        let type: [Int]
    }
    let keyword: String
    let filter: Filter
}

private struct BangumiSearchResponse: Decodable {
    let data: [BangumiSubject]
}

private struct BangumiSubject: Decodable {
    struct Images: Decodable {
        let large: String?
        let common: String?
        let medium: String?
    }
    struct Rating: Decodable {
        let score: Double?
    }
    struct Tag: Decodable {
        let name: String
    }
    let id: Int
    let type: Int?
    let name: String
    let name_cn: String?
    let summary: String?
    let date: String?
    let eps: Int?
    let score: Double?
    let rating: Rating?
    let images: Images?
    let tags: [Tag]?
}

private struct BangumiEpisodesResponse: Decodable {
    let data: [BangumiEpisodeItem]
}

private struct BangumiEpisodeItem: Decodable {
    let id: Int
    let ep: Int?
    let sort: Double?
    let name: String?
    let name_cn: String?
    let airdate: String?
    let duration: String?
}

private struct TMDBSearchResponse: Decodable {
    let results: [TMDBSearchItem]
}

private struct TMDBSearchItem: Decodable {
    let id: Int
    let media_type: String?
    let name: String?
    let title: String?
    let original_name: String?
    let original_title: String?
    let overview: String?
    let poster_path: String?
    let backdrop_path: String?
    let vote_average: Double?
    let first_air_date: String?
    let release_date: String?
}
