import Foundation
import UIKit
import SwiftUI
import Combine
import Postbox
import TelegramCore
import SwiftSignalKit
import AccountContext
import TelegramPresentationData
import TinyThumbnail
import MediaResources
import RGCinemaCore

@MainActor
public final class CinemaSafeAreaModel: ObservableObject {
    @Published public var topInset: CGFloat = 0
    @Published public var bottomInset: CGFloat = 0
    @Published public var leftInset: CGFloat = 0
    @Published public var rightInset: CGFloat = 0

    public init() {}

    public func update(top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat) {
        if self.topInset != top { self.topInset = top }
        if self.bottomInset != bottom { self.bottomInset = bottom }
        if self.leftInset != left { self.leftInset = left }
        if self.rightInset != right { self.rightInset = right }
    }
}

@MainActor
public final class CinemaChannelViewModel: ObservableObject {
    public let context: AccountContext
    public let peerId: PeerId
    public let accountId: Int64

    @Published public var channelTitle: String = ""
    @Published public var channelSubtitle: String = ""
    @Published public var isDarkTheme: Bool = true
    @Published public var accentColor: Color = .blue
    @Published public var themeBackgroundColor: Color?
    @Published public var themeElevatedColor: Color?

    @Published public var catalog: CinemaCatalog = .empty
    @Published public var searchCatalog: CinemaCatalog = .empty
    @Published public var isLoadingInitial: Bool = true
    @Published public var isLoadingMore: Bool = false
    @Published public var hasMore: Bool = true
    @Published public var totalServerCount: Int = 0

    @Published public var searchText: String = ""
    @Published public var activeSearchQuery: String = ""
    @Published public var isSearchingServer: Bool = false
    @Published public var serverSearchHasMore: Bool = false

    @Published public var filter: CinemaFilterKind = .all
    @Published public var sortOrder: CinemaSortOrder
    @Published public var posterAspect: CinemaPosterAspect
    @Published public var scrapingEnabled: Bool
    @Published public var metadataProvider: CinemaMetadataProviderPreference
    @Published public var autoPlayNextEpisode: Bool
    @Published public var tmdbAPIKey: String

    @Published public var showHistorySheet: Bool = false
    @Published public var showSettingsSheet: Bool = false
    @Published public var didClearCacheBanner: Bool = false
    @Published public var searchHistory: [String] = []
    @Published public var watchHistory: [CinemaWatchHistoryEntry] = []
    @Published public var metadataMap: [String: CinemaMetadata] = [:]
    @Published public var scrapingKeys: Set<String> = []
    @Published public var remoteImages: [String: UIImage] = [:]
    @Published public var videoThumbnails: [String: UIImage] = [:]

    @Published public var customMatchSeries: CinemaSeries?
    @Published public var customMatchQuery: String = ""
    @Published public var currentlyPlayingRecordKey: String?

    public var onPopBack: (() -> Void)?
    public var onOpenSeriesDetail: ((CinemaSeries) -> Void)?
    public var onSwitchToChat: (() -> Void)?
    public var onLocateMessage: ((MessageId) -> Void)?
    public var onDisableCinemaMode: (() -> Void)?
    public var onPlayVideoMessage: ((
        _ message: Message,
        _ resumeTimecode: Double?,
        _ onProgressUpdate: @escaping (Double?) -> Void,
        _ onPlaybackCompleted: @escaping (_ dismissCurrentPlayer: @escaping () -> Void) -> Void,
        _ onDismissed: @escaping () -> Void
    ) -> Void)?

    private var messagesByKey: [String: Message] = [:]
    private var recordsByKey: [String: CinemaVideoRecord] = [:]
    private var searchRecordsByKey: [String: CinemaVideoRecord] = [:]

    private var browseState: SearchMessagesState?
    private var serverSearchState: SearchMessagesState?
    private var activeBrowseTag: MessageTags = .video
    private var triedFileFallback = false

    private let peerDisposable = MetaDisposable()
    private let themeDisposable = MetaDisposable()
    private let browseDisposable = MetaDisposable()
    private let searchDisposable = MetaDisposable()
    private let historyLoadDisposable = MetaDisposable()
    private var thumbnailDisposables: [String: Disposable] = [:]
    private var loadingImageURLs: Set<String> = []
    private var scrapeQueueTask: Task<Void, Never>?
    private var searchDebounceTask: Task<Void, Never>?
    private var foregroundObserver: NSObjectProtocol?

    private var activePlaybackSeriesKey: String?
    private var activePlaybackEpisodeId: String?
    private var completedMessageIdsInSession: Set<MessageId> = []
    private var lastAutoAdvanceMessageId: MessageId?
    private var lastAutoAdvanceDate: Date?
    private var pendingAutoNextEpisode: (episode: CinemaEpisode, series: CinemaSeries)?

    public init(context: AccountContext, peerId: PeerId) {
        self.context = context
        self.peerId = peerId
        self.accountId = context.account.peerId.toInt64()

        let presentation = context.sharedContext.currentPresentationData.with { $0 }
        let theme = presentation.theme
        self.isDarkTheme = theme.overallDarkAppearance
        self.accentColor = Color(uiColor: theme.list.itemAccentColor)
        self.themeBackgroundColor = Color(uiColor: theme.list.plainBackgroundColor)
        self.themeElevatedColor = Color(uiColor: theme.list.itemBlocksBackgroundColor)

        let prefs = CinemaPreferencesStore.shared.preferences
        self.sortOrder = prefs.sortOrder
        self.posterAspect = prefs.posterAspect
        self.scrapingEnabled = prefs.scrapingEnabled
        self.metadataProvider = prefs.metadataProvider
        self.autoPlayNextEpisode = prefs.autoPlayNextEpisode
        self.tmdbAPIKey = prefs.tmdbAPIKey
        self.searchHistory = prefs.searchHistory
        self.watchHistory = CinemaPreferencesStore.shared.watchHistory(accountId: accountId, peerId: peerId.toInt64())

        loadPeerInfo()
        subscribeTheme()
        installObservers()

        Task {
            let cached = await CinemaMetadataScraper.shared.cache.allCached()
            self.metadataMap = cached
            self.rebuildCatalogs()
        }
        loadInitialPage()
    }

    deinit {
        peerDisposable.dispose()
        themeDisposable.dispose()
        browseDisposable.dispose()
        searchDisposable.dispose()
        historyLoadDisposable.dispose()
        thumbnailDisposables.values.forEach { $0.dispose() }
        scrapeQueueTask?.cancel()
        searchDebounceTask?.cancel()
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
    }

    public func updateTheme(_ theme: PresentationTheme) {
        self.isDarkTheme = theme.overallDarkAppearance
        self.accentColor = Color(uiColor: theme.list.itemAccentColor)
        self.themeBackgroundColor = Color(uiColor: theme.list.plainBackgroundColor)
        self.themeElevatedColor = Color(uiColor: theme.list.itemBlocksBackgroundColor)
    }

    public var isSearching: Bool {
        !activeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func series(for key: String) -> CinemaSeries? {
        let searchPool = isSearching ? searchCatalog.series : []
        if let exact = searchPool.first(where: { $0.seriesKey == key || $0.sourceSeriesKeys.contains(key) }) {
            return exact
        }
        if let hit = catalog.series.first(where: { $0.seriesKey == key || $0.sourceSeriesKeys.contains(key) }) {
            return hit
        }
        return nil
    }

    public func relatedSeasons(for series: CinemaSeries) -> [CinemaSeries] {
        let pool = isSearching ? searchCatalog.series : catalog.series
        let matches = pool.filter { $0.franchiseKey == series.franchiseKey }
        guard matches.count > 1 else { return [] }
        return matches.sorted { lhs, rhs in
            let l = lhs.season ?? 0
            let r = rhs.season ?? 0
            if l != r { return l < r }
            return lhs.latestDate < rhs.latestDate
        }
    }

    public func openSeries(_ series: CinemaSeries) {
        showHistorySheet = false
        onOpenSeriesDetail?(series)
        ensureScrapedIfNeeded(for: series)
    }

    public func ensureScrapedIfNeeded(for series: CinemaSeries) {
        guard scrapingEnabled else { return }
        if metadataMap[series.seriesKey] != nil || scrapingKeys.contains(series.seriesKey) {
            return
        }
        ensureScraped(series: series, forceRefresh: false)
    }

    public func refreshOnAppear() {
        refreshStoredPlaybackStates()
        reloadHistoryFromStore()
    }

    public func applySearchHistory(_ query: String) {
        showHistorySheet = false
        searchText = query
        activeSearchQuery = query
        CinemaPreferencesStore.shared.addSearchHistory(query)
        reloadHistoryFromStore()
        rebuildCatalogs()
        runServerSearch(query: query, reset: true)
    }

    public func removeSearchHistory(_ query: String) {
        CinemaPreferencesStore.shared.removeSearchHistory(query)
        reloadHistoryFromStore()
    }

    public func clearSearchHistory() {
        CinemaPreferencesStore.shared.clearSearchHistory()
        reloadHistoryFromStore()
    }

    public func removeWatchHistoryEntry(_ entry: CinemaWatchHistoryEntry) {
        CinemaPreferencesStore.shared.removeWatchHistory(id: entry.id)
        reloadHistoryFromStore()
    }

    public func clearWatchHistory() {
        CinemaPreferencesStore.shared.clearWatchHistory(accountId: accountId, peerId: peerId.toInt64())
        reloadHistoryFromStore()
    }

    public func playHistoryEntry(_ entry: CinemaWatchHistoryEntry) {
        let recordKey = entry.recordUniqueKey
        let resolvedSeries = series(for: entry.seriesKey)
        let resolvedEpisode = resolvedSeries?.episodes.first(where: { ep in
            ep.versions.contains { $0.record.uniqueKey == recordKey }
        })
        let resolvedRecord = recordsByKey[recordKey] ?? searchRecordsByKey[recordKey]

        if let message = messagesByKey[recordKey] {
            showHistorySheet = false
            activePlaybackSeriesKey = resolvedSeries?.seriesKey ?? entry.seriesKey
            activePlaybackEpisodeId = resolvedEpisode?.id
            currentlyPlayingRecordKey = recordKey

            let duration = max(entry.duration, resolvedRecord?.duration ?? 0)
            let position = entry.position > 0 ? entry.position : (resolvedRecord?.playbackPosition ?? 0)
            CinemaPreferencesStore.shared.recordWatchHistory(CinemaWatchHistoryEntry(
                accountId: entry.accountId,
                peerId: entry.peerId,
                messageId: entry.messageId,
                namespace: entry.namespace,
                seriesKey: activePlaybackSeriesKey ?? entry.seriesKey,
                seriesTitle: resolvedSeries?.displayTitle ?? entry.seriesTitle,
                episodeLabel: resolvedEpisode?.episodeLabel ?? entry.episodeLabel,
                duration: duration,
                position: position,
                watchedAt: Date()
            ))
            reloadHistoryFromStore()

            let resumeTimecode = resolvedResumeTimecode(position: position, duration: duration)
            launchPlayback(
                message: message,
                recordKey: recordKey,
                peerIdInt64: entry.peerId,
                messageIdInt32: entry.messageId,
                namespaceInt32: entry.namespace,
                duration: duration,
                resumeTimecode: resumeTimecode
            )
            return
        }

        let messageId = MessageId(peerId: PeerId(entry.peerId), namespace: entry.namespace, id: entry.messageId)
        historyLoadDisposable.set((context.engine.messages.getMessagesLoadIfNecessary([messageId]) |> deliverOnMainQueue).start(next: { [weak self] result in
            guard let self else { return }
            if case let .result(messages) = result, let message = messages.first {
                self.messagesByKey[recordKey] = message
                self.ingestMessages([message], intoSearchBucket: false)
                self.rebuildCatalogs()
                self.playHistoryEntry(entry)
            }
        }))
    }

    public func locateHistoryEntryInChat(_ entry: CinemaWatchHistoryEntry) {
        showHistorySheet = false
        let messageId = MessageId(peerId: PeerId(entry.peerId), namespace: entry.namespace, id: entry.messageId)
        onLocateMessage?(messageId)
    }

    public func updateFilter(_ next: CinemaFilterKind) {
        filter = next
        rebuildCatalogs()
    }

    public func updateSortOrder(_ next: CinemaSortOrder) {
        sortOrder = next
        CinemaPreferencesStore.shared.update { $0.sortOrder = next }
        rebuildCatalogs()
    }

    public func togglePosterAspect() {
        let next: CinemaPosterAspect = posterAspect == .poster ? .landscape : .poster
        posterAspect = next
        CinemaPreferencesStore.shared.update { $0.posterAspect = next }
    }

    public func updatePosterAspect(_ next: CinemaPosterAspect) {
        posterAspect = next
        CinemaPreferencesStore.shared.update { $0.posterAspect = next }
    }

    public func updateScrapingEnabled(_ enabled: Bool) {
        scrapingEnabled = enabled
        CinemaPreferencesStore.shared.update { $0.scrapingEnabled = enabled }
        if enabled {
            scheduleBackgroundScraping()
        }
    }

    public func updateMetadataProvider(_ provider: CinemaMetadataProviderPreference) {
        metadataProvider = provider
        CinemaPreferencesStore.shared.update { $0.metadataProvider = provider }
    }

    public func updateAutoPlayNext(_ enabled: Bool) {
        autoPlayNextEpisode = enabled
        CinemaPreferencesStore.shared.update { $0.autoPlayNextEpisode = enabled }
    }

    public func updateTMDBAPIKey(_ value: String) {
        tmdbAPIKey = value
        CinemaPreferencesStore.shared.update { $0.tmdbAPIKey = value.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    public func clearMetadataCacheAndRescrape() {
        Task {
            await CinemaMetadataScraper.shared.cache.clearAll()
            self.metadataMap = [:]
            self.remoteImages = [:]
            self.loadingImageURLs = []
            self.didClearCacheBanner = true
            self.rebuildCatalogs()
            self.scheduleBackgroundScraping()
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if !Task.isCancelled {
                self.didClearCacheBanner = false
            }
        }
    }

    public func refreshChannel() {
        browseState = nil
        activeBrowseTag = .video
        triedFileFallback = false
        hasMore = true
        isLoadingInitial = true
        loadInitialPage()
        refreshStoredPlaybackStates()
    }

    public func handleSearchTextChanged(_ newText: String) {
        searchText = newText
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        activeSearchQuery = trimmed
        if !trimmed.isEmpty {
            showHistorySheet = false
        }
        searchDebounceTask?.cancel()
        if trimmed.isEmpty {
            searchDisposable.set(nil)
            serverSearchRecordsClear()
            rebuildCatalogs()
            return
        }
        rebuildCatalogs()
        searchDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            self?.runServerSearch(query: trimmed, reset: true)
        }
    }

    public func submitSearchNow() {
        searchDebounceTask?.cancel()
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        activeSearchQuery = trimmed
        if trimmed.isEmpty {
            serverSearchRecordsClear()
            rebuildCatalogs()
            return
        }
        showHistorySheet = false
        CinemaPreferencesStore.shared.addSearchHistory(trimmed)
        reloadHistoryFromStore()
        rebuildCatalogs()
        runServerSearch(query: trimmed, reset: true)
    }

    public func clearSearch() {
        searchDebounceTask?.cancel()
        searchText = ""
        activeSearchQuery = ""
        searchDisposable.set(nil)
        serverSearchRecordsClear()
        rebuildCatalogs()
    }

    public func loadMoreSearchResults() {
        guard !isSearchingServer, serverSearchHasMore, !activeSearchQuery.isEmpty else { return }
        runServerSearch(query: activeSearchQuery, reset: false)
    }

    public func loadMoreVideos() {
        guard !isLoadingInitial, !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        fetchBrowsePage(state: browseState, tag: activeBrowseTag)
    }

    public func playSeries(_ series: CinemaSeries) {
        guard let episode = series.nextPlayableEpisode else { return }
        playEpisode(episode, in: series, version: episode.bestPlaybackVersion)
    }

    public func playEpisode(_ episode: CinemaEpisode, in series: CinemaSeries, version: CinemaEpisodeVersion? = nil) {
        let targetVersion = version ?? episode.bestPlaybackVersion
        let record = targetVersion.record
        let recordKey = record.uniqueKey
        guard let message = messagesByKey[recordKey] else { return }

        activePlaybackSeriesKey = series.seriesKey
        activePlaybackEpisodeId = episode.id
        currentlyPlayingRecordKey = recordKey
        pendingAutoNextEpisode = nil

        let storedPos = watchHistory.first(where: { $0.recordUniqueKey == recordKey })?.position
            ?? record.playbackPosition
            ?? 0

        CinemaPreferencesStore.shared.recordWatchHistory(CinemaWatchHistoryEntry(
            accountId: accountId,
            peerId: record.peerId,
            messageId: record.messageId,
            namespace: record.namespace,
            seriesKey: series.seriesKey,
            seriesTitle: series.displayTitle,
            episodeLabel: episode.episodeLabel,
            duration: record.duration,
            position: storedPos,
            watchedAt: Date()
        ))
        reloadHistoryFromStore()

        let resumeTimecode = resolvedResumeTimecode(position: storedPos, duration: record.duration)
        launchPlayback(
            message: message,
            recordKey: recordKey,
            peerIdInt64: record.peerId,
            messageIdInt32: record.messageId,
            namespaceInt32: record.namespace,
            duration: record.duration,
            resumeTimecode: resumeTimecode
        )
    }

    public func locateRecordInChat(_ record: CinemaVideoRecord) {
        guard let message = messagesByKey[record.uniqueKey] else {
            let messageId = MessageId(peerId: PeerId(record.peerId), namespace: record.namespace, id: record.messageId)
            onLocateMessage?(messageId)
            return
        }
        onLocateMessage?(message.id)
    }

    public func beginCustomMatch(for series: CinemaSeries) {
        customMatchSeries = series
        customMatchQuery = CinemaPreferencesStore.shared.preferences.customQueryOverrides[series.seriesKey]
            ?? series.metadata?.title
            ?? series.scrapeQuery
    }

    public func commitCustomMatch() {
        guard let series = customMatchSeries else { return }
        let query = customMatchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        CinemaPreferencesStore.shared.setCustomQuery(query, for: series.seriesKey)
        customMatchSeries = nil
        ensureScraped(series: series, forceRefresh: true, customQueryOverride: query.isEmpty ? nil : query)
    }

    public func rescrapeSeries(_ series: CinemaSeries) {
        ensureScraped(series: series, forceRefresh: true)
    }

    public func requestScrapeIfNeeded(for series: CinemaSeries) {
        guard scrapingEnabled else { return }
        if metadataMap[series.seriesKey] != nil || scrapingKeys.contains(series.seriesKey) {
            return
        }
        if scrapingKeys.count >= 4 {
            return
        }
        ensureScraped(series: series, forceRefresh: false)
    }

    public func loadRemoteImageIfNeeded(urlString: String?) {
        guard let urlString, !urlString.isEmpty else { return }
        if remoteImages[urlString] != nil || loadingImageURLs.contains(urlString) {
            return
        }
        loadingImageURLs.insert(urlString)
        Task {
            let data = await CinemaMetadataScraper.shared.fetchImageData(urlString: urlString)
            self.loadingImageURLs.remove(urlString)
            if let data, let image = UIImage(data: data) {
                self.remoteImages[urlString] = image
            }
        }
    }

    public func loadThumbnailIfNeeded(for record: CinemaVideoRecord) {
        let key = record.uniqueKey
        if videoThumbnails[key] != nil || thumbnailDisposables[key] != nil {
            return
        }
        guard let message = messagesByKey[key], let file = Self.extractVideoFile(from: message) else {
            return
        }
        if let miniData = file.immediateThumbnailData,
           let decoded = decodeTinyThumbnail(data: miniData),
           let image = UIImage(data: decoded) {
            videoThumbnails[key] = image
        }
        guard let rep = file.previewRepresentations.max(by: { $0.dimensions.width < $1.dimensions.width }) else {
            return
        }
        let fileRef = FileMediaReference.message(message: MessageReference(message), media: file)
        let fetchDisposable = fetchedMediaResource(
            mediaBox: context.account.postbox.mediaBox,
            userLocation: .peer(peerId),
            userContentType: .video,
            reference: fileRef.resourceReference(rep.resource),
            statsCategory: .video
        ).start()
        let dataDisposable = (context.account.postbox.mediaBox.resourceData(rep.resource) |> deliverOnMainQueue).start(next: { [weak self] data in
            guard let self else { return }
            if data.complete,
               let bytes = try? Data(contentsOf: URL(fileURLWithPath: data.path)),
               let image = UIImage(data: bytes) {
                self.videoThumbnails[key] = image
                self.thumbnailDisposables[key]?.dispose()
                self.thumbnailDisposables.removeValue(forKey: key)
            }
        })
        thumbnailDisposables[key] = ActionDisposable {
            fetchDisposable.dispose()
            dataDisposable.dispose()
        }
    }

    // MARK: - Playback Coordination

    private func resolvedResumeTimecode(position: Double, duration: Double) -> Double? {
        guard position > 5 else { return nil }
        if duration > 30 && position >= duration - 15 {
            return nil
        }
        return position
    }

    private func launchPlayback(
        message: Message,
        recordKey: String,
        peerIdInt64: Int64,
        messageIdInt32: Int32,
        namespaceInt32: Int32,
        duration: Double,
        resumeTimecode: Double?
    ) {
        let msgId = message.id
        onPlayVideoMessage?(
            message,
            resumeTimecode,
            { [weak self] timestamp in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let resolvedPosition: Double
                    if let timestamp {
                        resolvedPosition = timestamp
                    } else if self.completedMessageIdsInSession.contains(msgId), duration > 1 {
                        resolvedPosition = duration
                    } else {
                        resolvedPosition = 0
                    }
                    self.updateRecordPlaybackPosition(key: recordKey, position: resolvedPosition)
                    CinemaPreferencesStore.shared.updateWatchProgress(
                        accountId: self.accountId,
                        channelPeerId: peerIdInt64,
                        messageId: messageIdInt32,
                        position: resolvedPosition,
                        duration: duration
                    )
                    self.rebuildCatalogs()
                    self.reloadHistoryFromStore()
                }
            },
            { [weak self] dismissCurrentPlayer in
                Task { @MainActor [weak self] in
                    self?.handlePlaybackCompleted(
                        messageId: msgId,
                        recordKey: recordKey,
                        peerIdInt64: peerIdInt64,
                        messageIdInt32: messageIdInt32,
                        duration: duration,
                        dismissCurrentPlayer: dismissCurrentPlayer
                    )
                }
            },
            { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleGalleryDismissed()
                }
            }
        )
    }

    private func handlePlaybackCompleted(
        messageId: MessageId,
        recordKey: String,
        peerIdInt64: Int64,
        messageIdInt32: Int32,
        duration: Double,
        dismissCurrentPlayer: @escaping () -> Void
    ) {
        completedMessageIdsInSession.insert(messageId)
        if duration > 1 {
            updateRecordPlaybackPosition(key: recordKey, position: duration)
            CinemaPreferencesStore.shared.updateWatchProgress(
                accountId: accountId,
                channelPeerId: peerIdInt64,
                messageId: messageIdInt32,
                position: duration,
                duration: duration
            )
            rebuildCatalogs()
            reloadHistoryFromStore()
        }

        // Ignore very short clips (< 15s) to prevent accidental skip loops on bumpers/GIF-like videos.
        guard autoPlayNextEpisode, duration >= 15 || duration == 0 else { return }
        if let lastId = lastAutoAdvanceMessageId,
           lastId == messageId,
           let lastDate = lastAutoAdvanceDate,
           Date().timeIntervalSince(lastDate) < 3.0 {
            return
        }
        guard let seriesKey = activePlaybackSeriesKey,
              let targetSeries = series(for: seriesKey) else {
            return
        }
        guard let currentIndex = targetSeries.episodes.firstIndex(where: { ep in
            ep.versions.contains { $0.record.messageId == messageId.id && $0.record.namespace == messageId.namespace }
        }) else {
            return
        }
        let nextIndex = currentIndex + 1
        guard nextIndex < targetSeries.episodes.count else { return }
        lastAutoAdvanceMessageId = messageId
        lastAutoAdvanceDate = Date()
        pendingAutoNextEpisode = (targetSeries.episodes[nextIndex], targetSeries)
        dismissCurrentPlayer()
    }

    private func handleGalleryDismissed() {
        refreshStoredPlaybackStates()
        reloadHistoryFromStore()
        if let pending = pendingAutoNextEpisode {
            pendingAutoNextEpisode = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.playEpisode(pending.episode, in: pending.series)
            }
        } else {
            currentlyPlayingRecordKey = nil
        }
    }

    private func updateRecordPlaybackPosition(key: String, position: Double?) {
        if let existing = recordsByKey[key], existing.playbackPosition != position {
            recordsByKey[key] = Self.copyRecord(existing, playbackPosition: position)
        }
        if let existing = searchRecordsByKey[key], existing.playbackPosition != position {
            searchRecordsByKey[key] = Self.copyRecord(existing, playbackPosition: position)
        }
    }

    private static func copyRecord(_ existing: CinemaVideoRecord, playbackPosition: Double?) -> CinemaVideoRecord {
        return CinemaVideoRecord(
            messageId: existing.messageId,
            namespace: existing.namespace,
            peerId: existing.peerId,
            date: existing.date,
            caption: existing.caption,
            fileName: existing.fileName,
            duration: existing.duration,
            fileSize: existing.fileSize,
            width: existing.width,
            height: existing.height,
            playbackPosition: playbackPosition,
            isCached: existing.isCached
        )
    }

    // MARK: - Telegram Data Loading

    private func reloadHistoryFromStore() {
        let prefs = CinemaPreferencesStore.shared.preferences
        searchHistory = prefs.searchHistory
        watchHistory = CinemaPreferencesStore.shared.watchHistory(accountId: accountId, peerId: peerId.toInt64())
    }

    private func loadPeerInfo() {
        peerDisposable.set((context.engine.data.subscribe(
            TelegramEngine.EngineData.Item.Peer.Peer(id: peerId),
            TelegramEngine.EngineData.Item.Peer.ParticipantCount(id: peerId)
        ) |> deliverOnMainQueue).start(next: { [weak self] peer, count in
            guard let self else { return }
            if let peer = peer?._asPeer() {
                if let channel = peer as? TelegramChannel {
                    self.channelTitle = channel.title
                } else if let group = peer as? TelegramGroup {
                    self.channelTitle = group.title
                } else {
                    self.channelTitle = peer.debugDisplayTitle
                }
            }
            if let count, count > 0 {
                self.channelSubtitle = "\(count) 订阅者"
            }
        }))
    }

    private func subscribeTheme() {
        themeDisposable.set((context.sharedContext.presentationData |> deliverOnMainQueue).start(next: { [weak self] data in
            self?.updateTheme(data.theme)
        }))
    }

    private func installObservers() {
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshOnAppear()
            }
        }
    }

    private func refreshStoredPlaybackStates() {
        let messageIds = messagesByKey.values.map(\.id)
        guard !messageIds.isEmpty else { return }
        let postbox = context.account.postbox
        _ = (postbox.transaction { transaction -> [MessageId: Double?] in
            var map: [MessageId: Double?] = [:]
            for id in messageIds {
                if let message = transaction.getMessage(id) {
                    map[id] = Self.extractPlaybackPosition(from: message)
                }
            }
            return map
        } |> deliverOnMainQueue).start(next: { [weak self] updates in
            guard let self else { return }
            var changed = false
            for (msgId, pos) in updates {
                let key = "\(msgId.peerId.toInt64()):\(msgId.namespace):\(msgId.id)"
                if let existing = self.recordsByKey[key],
                   let pos,
                   existing.playbackPosition != pos {
                    self.recordsByKey[key] = Self.copyRecord(existing, playbackPosition: pos)
                    changed = true
                }
                if let pos {
                    CinemaPreferencesStore.shared.updateWatchHistoryPosition(
                        accountId: self.accountId,
                        peerId: msgId.peerId.toInt64(),
                        namespace: msgId.namespace,
                        messageId: msgId.id,
                        position: pos
                    )
                }
            }
            if changed {
                self.rebuildCatalogs()
                self.reloadHistoryFromStore()
            }
        })
    }

    private func loadInitialPage() {
        fetchBrowsePage(state: nil, tag: activeBrowseTag)
    }

    private func fetchBrowsePage(state: SearchMessagesState?, tag: MessageTags) {
        let location: SearchMessagesLocation = .peer(
            peerId: peerId,
            fromId: nil,
            tags: tag,
            reactions: nil,
            threadId: nil,
            minDate: nil,
            maxDate: nil
        )
        browseDisposable.set((context.engine.messages.searchMessages(
            location: location,
            query: "",
            state: state,
            limit: 100
        ) |> deliverOnMainQueue).start(next: { [weak self] result, nextState in
            guard let self else { return }
            let videoMessages = result.messages.filter { Self.extractVideoFile(from: $0) != nil }
            if state == nil && videoMessages.isEmpty && tag == .video && !self.triedFileFallback {
                self.triedFileFallback = true
                self.activeBrowseTag = .file
                self.fetchBrowsePage(state: nil, tag: .file)
                return
            }
            self.browseState = nextState
            self.hasMore = !result.completed
            self.totalServerCount = max(Int(result.totalCount), self.recordsByKey.count)
            self.ingestMessages(videoMessages, intoSearchBucket: false)
            self.isLoadingInitial = false
            self.isLoadingMore = false
            self.rebuildCatalogs()
            self.scheduleBackgroundScraping()
        }))
    }

    private func serverSearchRecordsClear() {
        searchRecordsByKey.removeAll()
        serverSearchState = nil
        serverSearchHasMore = false
        isSearchingServer = false
    }

    private func runServerSearch(query: String, reset: Bool) {
        if reset {
            searchRecordsByKey.removeAll()
            serverSearchState = nil
            serverSearchHasMore = false
        }
        isSearchingServer = true
        let location: SearchMessagesLocation = .peer(
            peerId: peerId,
            fromId: nil,
            tags: nil,
            reactions: nil,
            threadId: nil,
            minDate: nil,
            maxDate: nil
        )
        searchDisposable.set((context.engine.messages.searchMessages(
            location: location,
            query: query,
            state: reset ? nil : serverSearchState,
            limit: 100
        ) |> deliverOnMainQueue).start(next: { [weak self] result, nextState in
            guard let self, self.activeSearchQuery == query else { return }
            let videoMessages = result.messages.filter { Self.extractVideoFile(from: $0) != nil }
            self.serverSearchState = nextState
            self.serverSearchHasMore = !result.completed
            self.isSearchingServer = false
            self.ingestMessages(videoMessages, intoSearchBucket: true)
            if !videoMessages.isEmpty {
                CinemaPreferencesStore.shared.addSearchHistory(query)
                self.reloadHistoryFromStore()
            }
            self.rebuildCatalogs()
            self.scheduleBackgroundScraping()
        }))
    }

    private func ingestMessages(_ messages: [Message], intoSearchBucket: Bool) {
        let mediaBox = context.account.postbox.mediaBox
        let historyByKey = Dictionary(uniqueKeysWithValues: watchHistory.map { ($0.recordUniqueKey, $0.position) })
        for message in messages {
            guard let file = Self.extractVideoFile(from: message) else { continue }
            let duration = Double(file.duration ?? 0)
            let width = Int(file.dimensions?.width ?? 0)
            let height = Int(file.dimensions?.height ?? 0)
            let isCached = mediaBox.completedResourcePath(file.resource) != nil
            let uniqueKey = "\(message.id.peerId.toInt64()):\(message.id.namespace):\(message.id.id)"
            let position = Self.extractPlaybackPosition(from: message) ?? historyByKey[uniqueKey]
            let record = CinemaVideoRecord(
                messageId: message.id.id,
                namespace: message.id.namespace,
                peerId: message.id.peerId.toInt64(),
                date: message.timestamp,
                caption: message.text,
                fileName: file.fileName,
                duration: duration,
                fileSize: file.size ?? 0,
                width: width,
                height: height,
                playbackPosition: position,
                isCached: isCached
            )
            messagesByKey[record.uniqueKey] = message
            if intoSearchBucket {
                searchRecordsByKey[record.uniqueKey] = record
            } else {
                recordsByKey[record.uniqueKey] = record
            }
        }
    }

    private func rebuildCatalogs() {
        let allRecords = Array(recordsByKey.values)
        catalog = CinemaCatalogBuilder.buildCatalog(
            from: allRecords,
            metadataMap: metadataMap,
            sortOrder: sortOrder,
            filter: filter
        )
        if isSearching {
            var combined = recordsByKey
            for (k, v) in searchRecordsByKey {
                combined[k] = v
            }
            searchCatalog = CinemaCatalogBuilder.buildSearchCatalog(
                from: Array(combined.values),
                query: activeSearchQuery,
                metadataMap: metadataMap
            )
        } else {
            searchCatalog = .empty
        }
    }

    private func scheduleBackgroundScraping() {
        guard scrapingEnabled else { return }
        let targetSeries = (isSearching ? searchCatalog.series : catalog.series)
            .filter { metadataMap[$0.seriesKey] == nil }
            .prefix(24)
        guard !targetSeries.isEmpty else { return }
        let list = Array(targetSeries)
        let overrides = CinemaPreferencesStore.shared.preferences.customQueryOverrides
        let tmdbKey = tmdbAPIKey
        let provider = metadataProvider

        scrapeQueueTask?.cancel()
        scrapeQueueTask = Task { [weak self] in
            var index = 0
            while index < list.count && !Task.isCancelled {
                let batch = Array(list[index..<min(index + 3, list.count)])
                index += batch.count
                await withTaskGroup(of: (String, CinemaMetadata?).self) { group in
                    for series in batch {
                        let custom = overrides[series.seriesKey]
                        group.addTask {
                            let meta = await CinemaMetadataScraper.shared.metadata(
                                for: series,
                                customQuery: custom,
                                tmdbAPIKey: tmdbKey,
                                provider: provider,
                                forceRefresh: false
                            )
                            return (series.seriesKey, meta)
                        }
                    }
                    for await (key, meta) in group {
                        guard !Task.isCancelled else { break }
                        if let meta {
                            await MainActor.run {
                                guard let self else { return }
                                if let matchedSeries = list.first(where: { $0.seriesKey == key }) {
                                    for sourceKey in matchedSeries.sourceSeriesKeys {
                                        self.metadataMap[sourceKey] = meta
                                    }
                                }
                                self.metadataMap[key] = meta
                                self.rebuildCatalogs()
                                self.loadRemoteImageIfNeeded(urlString: meta.posterURL)
                                self.loadRemoteImageIfNeeded(urlString: meta.backdropURL)
                            }
                        }
                    }
                }
            }
        }
    }

    private func ensureScraped(series: CinemaSeries, forceRefresh: Bool, customQueryOverride: String? = nil) {
        guard scrapingEnabled || forceRefresh else { return }
        let key = series.seriesKey
        scrapingKeys.insert(key)
        let query = customQueryOverride ?? CinemaPreferencesStore.shared.preferences.customQueryOverrides[key]
        let tmdbKey = tmdbAPIKey
        let provider = metadataProvider
        Task {
            let meta = await CinemaMetadataScraper.shared.metadata(
                for: series,
                customQuery: query,
                tmdbAPIKey: tmdbKey,
                provider: provider,
                forceRefresh: forceRefresh
            )
            self.scrapingKeys.remove(key)
            if let meta {
                for sourceKey in series.sourceSeriesKeys {
                    self.metadataMap[sourceKey] = meta
                }
                self.metadataMap[key] = meta
                self.rebuildCatalogs()
                self.loadRemoteImageIfNeeded(urlString: meta.posterURL)
                self.loadRemoteImageIfNeeded(urlString: meta.backdropURL)
            }
        }
    }

    nonisolated private static func extractVideoFile(from message: Message) -> TelegramMediaFile? {
        for media in message.media {
            if let file = media as? TelegramMediaFile {
                if file.isVideo && !file.isAnimated && !file.isInstantVideo {
                    return file
                }
                if file.mimeType.lowercased().hasPrefix("video/") && !file.isAnimated {
                    return file
                }
                if let name = file.fileName?.lowercased() {
                    let exts = [".mp4", ".mkv", ".mov", ".webm", ".avi", ".m4v", ".ts"]
                    if exts.contains(where: { name.hasSuffix($0) }) {
                        return file
                    }
                }
            }
        }
        return nil
    }

    nonisolated private static func extractPlaybackPosition(from message: Message) -> Double? {
        for attribute in message.attributes {
            if let derived = attribute as? DerivedDataMessageAttribute,
               let state = derived.data["mps"]?.get(MediaPlaybackStoredState.self) {
                return state.timestamp
            }
        }
        return nil
    }
}
