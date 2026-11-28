import SwiftUI
import UIKit
import Postbox
import RGCinemaCore

private struct CinemaPalette {
    let isDark: Bool
    let accent: Color
    let themeBackground: Color?
    let themeElevated: Color?

    var background: Color {
        if let themeBackground {
            return themeBackground
        }
        return isDark ? Color(red: 0.06, green: 0.065, blue: 0.085) : Color(red: 0.955, green: 0.96, blue: 0.975)
    }

    var elevatedSurface: Color {
        if let themeElevated {
            return themeElevated
        }
        return isDark ? Color(red: 0.11, green: 0.118, blue: 0.148) : .white
    }

    var cardSurface: Color {
        isDark ? Color(red: 0.13, green: 0.138, blue: 0.172) : .white
    }

    var subtleFill: Color {
        isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.055)
    }

    var border: Color {
        isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }

    var primaryText: Color {
        isDark ? .white : Color(red: 0.09, green: 0.10, blue: 0.13)
    }

    var secondaryText: Color {
        isDark ? Color.white.opacity(0.68) : Color.black.opacity(0.58)
    }

    var tertiaryText: Color {
        isDark ? Color.white.opacity(0.45) : Color.black.opacity(0.38)
    }
}

private enum CinemaDetailEpisodeViewMode: String {
    case list
    case grid
}

// MARK: - Library Root View

public struct CinemaLibraryRootView: View {
    @ObservedObject var viewModel: CinemaChannelViewModel
    @ObservedObject var safeArea: CinemaSafeAreaModel
    @FocusState private var searchFocused: Bool

    public init(viewModel: CinemaChannelViewModel, safeArea: CinemaSafeAreaModel) {
        self.viewModel = viewModel
        self.safeArea = safeArea
    }

    private var palette: CinemaPalette {
        CinemaPalette(
            isDark: viewModel.isDarkTheme,
            accent: viewModel.accentColor,
            themeBackground: viewModel.themeBackgroundColor,
            themeElevated: viewModel.themeElevatedColor
        )
    }

    public var body: some View {
        GeometryReader { geo in
            let width = max(320, geo.size.width)
            let topPad = max(safeArea.topInset, geo.safeAreaInsets.top)
            let bottomPad = max(safeArea.bottomInset, geo.safeAreaInsets.bottom)

            ZStack(alignment: .top) {
                palette.background.ignoresSafeArea()

                VStack(spacing: 0) {
                    CinemaMobileTopHeader(
                        viewModel: viewModel,
                        palette: palette,
                        topInset: topPad,
                        containerWidth: width,
                        searchFocused: $searchFocused
                    )

                    CinemaLibraryScrollContent(
                        viewModel: viewModel,
                        palette: palette,
                        containerWidth: width,
                        bottomInset: bottomPad,
                        onDismissKeyboard: { searchFocused = false }
                    )
                }
                .ignoresSafeArea(.container, edges: .all)
            }
        }
        .preferredColorScheme(viewModel.isDarkTheme ? .dark : .light)
        .sheet(isPresented: $viewModel.showHistorySheet) {
            CinemaHistorySheetView(viewModel: viewModel, palette: palette)
        }
        .sheet(isPresented: $viewModel.showSettingsSheet) {
            CinemaSettingsSheetView(viewModel: viewModel, palette: palette)
        }
        .sheet(item: $viewModel.customMatchSeries) { series in
            CinemaCustomMatchSheetView(viewModel: viewModel, series: series, palette: palette)
        }
    }
}

private struct CinemaMobileTopHeader: View {
    @ObservedObject var viewModel: CinemaChannelViewModel
    let palette: CinemaPalette
    let topInset: CGFloat
    let containerWidth: CGFloat
    var searchFocused: FocusState<Bool>.Binding

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button(action: {
                    searchFocused.wrappedValue = false
                    viewModel.onPopBack?()
                }) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(palette.primaryText)
                        .frame(width: 36, height: 36)
                        .background(palette.subtleFill)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.channelTitle.isEmpty ? "影院频道" : viewModel.channelTitle)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(palette.primaryText)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        if viewModel.isLoadingInitial && viewModel.catalog.totalVideos == 0 {
                            ProgressView()
                                .scaleEffect(0.65)
                            Text("正在扫描片单…")
                                .font(.system(size: 11.5))
                                .foregroundColor(palette.secondaryText)
                        } else {
                            let sCount = viewModel.catalog.series.count
                            let vCount = viewModel.catalog.totalVideos
                            let statsText = viewModel.totalServerCount > vCount
                                ? "\(sCount) 部 · \(vCount)/\(viewModel.totalServerCount) 视频"
                                : "\(sCount) 部 · \(vCount) 视频"
                            Text(statsText)
                                .font(.system(size: 11.5))
                                .foregroundColor(palette.secondaryText)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 7) {
                    Button(action: {
                        searchFocused.wrappedValue = false
                        viewModel.showHistorySheet = true
                    }) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(palette.primaryText)
                            .frame(width: 36, height: 36)
                            .background(palette.subtleFill)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("观看历史与搜索历史")

                    Menu {
                        Button(action: { viewModel.togglePosterAspect() }) {
                            Label(
                                viewModel.posterAspect == .poster ? "切换为横版封面" : "切换为竖版海报",
                                systemImage: viewModel.posterAspect == .poster ? "rectangle.split.2x2" : "rectangle.grid.2x2"
                            )
                        }

                        Menu("排序方式") {
                            ForEach(CinemaSortOrder.allCases, id: \.self) { order in
                                Button(action: { viewModel.updateSortOrder(order) }) {
                                    if viewModel.sortOrder == order {
                                        Label(CinemaTextHelper.sortTitle(order), systemImage: "checkmark")
                                    } else {
                                        Text(CinemaTextHelper.sortTitle(order))
                                    }
                                }
                            }
                        }

                        Button(action: { viewModel.refreshChannel() }) {
                            Label("刷新片单索引", systemImage: "arrow.clockwise")
                        }

                        Button(action: {
                            searchFocused.wrappedValue = false
                            viewModel.showSettingsSheet = true
                        }) {
                            Label("影院与刮削设置", systemImage: "slider.horizontal.3")
                        }

                        Divider()

                        Button(role: .destructive, action: { viewModel.onDisableCinemaMode?() }) {
                            Label("取消影院频道", systemImage: "xmark.circle")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(palette.primaryText)
                            .frame(width: 36, height: 36)
                            .background(palette.subtleFill)
                            .clipShape(Circle())
                    }

                    Button(action: {
                        searchFocused.wrappedValue = false
                        viewModel.onSwitchToChat?()
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "bubble.left")
                                .font(.system(size: 12, weight: .semibold))
                            Text("聊天")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundColor(palette.primaryText)
                        .padding(.horizontal, 11)
                        .frame(height: 36)
                        .background(palette.subtleFill)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .fixedSize()
            }
            .frame(height: 40)

            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundColor(palette.secondaryText)

                    TextField("搜索番名、字幕组、标签…", text: Binding(
                        get: { viewModel.searchText },
                        set: { viewModel.handleSearchTextChanged($0) }
                    ))
                    .focused(searchFocused)
                    .submitLabel(.search)
                    .font(.system(size: 14))
                    .foregroundColor(palette.primaryText)
                    .onSubmit {
                        viewModel.submitSearchNow()
                    }

                    if viewModel.isSearchingServer {
                        ProgressView()
                            .scaleEffect(0.75)
                    } else if !viewModel.searchText.isEmpty {
                        Button(action: { viewModel.clearSearch() }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundColor(palette.tertiaryText)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(palette.subtleFill)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                if searchFocused.wrappedValue || !viewModel.searchText.isEmpty {
                    Button("取消") {
                        searchFocused.wrappedValue = false
                        viewModel.clearSearch()
                    }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(palette.accent)
                    .transition(.opacity)
                }
            }

            if (searchFocused.wrappedValue || viewModel.isSearching) && !viewModel.searchHistory.isEmpty {
                CinemaSearchHistoryStrip(viewModel: viewModel, palette: palette)
            }

            if !viewModel.isSearching {
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(CinemaFilterKind.allCases, id: \.self) { kind in
                                let selected = viewModel.filter == kind
                                Button(action: { viewModel.updateFilter(kind) }) {
                                    Text(CinemaTextHelper.filterTitle(kind))
                                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                                        .foregroundColor(selected ? .white : palette.secondaryText)
                                        .padding(.horizontal, 13)
                                        .frame(height: 30)
                                        .background(selected ? palette.accent : palette.subtleFill)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Menu {
                        ForEach(CinemaSortOrder.allCases, id: \.self) { order in
                            Button(action: { viewModel.updateSortOrder(order) }) {
                                if viewModel.sortOrder == order {
                                    Label(CinemaTextHelper.sortTitle(order), systemImage: "checkmark")
                                } else {
                                    Text(CinemaTextHelper.sortTitle(order))
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 11, weight: .semibold))
                            Text(CinemaTextHelper.sortTitle(viewModel.sortOrder))
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundColor(palette.secondaryText)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(palette.subtleFill)
                        .clipShape(Capsule())
                    }
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, topInset + 6)
        .padding(.bottom, 10)
        .frame(width: containerWidth)
        .background(.ultraThinMaterial)
        .overlay(
            Rectangle()
                .fill(palette.border)
                .frame(height: 0.5),
            alignment: .bottom
        )
    }
}

private struct CinemaLibraryScrollContent: View {
    @ObservedObject var viewModel: CinemaChannelViewModel
    let palette: CinemaPalette
    let containerWidth: CGFloat
    let bottomInset: CGFloat
    let onDismissKeyboard: () -> Void

    private var horizontalPad: CGFloat {
        containerWidth >= 680 ? 20 : 14
    }

    private var gridColumns: [GridItem] {
        let available = max(240, containerWidth - horizontalPad * 2)
        if viewModel.posterAspect == .poster {
            let count: Int
            if containerWidth >= 680 {
                count = max(4, Int((available + 14) / 160))
            } else if containerWidth >= 355 {
                count = 3
            } else {
                count = 2
            }
            return Array(repeating: GridItem(.flexible(), spacing: 11, alignment: .top), count: count)
        } else {
            let count = containerWidth >= 680 ? max(3, Int((available + 14) / 240)) : 2
            return Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: count)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if viewModel.isSearching {
                    searchBody
                } else {
                    browseBody
                }
            }
            .padding(.horizontal, horizontalPad)
            .padding(.top, 14)
            .padding(.bottom, max(24, bottomInset + 16))
        }
        .refreshable {
            viewModel.refreshChannel()
        }
    }

    @ViewBuilder
    private var browseBody: some View {
        if !viewModel.watchHistory.isEmpty {
            recentHistoryShelf
        } else if !viewModel.catalog.continueWatching.isEmpty {
            continueWatchingShelf
        }

        if viewModel.isLoadingInitial && viewModel.catalog.series.isEmpty {
            loadingPlaceholder
        } else if viewModel.catalog.series.isEmpty {
            emptyPlaceholder
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if !viewModel.watchHistory.isEmpty || !viewModel.catalog.continueWatching.isEmpty {
                    Text("全部影片")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(palette.primaryText)
                }

                LazyVGrid(columns: gridColumns, spacing: 16) {
                    ForEach(Array(viewModel.catalog.series.enumerated()), id: \.element.id) { idx, series in
                        CinemaSeriesCard(
                            viewModel: viewModel,
                            series: series,
                            aspect: viewModel.posterAspect,
                            palette: palette
                        )
                        .onAppear {
                            if idx >= viewModel.catalog.series.count - 4 {
                                viewModel.loadMoreVideos()
                            }
                        }
                    }
                }
            }

            paginationFooter(
                hasMore: viewModel.hasMore,
                isLoading: viewModel.isLoadingMore,
                totalCount: viewModel.catalog.totalVideos,
                onLoadMore: { viewModel.loadMoreVideos() }
            )
        }
    }

    @ViewBuilder
    private var searchBody: some View {
        HStack(spacing: 8) {
            Text("搜索「\(viewModel.activeSearchQuery)」")
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(palette.primaryText)
                .lineLimit(1)
            if viewModel.isSearchingServer {
                ProgressView()
                    .scaleEffect(0.78)
            }
            Spacer()
            Text("\(viewModel.searchCatalog.series.count) 部 · \(viewModel.searchCatalog.totalVideos) 视频")
                .font(.system(size: 12))
                .foregroundColor(palette.secondaryText)
        }

        if viewModel.searchCatalog.series.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 36))
                    .foregroundColor(palette.tertiaryText)
                Text(viewModel.isSearchingServer ? "正在从频道检索视频…" : "没有找到匹配的视频")
                    .font(.system(size: 14.5))
                    .foregroundColor(palette.secondaryText)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 72)
        } else {
            LazyVGrid(columns: gridColumns, spacing: 16) {
                ForEach(viewModel.searchCatalog.series) { series in
                    CinemaSeriesCard(
                        viewModel: viewModel,
                        series: series,
                        aspect: viewModel.posterAspect,
                        palette: palette
                    )
                }
            }

            if viewModel.serverSearchHasMore {
                paginationFooter(
                    hasMore: true,
                    isLoading: viewModel.isSearchingServer,
                    totalCount: viewModel.searchCatalog.totalVideos,
                    onLoadMore: { viewModel.loadMoreSearchResults() }
                )
            }
        }
    }

    private var recentHistoryShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("继续观看")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(palette.primaryText)
                Spacer()
                Button(action: { viewModel.showHistorySheet = true }) {
                    HStack(spacing: 3) {
                        Text("历史 (\(viewModel.watchHistory.count))")
                            .font(.system(size: 13, weight: .medium))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(palette.accent)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(viewModel.watchHistory.prefix(12)) { entry in
                        CinemaWatchHistoryCard(viewModel: viewModel, entry: entry, palette: palette)
                    }
                }
            }
        }
    }

    private var continueWatchingShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("继续观看")
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(palette.primaryText)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(viewModel.catalog.continueWatching) { item in
                        CinemaContinueCard(viewModel: viewModel, item: item, palette: palette)
                    }
                }
            }
        }
    }

    private func paginationFooter(hasMore: Bool, isLoading: Bool, totalCount: Int, onLoadMore: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            if hasMore {
                Button(action: onLoadMore) {
                    HStack(spacing: 8) {
                        if isLoading {
                            ProgressView().scaleEffect(0.8)
                        } else {
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 14))
                        }
                        Text(isLoading ? "正在加载更多视频…" : "加载更早的视频")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .foregroundColor(palette.primaryText)
                    .padding(.horizontal, 18)
                    .frame(height: 38)
                    .background(palette.subtleFill)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isLoading)
            } else {
                Text("已加载全部 \(totalCount) 个视频")
                    .font(.system(size: 12))
                    .foregroundColor(palette.tertiaryText)
            }
            Spacer()
        }
        .padding(.vertical, 8)
    }

    private var loadingPlaceholder: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("正在扫描频道视频并聚合剧集…")
                .font(.system(size: 13.5))
                .foregroundColor(palette.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 90)
    }

    private var emptyPlaceholder: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack")
                .font(.system(size: 42))
                .foregroundColor(palette.tertiaryText)
            Text(viewModel.filter == .all ? "频道内暂未检测到视频" : "当前筛选条件下没有影片")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(palette.secondaryText)

            HStack(spacing: 12) {
                if viewModel.filter != .all {
                    Button(action: { viewModel.updateFilter(.all) }) {
                        Text("显示全部")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .frame(height: 36)
                            .background(palette.accent)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: { viewModel.refreshChannel() }) {
                        Text("重新扫描")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .frame(height: 36)
                            .background(palette.accent)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button(action: { viewModel.onSwitchToChat?() }) {
                        Text("切换到聊天")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundColor(palette.primaryText)
                            .padding(.horizontal, 16)
                            .frame(height: 36)
                            .background(palette.subtleFill)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }
}

// MARK: - Cards

private struct CinemaContinueCard: View {
    @ObservedObject var viewModel: CinemaChannelViewModel
    let item: CinemaContinueItem
    let palette: CinemaPalette

    var body: some View {
        Button(action: { viewModel.playEpisode(item.episode, in: item.series, version: item.version) }) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    CinemaArtworkImage(
                        remoteImage: item.series.metadata?.backdropURL.flatMap { viewModel.remoteImages[$0] }
                            ?? item.series.metadata?.posterURL.flatMap { viewModel.remoteImages[$0] },
                        fallbackThumb: viewModel.videoThumbnails[item.version.record.uniqueKey],
                        title: item.series.displayTitle,
                        palette: palette
                    )

                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.75)],
                        startPoint: .center,
                        endPoint: .bottom
                    )

                    VStack {
                        HStack {
                            Text(item.episode.episodeLabel)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.black.opacity(0.65))
                                .clipShape(Capsule())
                            Spacer()
                        }
                        Spacer()
                        HStack(alignment: .bottom) {
                            let remaining = max(0, item.version.record.duration - (item.version.record.playbackPosition ?? 0))
                            Text("剩余 \(CinemaFormatting.duration(remaining))")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundColor(.white.opacity(0.92))
                            Spacer()
                            Image(systemName: "play.fill")
                                .font(.system(size: 11))
                                .foregroundColor(.white)
                                .frame(width: 28, height: 28)
                                .background(palette.accent.opacity(0.92))
                                .clipShape(Circle())
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.25))
                                Capsule().fill(palette.accent)
                                    .frame(width: max(6, geo.size.width * item.version.record.watchProgress))
                            }
                        }
                        .frame(height: 3)
                    }
                    .padding(9)
                }
                .frame(width: 220, height: 124)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(palette.border, lineWidth: 0.8)
                )

                Text(item.series.displayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(palette.primaryText)
                    .lineLimit(1)
            }
            .frame(width: 220)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: { viewModel.playEpisode(item.episode, in: item.series, version: item.version) }) {
                Label("继续播放", systemImage: "play.fill")
            }
            Button(action: { viewModel.openSeries(item.series) }) {
                Label("查看作品详情", systemImage: "info.circle")
            }
            Button(action: { viewModel.locateRecordInChat(item.version.record) }) {
                Label("在聊天中定位", systemImage: "arrow.up.right.square")
            }
        }
        .onAppear {
            viewModel.loadThumbnailIfNeeded(for: item.version.record)
            viewModel.loadRemoteImageIfNeeded(urlString: item.series.metadata?.backdropURL)
        }
    }
}

private struct CinemaWatchHistoryCard: View {
    @ObservedObject var viewModel: CinemaChannelViewModel
    let entry: CinemaWatchHistoryEntry
    let palette: CinemaPalette

    var body: some View {
        Button(action: { viewModel.playHistoryEntry(entry) }) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    CinemaArtworkImage(
                        remoteImage: viewModel.metadataMap[entry.seriesKey]?.backdropURL.flatMap { viewModel.remoteImages[$0] }
                            ?? viewModel.metadataMap[entry.seriesKey]?.posterURL.flatMap { viewModel.remoteImages[$0] },
                        fallbackThumb: viewModel.videoThumbnails[entry.recordUniqueKey],
                        title: entry.seriesTitle,
                        palette: palette
                    )

                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.78)],
                        startPoint: .center,
                        endPoint: .bottom
                    )

                    VStack {
                        HStack {
                            Text(entry.episodeLabel)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.black.opacity(0.65))
                                .clipShape(Capsule())
                            Spacer()
                        }
                        Spacer()
                        HStack(alignment: .bottom) {
                            if entry.position > 5 {
                                Text(CinemaFormatting.duration(entry.position))
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.92))
                            } else if entry.duration > 0 {
                                Text(CinemaFormatting.duration(entry.duration))
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.85))
                            }
                            Spacer()
                            Image(systemName: "play.fill")
                                .font(.system(size: 11))
                                .foregroundColor(.white)
                                .frame(width: 28, height: 28)
                                .background(palette.accent.opacity(0.92))
                                .clipShape(Circle())
                        }
                        if entry.progress > 0.01 {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.white.opacity(0.25))
                                    Capsule().fill(palette.accent)
                                        .frame(width: max(6, geo.size.width * entry.progress))
                                }
                            }
                            .frame(height: 3)
                        }
                    }
                    .padding(9)
                }
                .frame(width: 220, height: 124)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(palette.border, lineWidth: 0.8)
                )

                Text(entry.seriesTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(palette.primaryText)
                    .lineLimit(1)
            }
            .frame(width: 220)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: { viewModel.playHistoryEntry(entry) }) {
                Label("继续播放", systemImage: "play.fill")
            }
            if let s = viewModel.series(for: entry.seriesKey) {
                Button(action: { viewModel.openSeries(s) }) {
                    Label("查看作品详情", systemImage: "info.circle")
                }
            }
            Button(action: { viewModel.locateHistoryEntryInChat(entry) }) {
                Label("在聊天中定位", systemImage: "arrow.up.right.square")
            }
            Divider()
            Button(role: .destructive, action: { viewModel.removeWatchHistoryEntry(entry) }) {
                Label("从继续观看移除", systemImage: "trash")
            }
        }
    }
}

private struct CinemaSeriesCard: View {
    @ObservedObject var viewModel: CinemaChannelViewModel
    let series: CinemaSeries
    let aspect: CinemaPosterAspect
    let palette: CinemaPalette

    private var aspectRatio: CGFloat {
        aspect == .poster ? (2.0 / 3.0) : (16.0 / 10.0)
    }

    private var preferredRemoteURL: String? {
        if aspect == .poster {
            return series.metadata?.posterURL ?? series.metadata?.backdropURL
        }
        return series.metadata?.backdropURL ?? series.metadata?.posterURL
    }

    var body: some View {
        Button(action: { viewModel.openSeries(series) }) {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(aspectRatio, contentMode: .fit)
                    .overlay(
                        CinemaArtworkImage(
                            remoteImage: preferredRemoteURL.flatMap { viewModel.remoteImages[$0] },
                            fallbackThumb: viewModel.videoThumbnails[series.representativeRecord.uniqueKey],
                            title: series.displayTitle,
                            palette: palette
                        )
                    )
                    .overlay(
                        LinearGradient(
                            colors: [.clear, .clear, Color.black.opacity(0.45)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        VStack {
                            HStack(spacing: 4) {
                                if let res = series.bestResolution {
                                    Text(res)
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(Color.black.opacity(0.65))
                                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                }
                                Spacer()
                                Text(series.episodeCountBadge)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.black.opacity(0.68))
                                    .clipShape(Capsule())
                            }
                            Spacer()
                            HStack {
                                if let rating = series.metadata?.rating {
                                    HStack(spacing: 2.5) {
                                        Image(systemName: "star.fill")
                                            .font(.system(size: 8.5))
                                            .foregroundColor(Color(red: 1.0, green: 0.78, blue: 0.25))
                                        Text(String(format: "%.1f", rating))
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundColor(.white)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(Color.black.opacity(0.68))
                                    .clipShape(Capsule())
                                }
                                Spacer()
                            }
                        }
                        .padding(6)
                    )
                    .overlay(
                        GeometryReader { geo in
                            if series.watchProgress > 0.02 {
                                VStack {
                                    Spacer()
                                    ZStack(alignment: .leading) {
                                        Rectangle().fill(Color.white.opacity(0.22))
                                        Rectangle().fill(palette.accent)
                                            .frame(width: max(4, geo.size.width * series.watchProgress))
                                    }
                                    .frame(height: 3)
                                }
                            }
                        }
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(palette.border, lineWidth: 0.7)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(series.displayTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(palette.primaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if !cardSubtitle.isEmpty {
                        Text(cardSubtitle)
                            .font(.system(size: 11))
                            .foregroundColor(palette.secondaryText)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: { viewModel.playSeries(series) }) {
                Label("立即播放", systemImage: "play.fill")
            }
            Button(action: { viewModel.openSeries(series) }) {
                Label("查看剧集详情", systemImage: "info.circle")
            }
            Divider()
            Button(action: { viewModel.rescrapeSeries(series) }) {
                Label("重新刮削元数据", systemImage: "arrow.clockwise")
            }
            Button(action: { viewModel.beginCustomMatch(for: series) }) {
                Label("手动指定名称匹配…", systemImage: "wand.and.stars")
            }
            Divider()
            Button(action: { viewModel.locateRecordInChat(series.representativeRecord) }) {
                Label("在聊天中定位最新消息", systemImage: "arrow.up.right.square")
            }
        }
        .onAppear {
            viewModel.loadThumbnailIfNeeded(for: series.representativeRecord)
            viewModel.loadRemoteImageIfNeeded(urlString: preferredRemoteURL)
            viewModel.requestScrapeIfNeeded(for: series)
        }
    }

    private var cardSubtitle: String {
        var parts: [String] = []
        if let badge = series.seasonBadgeText {
            parts.append(badge)
        }
        if let year = series.year {
            parts.append("\(year)")
        } else if let airDate = series.metadata?.airDate, airDate.count >= 4 {
            parts.append(String(airDate.prefix(4)))
        }
        if parts.isEmpty, let group = series.episodes.first?.primaryVersion.parsed.releaseGroup {
            parts.append(group)
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Detail Screen (Pushed Navigation)

public struct CinemaSeriesDetailScreen: View {
    @ObservedObject var viewModel: CinemaChannelViewModel
    let initialSeries: CinemaSeries
    @ObservedObject var safeArea: CinemaSafeAreaModel
    let onBack: () -> Void
    let onLocateAndPop: (MessageId) -> Void

    @State private var activeSeriesKey: String
    @State private var expandedSummary = false
    @State private var reverseOrder = false
    @State private var selectedReleaseGroup: String?
    @State private var episodeViewMode: CinemaDetailEpisodeViewMode = .list

    public init(
        viewModel: CinemaChannelViewModel,
        initialSeries: CinemaSeries,
        safeArea: CinemaSafeAreaModel,
        onBack: @escaping () -> Void,
        onLocateAndPop: @escaping (MessageId) -> Void
    ) {
        self.viewModel = viewModel
        self.initialSeries = initialSeries
        self.safeArea = safeArea
        self.onBack = onBack
        self.onLocateAndPop = onLocateAndPop
        _activeSeriesKey = State(initialValue: initialSeries.seriesKey)
    }

    private var palette: CinemaPalette {
        CinemaPalette(
            isDark: viewModel.isDarkTheme,
            accent: viewModel.accentColor,
            themeBackground: viewModel.themeBackgroundColor,
            themeElevated: viewModel.themeElevatedColor
        )
    }

    private var series: CinemaSeries {
        viewModel.series(for: activeSeriesKey) ?? initialSeries
    }

    private var availableReleaseGroups: [String] {
        var groups: [String] = []
        for ep in series.episodes {
            for v in ep.versions {
                if let g = v.parsed.releaseGroup, !g.isEmpty, !groups.contains(g) {
                    groups.append(g)
                }
            }
        }
        return groups
    }

    private var displayedEpisodes: [CinemaEpisode] {
        let filtered: [CinemaEpisode]
        if let group = selectedReleaseGroup {
            filtered = series.episodes.compactMap { ep in
                let matching = ep.versions.filter { $0.parsed.releaseGroup == group }
                guard !matching.isEmpty else { return nil }
                return CinemaEpisode(
                    id: ep.id,
                    seriesKey: ep.seriesKey,
                    season: ep.season,
                    episodeNumber: ep.episodeNumber,
                    episodeLabel: ep.episodeLabel,
                    isSpecial: ep.isSpecial,
                    versions: matching,
                    scrapedInfo: ep.scrapedInfo
                )
            }
        } else {
            filtered = series.episodes
        }
        return reverseOrder ? filtered.reversed() : filtered
    }

    public var body: some View {
        GeometryReader { geo in
            let width = max(320, geo.size.width)
            let topPad = max(safeArea.topInset, geo.safeAreaInsets.top)
            let bottomPad = max(safeArea.bottomInset, geo.safeAreaInsets.bottom)

            ZStack(alignment: .top) {
                palette.background.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        detailHeroHeader(width: width, topInset: topPad)

                        VStack(alignment: .leading, spacing: 18) {
                            primaryActionRow

                            if let summary = series.metadata?.summary, !summary.isEmpty {
                                summaryCard(summary)
                            }

                            let seasons = viewModel.relatedSeasons(for: series)
                            if !seasons.isEmpty {
                                seasonSwitcher(seasons)
                            }

                            episodesSection(width: width)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, max(28, bottomPad + 20))
                    }
                    .frame(width: width, alignment: .topLeading)
                }
                .ignoresSafeArea(.container, edges: .all)

                floatingNavBar(topInset: topPad, width: width)
            }
        }
        .preferredColorScheme(viewModel.isDarkTheme ? .dark : .light)
        .sheet(item: $viewModel.customMatchSeries) { s in
            CinemaCustomMatchSheetView(viewModel: viewModel, series: s, palette: palette)
        }
        .onAppear {
            viewModel.loadThumbnailIfNeeded(for: series.representativeRecord)
            viewModel.loadRemoteImageIfNeeded(urlString: series.metadata?.posterURL)
            viewModel.loadRemoteImageIfNeeded(urlString: series.metadata?.backdropURL)
            viewModel.ensureScrapedIfNeeded(for: series)
        }
    }

    private func floatingNavBar(topInset: CGFloat, width: CGFloat) -> some View {
        HStack {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.black.opacity(0.42))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)

            Spacer()

            Menu {
                Button(action: { viewModel.rescrapeSeries(series) }) {
                    Label("重新刮削元数据", systemImage: "arrow.clockwise")
                }
                Button(action: { viewModel.beginCustomMatch(for: series) }) {
                    Label("手动指定名称匹配…", systemImage: "wand.and.stars")
                }
                if let next = series.nextPlayableEpisode {
                    let rec = next.bestPlaybackVersion.record
                    Button(action: {
                        let msgId = MessageId(peerId: PeerId(rec.peerId), namespace: rec.namespace, id: rec.messageId)
                        onLocateAndPop(msgId)
                    }) {
                        Label("在聊天中定位此剧集", systemImage: "arrow.up.right.square")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.black.opacity(0.42))
                    .clipShape(Circle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, max(12, topInset + 6))
        .frame(width: width)
    }

    private func detailHeroHeader(width: CGFloat, topInset: CGFloat) -> some View {
        let backdrop = (series.metadata?.backdropURL ?? series.metadata?.posterURL).flatMap { viewModel.remoteImages[$0] }
            ?? viewModel.videoThumbnails[series.representativeRecord.uniqueKey]
        let poster = series.metadata?.posterURL.flatMap { viewModel.remoteImages[$0] }

        return ZStack(alignment: .bottomLeading) {
            ZStack {
                if let backdrop {
                    Image(uiImage: backdrop)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: width, height: 280 + topInset)
                        .blur(radius: 18)
                        .scaleEffect(1.14)
                        .clipped()
                } else {
                    LinearGradient(
                        colors: [palette.accent.opacity(0.45), palette.background],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(width: width, height: 280 + topInset)
                }

                LinearGradient(
                    colors: [
                        Color.black.opacity(0.48),
                        palette.background.opacity(0.55),
                        palette.background.opacity(0.92),
                        palette.background
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(width: width, height: 280 + topInset)
            }

            HStack(alignment: .bottom, spacing: 14) {
                CinemaArtworkImage(
                    remoteImage: poster,
                    fallbackThumb: viewModel.videoThumbnails[series.representativeRecord.uniqueKey],
                    title: series.displayTitle,
                    palette: palette
                )
                .frame(width: 96, height: 142)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.45), radius: 14, y: 6)

                VStack(alignment: .leading, spacing: 7) {
                    Text(series.displayTitle)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(palette.primaryText)
                        .lineLimit(2)

                    if let orig = series.displayOriginalTitle, !orig.isEmpty {
                        Text(orig)
                            .font(.system(size: 12))
                            .foregroundColor(palette.secondaryText)
                            .lineLimit(1)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            if let rating = series.metadata?.rating {
                                HStack(spacing: 3) {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 10))
                                        .foregroundColor(Color(red: 1.0, green: 0.78, blue: 0.25))
                                    Text(String(format: "%.1f", rating))
                                        .font(.system(size: 11.5, weight: .bold))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(palette.subtleFill)
                                .clipShape(Capsule())
                            }
                            if let badge = series.seasonBadgeText {
                                infoPill(badge)
                            }
                            if let air = series.metadata?.airDate, !air.isEmpty {
                                infoPill(String(air.prefix(10)))
                            } else if let year = series.year {
                                infoPill("\(year)")
                            }
                            if let res = series.bestResolution {
                                infoPill(res)
                            }
                            if let meta = series.metadata {
                                infoPill(meta.source == .tmdb ? "TMDB" : (meta.source == .combined ? "Bangumi+TMDB" : "Bangumi"))
                            }
                        }
                    }

                    let tags = (series.metadata?.tags ?? []).isEmpty ? Array(series.tags.prefix(4)) : series.metadata!.tags
                    if !tags.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(tags.prefix(5), id: \.self) { tag in
                                    Text(tag)
                                        .font(.system(size: 10.5))
                                        .foregroundColor(palette.secondaryText)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
                                        .background(palette.subtleFill)
                                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                            }
                        }
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
        .frame(width: width, height: 280 + topInset)
    }

    private var primaryActionRow: some View {
        HStack(spacing: 10) {
            Button(action: { viewModel.playSeries(series) }) {
                HStack(spacing: 8) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                    Text(primaryPlayTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(palette.accent)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            Button(action: {
                let targetRecord = series.nextPlayableEpisode?.bestPlaybackVersion.record ?? series.representativeRecord
                let msgId = MessageId(peerId: PeerId(targetRecord.peerId), namespace: targetRecord.namespace, id: targetRecord.messageId)
                onLocateAndPop(msgId)
            }) {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(palette.primaryText)
                    .frame(width: 48, height: 48)
                    .background(palette.cardSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(palette.border, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("在聊天记录中定位")
        }
    }

    private func summaryCard(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(summary)
                .font(.system(size: 13))
                .foregroundColor(palette.secondaryText)
                .lineLimit(expandedSummary ? nil : 3)
            Text(expandedSummary ? "收起简介" : "展开全部")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(palette.accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(palette.cardSurface)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(palette.border, lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.2)) {
                expandedSummary.toggle()
            }
        }
    }

    private func seasonSwitcher(_ seasons: [CinemaSeries]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("相关季数")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(palette.secondaryText)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(seasons) { item in
                        let isCurrent = item.seriesKey == series.seriesKey
                        Button(action: {
                            activeSeriesKey = item.seriesKey
                            selectedReleaseGroup = nil
                            viewModel.ensureScrapedIfNeeded(for: item)
                            viewModel.loadRemoteImageIfNeeded(urlString: item.metadata?.posterURL)
                            viewModel.loadRemoteImageIfNeeded(urlString: item.metadata?.backdropURL)
                        }) {
                            Text(item.seasonBadgeText ?? (item.metadata?.airDate.map { String($0.prefix(4)) + " 正篇" } ?? "正篇"))
                                .font(.system(size: 13, weight: isCurrent ? .semibold : .medium))
                                .foregroundColor(isCurrent ? .white : palette.secondaryText)
                                .padding(.horizontal, 14)
                                .frame(height: 34)
                                .background(isCurrent ? palette.accent : palette.subtleFill)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func episodesSection(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(series.isSeries ? "选集 (\(displayedEpisodes.count))" : "影片文件")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(palette.primaryText)

                if viewModel.scrapingKeys.contains(series.seriesKey) {
                    ProgressView().scaleEffect(0.75)
                }

                Spacer()

                if series.episodes.count > 1 {
                    Button(action: { reverseOrder.toggle() }) {
                        HStack(spacing: 4) {
                            Image(systemName: reverseOrder ? "arrow.down" : "arrow.up")
                                .font(.system(size: 11, weight: .semibold))
                            Text(reverseOrder ? "倒序" : "正序")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundColor(palette.secondaryText)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(palette.subtleFill)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        episodeViewMode = episodeViewMode == .list ? .grid : .list
                    }) {
                        Image(systemName: episodeViewMode == .list ? "square.grid.3x3" : "list.bullet")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(palette.primaryText)
                            .frame(width: 32, height: 30)
                            .background(palette.subtleFill)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            let groups = availableReleaseGroups
            if groups.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        Button(action: { selectedReleaseGroup = nil }) {
                            Text("全部字幕组")
                                .font(.system(size: 12, weight: selectedReleaseGroup == nil ? .semibold : .regular))
                                .foregroundColor(selectedReleaseGroup == nil ? .white : palette.secondaryText)
                                .padding(.horizontal, 11)
                                .frame(height: 28)
                                .background(selectedReleaseGroup == nil ? palette.accent : palette.subtleFill)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        ForEach(groups, id: \.self) { group in
                            let isSel = selectedReleaseGroup == group
                            Button(action: { selectedReleaseGroup = isSel ? nil : group }) {
                                Text(group)
                                    .font(.system(size: 12, weight: isSel ? .semibold : .regular))
                                    .foregroundColor(isSel ? .white : palette.secondaryText)
                                    .padding(.horizontal, 11)
                                    .frame(height: 28)
                                    .background(isSel ? palette.accent : palette.subtleFill)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if episodeViewMode == .grid && series.episodes.count > 1 {
                let colCount = width >= 680 ? 8 : (width >= 380 ? 5 : 4)
                let cols = Array(repeating: GridItem(.flexible(), spacing: 8), count: colCount)
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(displayedEpisodes) { episode in
                        CinemaEpisodeGridTile(
                            viewModel: viewModel,
                            series: series,
                            episode: episode,
                            palette: palette,
                            onLocateInChat: onLocateAndPop
                        )
                    }
                }
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(displayedEpisodes) { episode in
                        CinemaMobileEpisodeRow(
                            viewModel: viewModel,
                            series: series,
                            episode: episode,
                            palette: palette,
                            onLocateInChat: onLocateAndPop
                        )
                    }
                }
            }
        }
    }

    private func infoPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(palette.primaryText.opacity(0.92))
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(palette.subtleFill)
            .clipShape(Capsule())
    }

    private var primaryPlayTitle: String {
        guard let next = series.nextPlayableEpisode else { return "立即播放" }
        if next.isInProgress, let pos = next.bestPlaybackVersion.record.playbackPosition {
            return "继续播放 \(next.episodeLabel) · \(CinemaFormatting.duration(pos))"
        }
        return series.isSeries ? "播放 \(next.episodeLabel)" : "立即播放"
    }
}

private struct CinemaEpisodeGridTile: View {
    @ObservedObject var viewModel: CinemaChannelViewModel
    let series: CinemaSeries
    let episode: CinemaEpisode
    let palette: CinemaPalette
    let onLocateInChat: (MessageId) -> Void

    private var primary: CinemaEpisodeVersion {
        episode.bestPlaybackVersion
    }

    private var tileTitle: String {
        if let num = episode.episodeNumber {
            let formatted = CinemaFormatting.episodeNumber(num)
            return episode.isSpecial ? "SP\(formatted)" : formatted
        }
        return episode.isSpecial ? "SP" : "正片"
    }

    private var isActive: Bool {
        viewModel.currentlyPlayingRecordKey == primary.record.uniqueKey || episode.isInProgress
    }

    var body: some View {
        Button(action: { viewModel.playEpisode(episode, in: series, version: primary) }) {
            ZStack {
                VStack(spacing: 2) {
                    Text(tileTitle)
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundColor(isActive ? palette.accent : (episode.isWatched ? palette.tertiaryText : palette.primaryText))
                        .lineLimit(1)
                    if episode.versions.count > 1 {
                        Text("\(episode.versions.count)版")
                            .font(.system(size: 9))
                            .foregroundColor(palette.tertiaryText)
                    }
                }

                if episode.watchProgress > 0.01 {
                    GeometryReader { geo in
                        VStack {
                            Spacer()
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.clear)
                                Rectangle().fill(palette.accent)
                                    .frame(width: max(4, geo.size.width * episode.watchProgress))
                            }
                            .frame(height: 3)
                        }
                    }
                }
            }
            .frame(height: 48)
            .frame(maxWidth: .infinity)
            .background(isActive ? palette.accent.opacity(0.16) : palette.cardSurface)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isActive ? palette.accent.opacity(0.65) : palette.border, lineWidth: isActive ? 1.2 : 0.8)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            ForEach(episode.versions) { version in
                Button(action: { viewModel.playEpisode(episode, in: series, version: version) }) {
                    Label("播放：\(version.displayBadge)", systemImage: "play.fill")
                }
            }
            Divider()
            Button(action: {
                let rec = primary.record
                onLocateInChat(MessageId(peerId: PeerId(rec.peerId), namespace: rec.namespace, id: rec.messageId))
            }) {
                Label("在聊天记录中定位", systemImage: "arrow.up.right.square")
            }
        }
    }
}

private struct CinemaMobileEpisodeRow: View {
    @ObservedObject var viewModel: CinemaChannelViewModel
    let series: CinemaSeries
    let episode: CinemaEpisode
    let palette: CinemaPalette
    let onLocateInChat: (MessageId) -> Void

    private var primary: CinemaEpisodeVersion {
        episode.bestPlaybackVersion
    }

    var body: some View {
        HStack(spacing: 11) {
            ZStack(alignment: .bottomTrailing) {
                CinemaArtworkImage(
                    remoteImage: nil,
                    fallbackThumb: viewModel.videoThumbnails[primary.record.uniqueKey],
                    title: episode.episodeLabel,
                    palette: palette
                )

                Color.black.opacity(0.18)

                Image(systemName: "play.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.92))
                    .frame(width: 28, height: 28)
                    .background(Color.black.opacity(0.45))
                    .clipShape(Circle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if primary.record.duration > 0 {
                    Text(CinemaFormatting.duration(primary.record.duration))
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.black.opacity(0.75))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .padding(5)
                }

                if episode.watchProgress > 0.01 {
                    GeometryReader { geo in
                        VStack {
                            Spacer()
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.white.opacity(0.22))
                                Rectangle().fill(palette.accent)
                                    .frame(width: geo.size.width * episode.watchProgress)
                            }
                            .frame(height: 3)
                        }
                    }
                }
            }
            .frame(width: 114, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(palette.border, lineWidth: 0.7))

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(episode.episodeLabel)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(palette.primaryText)
                        .fixedSize()

                    if let epTitle = episode.scrapedInfo?.title, !epTitle.isEmpty {
                        Text(epTitle)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundColor(palette.primaryText.opacity(0.88))
                            .lineLimit(1)
                    }

                    if episode.isWatched {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(palette.accent)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        if let group = primary.parsed.releaseGroup {
                            chip(group, accent: true)
                        }
                        if let res = primary.resolution {
                            chip(res, accent: false)
                        }
                        if primary.record.fileSize > 0 {
                            Text(CinemaFormatting.fileSize(primary.record.fileSize))
                                .font(.system(size: 11))
                                .foregroundColor(palette.secondaryText)
                        }
                        if primary.record.isCached {
                            chip("已缓存", accent: true)
                        }
                    }
                }

                if !primary.record.caption.isEmpty {
                    Text(primary.record.caption.replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 11))
                        .foregroundColor(palette.tertiaryText)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if episode.versions.count > 1 {
                Menu {
                    ForEach(episode.versions) { version in
                        Button(action: { viewModel.playEpisode(episode, in: series, version: version) }) {
                            Text("\(version.displayBadge) (\(CinemaFormatting.fileSize(version.record.fileSize)))")
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("\(episode.versions.count)版")
                            .font(.system(size: 11, weight: .semibold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9))
                    }
                    .foregroundColor(palette.primaryText)
                    .padding(.horizontal, 9)
                    .frame(height: 30)
                    .background(palette.subtleFill)
                    .clipShape(Capsule())
                }
                .fixedSize()
            }
        }
        .padding(10)
        .background(palette.cardSurface)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(palette.border, lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.playEpisode(episode, in: series, version: primary)
        }
        .contextMenu {
            ForEach(episode.versions) { version in
                Button(action: { viewModel.playEpisode(episode, in: series, version: version) }) {
                    Label("播放：\(version.displayBadge)", systemImage: "play.fill")
                }
            }
            Divider()
            Button(action: {
                let rec = primary.record
                onLocateInChat(MessageId(peerId: PeerId(rec.peerId), namespace: rec.namespace, id: rec.messageId))
            }) {
                Label("在聊天记录中定位原消息", systemImage: "arrow.up.right.square")
            }
        }
        .onAppear {
            viewModel.loadThumbnailIfNeeded(for: primary.record)
        }
    }

    private func chip(_ text: String, accent: Bool) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(accent ? palette.accent : palette.secondaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(accent ? palette.accent.opacity(0.14) : palette.subtleFill)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

// MARK: - Search History Strip

private struct CinemaSearchHistoryStrip: View {
    @ObservedObject var viewModel: CinemaChannelViewModel
    let palette: CinemaPalette

    var body: some View {
        HStack(spacing: 7) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(viewModel.searchHistory, id: \.self) { query in
                        HStack(spacing: 4) {
                            Button(action: { viewModel.applySearchHistory(query) }) {
                                Text(query)
                                    .font(.system(size: 12))
                                    .foregroundColor(palette.primaryText)
                            }
                            .buttonStyle(.plain)

                            Button(action: { viewModel.removeSearchHistory(query) }) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(palette.tertiaryText)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(palette.subtleFill)
                        .clipShape(Capsule())
                    }
                }
            }

            Button("清空") {
                viewModel.clearSearchHistory()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5))
            .foregroundColor(palette.tertiaryText)
        }
    }
}

// MARK: - History Sheet

private struct CinemaHistorySheetView: View {
    @ObservedObject var viewModel: CinemaChannelViewModel
    let palette: CinemaPalette
    @State private var tabIndex = 0

    private static let timeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    var body: some View {
        NavigationView {
            ZStack {
                palette.background.ignoresSafeArea()

                VStack(spacing: 0) {
                    Picker("", selection: $tabIndex) {
                        Text("观看历史 (\(viewModel.watchHistory.count))").tag(0)
                        Text("搜索历史 (\(viewModel.searchHistory.count))").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)

                    if tabIndex == 0 {
                        watchHistoryList
                    } else {
                        searchHistoryList
                    }
                }
            }
            .navigationTitle("播放与搜索历史")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("完成") {
                        viewModel.showHistorySheet = false
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if tabIndex == 0 && !viewModel.watchHistory.isEmpty {
                        Button("清空", role: .destructive) {
                            viewModel.clearWatchHistory()
                        }
                    } else if tabIndex == 1 && !viewModel.searchHistory.isEmpty {
                        Button("清空", role: .destructive) {
                            viewModel.clearSearchHistory()
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(viewModel.isDarkTheme ? .dark : .light)
    }

    @ViewBuilder
    private var watchHistoryList: some View {
        if viewModel.watchHistory.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 38))
                    .foregroundColor(palette.tertiaryText)
                Text("还没有观看记录")
                    .font(.system(size: 14.5))
                    .foregroundColor(palette.secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(viewModel.watchHistory) { entry in
                        HStack(spacing: 11) {
                            ZStack(alignment: .bottomLeading) {
                                CinemaArtworkImage(
                                    remoteImage: viewModel.metadataMap[entry.seriesKey]?.backdropURL.flatMap { viewModel.remoteImages[$0] }
                                        ?? viewModel.metadataMap[entry.seriesKey]?.posterURL.flatMap { viewModel.remoteImages[$0] },
                                    fallbackThumb: viewModel.videoThumbnails[entry.recordUniqueKey],
                                    title: entry.seriesTitle,
                                    palette: palette
                                )
                                if entry.progress > 0.01 {
                                    GeometryReader { geo in
                                        VStack {
                                            Spacer()
                                            ZStack(alignment: .leading) {
                                                Rectangle().fill(Color.white.opacity(0.25))
                                                Rectangle().fill(palette.accent)
                                                    .frame(width: geo.size.width * entry.progress)
                                            }
                                            .frame(height: 3)
                                        }
                                    }
                                }
                            }
                            .frame(width: 108, height: 62)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.seriesTitle)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(palette.primaryText)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(entry.episodeLabel)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundColor(palette.accent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(palette.accent.opacity(0.14))
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                    if entry.position > 5 {
                                        Text(CinemaFormatting.duration(entry.position))
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(palette.secondaryText)
                                    }
                                }
                                Text(Self.timeFormatter.localizedString(for: entry.watchedAt, relativeTo: Date()))
                                    .font(.system(size: 11))
                                    .foregroundColor(palette.tertiaryText)
                            }
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                            Button(action: { viewModel.locateHistoryEntryInChat(entry) }) {
                                Image(systemName: "arrow.up.right.square")
                                    .font(.system(size: 16))
                                    .foregroundColor(palette.secondaryText)
                                    .frame(width: 34, height: 34)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .background(palette.cardSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(palette.border, lineWidth: 0.8)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            viewModel.playHistoryEntry(entry)
                        }
                        .contextMenu {
                            Button(action: { viewModel.playHistoryEntry(entry) }) {
                                Label("继续播放", systemImage: "play.fill")
                            }
                            Button(action: { viewModel.locateHistoryEntryInChat(entry) }) {
                                Label("在聊天中定位", systemImage: "arrow.up.right.square")
                            }
                            Divider()
                            Button(role: .destructive, action: { viewModel.removeWatchHistoryEntry(entry) }) {
                                Label("删除此条记录", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
    }

    @ViewBuilder
    private var searchHistoryList: some View {
        if viewModel.searchHistory.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 36))
                    .foregroundColor(palette.tertiaryText)
                Text("还没有搜索记录")
                    .font(.system(size: 14.5))
                    .foregroundColor(palette.secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(viewModel.searchHistory, id: \.self) { query in
                        HStack {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 13))
                                .foregroundColor(palette.tertiaryText)
                            Text(query)
                                .font(.system(size: 14))
                                .foregroundColor(palette.primaryText)
                            Spacer()
                            Button(action: { viewModel.removeSearchHistory(query) }) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 12))
                                    .foregroundColor(palette.tertiaryText)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(palette.cardSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            viewModel.applySearchHistory(query)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
    }
}

// MARK: - Settings Sheet

private struct CinemaSettingsSheetView: View {
    @ObservedObject var viewModel: CinemaChannelViewModel
    let palette: CinemaPalette

    var body: some View {
        NavigationView {
            ZStack {
                palette.background.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        settingsGroup(title: "播放与显示") {
                            Toggle("播完自动连播下一集", isOn: Binding(
                                get: { viewModel.autoPlayNextEpisode },
                                set: { viewModel.updateAutoPlayNext($0) }
                            ))
                            .font(.system(size: 15))
                            .foregroundColor(palette.primaryText)
                            .padding(.vertical, 4)

                            Divider().opacity(0.4)

                            HStack {
                                Text("默认封面比例")
                                    .font(.system(size: 15))
                                    .foregroundColor(palette.primaryText)
                                Spacer()
                                Picker("", selection: Binding(
                                    get: { viewModel.posterAspect },
                                    set: { viewModel.updatePosterAspect($0) }
                                )) {
                                    Text("竖版海报").tag(CinemaPosterAspect.poster)
                                    Text("横版封面").tag(CinemaPosterAspect.landscape)
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 170)
                            }
                            .padding(.vertical, 4)
                        }

                        settingsGroup(title: "元数据刮削") {
                            Toggle("自动刮削海报与分集信息", isOn: Binding(
                                get: { viewModel.scrapingEnabled },
                                set: { viewModel.updateScrapingEnabled($0) }
                            ))
                            .font(.system(size: 15))
                            .foregroundColor(palette.primaryText)
                            .padding(.vertical, 4)

                            Divider().opacity(0.4)

                            VStack(alignment: .leading, spacing: 8) {
                                Text("数据源偏好")
                                    .font(.system(size: 13))
                                    .foregroundColor(palette.secondaryText)
                                Picker("", selection: Binding(
                                    get: { viewModel.metadataProvider },
                                    set: { viewModel.updateMetadataProvider($0) }
                                )) {
                                    Text("自动合并").tag(CinemaMetadataProviderPreference.auto)
                                    Text("Bangumi").tag(CinemaMetadataProviderPreference.bangumi)
                                    Text("TMDB").tag(CinemaMetadataProviderPreference.tmdb)
                                }
                                .pickerStyle(.segmented)
                            }
                            .padding(.vertical, 4)

                            Divider().opacity(0.4)

                            VStack(alignment: .leading, spacing: 6) {
                                Text("TMDB API Key（可选，用于高清背景图与电影/剧集刮削）")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(palette.secondaryText)
                                TextField("粘贴 TMDB v3 Key 或 v4 Token", text: Binding(
                                    get: { viewModel.tmdbAPIKey },
                                    set: { viewModel.updateTMDBAPIKey($0) }
                                ))
                                .font(.system(size: 14))
                                .padding(10)
                                .background(palette.subtleFill)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .padding(.vertical, 4)
                        }

                        settingsGroup(title: "缓存与索引") {
                            Button(action: {
                                viewModel.showSettingsSheet = false
                                viewModel.refreshChannel()
                            }) {
                                HStack {
                                    Text("重新扫描频道片单")
                                        .font(.system(size: 15))
                                        .foregroundColor(palette.accent)
                                    Spacer()
                                    Image(systemName: "arrow.clockwise")
                                        .foregroundColor(palette.accent)
                                }
                                .padding(.vertical, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Divider().opacity(0.4)

                            Button(action: {
                                viewModel.clearMetadataCacheAndRescrape()
                            }) {
                                HStack {
                                    Text(viewModel.didClearCacheBanner ? "已清除缓存并重新刮削 ✓" : "清除刮削缓存并重刮")
                                        .font(.system(size: 15))
                                        .foregroundColor(viewModel.didClearCacheBanner ? .green : palette.primaryText)
                                    Spacer()
                                    Image(systemName: "trash")
                                        .foregroundColor(palette.secondaryText)
                                }
                                .padding(.vertical, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }

                        settingsGroup(title: nil) {
                            Button(role: .destructive, action: {
                                let disable = viewModel.onDisableCinemaMode
                                viewModel.showSettingsSheet = false
                                DispatchQueue.main.async {
                                    disable?()
                                }
                            }) {
                                HStack {
                                    Spacer()
                                    Text("取消此频道的影院模式")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(.red)
                                    Spacer()
                                }
                                .padding(.vertical, 4)
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("影院设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        viewModel.showSettingsSheet = false
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(viewModel.isDarkTheme ? .dark : .light)
    }

    private func settingsGroup<Content: View>(title: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(palette.secondaryText)
                    .padding(.horizontal, 6)
            }
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .padding(14)
            .background(palette.cardSurface)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(palette.border, lineWidth: 0.8)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

// MARK: - Custom Match Sheet

private struct CinemaCustomMatchSheetView: View {
    @ObservedObject var viewModel: CinemaChannelViewModel
    let series: CinemaSeries
    let palette: CinemaPalette

    var body: some View {
        NavigationView {
            ZStack {
                palette.background.ignoresSafeArea()

                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("当前识别片名：\(series.title)")
                            .font(.system(size: 13))
                            .foregroundColor(palette.secondaryText)

                        TextField("输入准确的番剧或影视名称", text: $viewModel.customMatchQuery)
                            .font(.system(size: 15))
                            .padding(12)
                            .background(palette.cardSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .stroke(palette.border, lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .submitLabel(.search)
                            .onSubmit {
                                viewModel.commitCustomMatch()
                            }
                    }

                    Button(action: { viewModel.commitCustomMatch() }) {
                        Text("开始重新刮削")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(palette.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }
                .padding(16)
            }
            .navigationTitle("手动指定刮削名称")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        viewModel.customMatchSeries = nil
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(viewModel.isDarkTheme ? .dark : .light)
    }
}

// MARK: - Shared Helpers & Artwork

private enum CinemaTextHelper {
    static func filterTitle(_ kind: CinemaFilterKind) -> String {
        switch kind {
        case .all: return "全部"
        case .series: return "剧集"
        case .movies: return "单部"
        case .unwatched: return "未看完"
        case .cached: return "已缓存"
        }
    }

    static func sortTitle(_ order: CinemaSortOrder) -> String {
        switch order {
        case .latest: return "最近更新"
        case .rating: return "评分最高"
        case .episodeCount: return "剧集最多"
        case .title: return "按名称"
        }
    }
}

private struct CinemaArtworkImage: View {
    let remoteImage: UIImage?
    let fallbackThumb: UIImage?
    let title: String
    let palette: CinemaPalette

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let image = remoteImage ?? fallbackThumb {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    LinearGradient(
                        colors: [
                            palette.accent.opacity(0.32),
                            palette.cardSurface
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    VStack(spacing: 6) {
                        Image(systemName: "film")
                            .font(.system(size: 22))
                            .foregroundColor(palette.tertiaryText)
                        Text(title)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(palette.secondaryText)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(.horizontal, 8)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }
}
