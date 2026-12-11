// MARK: Regram — time-bounded, cancellable paging in the current chat or topic, before any API upload.
import Foundation
import SwiftUI
import UIKit
import Display
import AccountContext
import TelegramCore
import Postbox
import SwiftSignalKit
import RGSwiftUI
import RGSimpleSettings
import RGStrings

private final class RGSummaryRangeLoader: ObservableObject {
    static let maxBytes = 2_000_000
    static let maxMessages = 5000
    static let maxPages = 100
    @Published var loading = false
    @Published var messages: [Message] = []
    @Published var errorKey: String?
    @Published var loadedCount = 0
    @Published var loadedPages = 0
    @Published var loadedBytes = 0
    private let context: AccountContext
    private let peerId: PeerId
    private let threadId: Int64?
    private let isPeerCopyProtected: (() -> Signal<Bool, NoError>)?
    private let request = MetaDisposable()
    private var generation = UUID()
    init(context: AccountContext, peerId: PeerId, threadId: Int64?, isPeerCopyProtected: (() -> Signal<Bool, NoError>)? = nil) { self.context = context; self.peerId = peerId; self.threadId = threadId; self.isPeerCopyProtected = isPeerCopyProtected }
    deinit { request.dispose() }
    func cancel() { generation = UUID(); request.set(nil); loading = false; loadedCount = 0; loadedPages = 0; loadedBytes = 0 }
    func load(from: Date, to: Date) {
        cancel(); messages = []; errorKey = nil
        guard RGSimpleSettings.shared.messageSummaryEnabled, from < to, to.timeIntervalSince1970 <= Double(Int32.max), from.timeIntervalSince1970 > 0 else { errorKey = "Summary.RangeInvalid"; return }
        let token = UUID(); generation = token; loading = true
        let lower = Int32(from.timeIntervalSince1970), upper = Int32(to.timeIntervalSince1970)
        let location = SearchMessagesLocation.peer(peerId: peerId, fromId: nil, tags: nil, reactions: nil, threadId: threadId, minDate: lower, maxDate: upper)
        var seenAll = Set<MessageId>(), accumulated: [Message] = [], bytes = 0, pages = 0
        func page(_ state: SearchMessagesState?) {
            guard self.generation == token else { return }
            self.request.set((self.context.engine.messages.searchMessages(location: location, query: "", state: state, limit: 100) |> take(1)
                |> map(Optional.init) |> timeout(25, queue: .mainQueue(), alternate: .single(nil)) |> deliverOnMainQueue).start(next: { [weak self] result in
                guard let self, self.generation == token else { return }
                guard let (result, next) = result else { self.loading = false; self.errorKey = "Summary.RangeFailed"; return }
                guard !result.rgRequestFailed else { self.loading = false; self.errorKey = "Summary.RangeFailed"; return }
                pages += 1
                var pageNewCount = 0
                var pageAllOlderThanLower = true
                for message in result.messages where seenAll.insert(message.id).inserted {
                    pageNewCount += 1
                    if message.timestamp >= lower {
                        pageAllOlderThanLower = false
                    }
                    guard message.timestamp >= lower && message.timestamp <= upper else { continue }
                    guard !message.rgTextContent.isEmpty,
                          !message.containsSecretMedia,
                          !message.isCopyProtected(),
                          !message.flags.contains(.CopyProtected),
                          !message.attributes.contains(where: { $0 is RGRevokedMessageAttribute || $0 is AutoremoveTimeoutMessageAttribute || $0 is AutoclearTimeoutMessageAttribute }) else { continue }
                    bytes += message.rgTextContent.utf8.count + 10
                    accumulated.append(message)
                }
                self.loadedPages = pages
                self.loadedCount = accumulated.count
                self.loadedBytes = bytes
                guard bytes <= Self.maxBytes, accumulated.count <= Self.maxMessages, pages <= Self.maxPages else { self.loading = false; self.errorKey = "Summary.RangeTooLarge"; return }
                let reachedLowerBound = pageNewCount > 0 && pageAllOlderThanLower
                if result.completed || reachedLowerBound {
                    self.messages = accumulated.sorted { $0.index < $1.index }; self.loading = false
                    if self.messages.isEmpty { self.errorKey = "Summary.RangeEmpty" }
                } else if state == next { self.loading = false; self.errorKey = "Summary.RangeFailed" }
                else { DispatchQueue.main.async { page(next) } }
            }))
        }
        if let isPeerCopyProtected = self.isPeerCopyProtected {
            self.request.set((isPeerCopyProtected() |> take(1) |> deliverOnMainQueue).start(next: { [weak self] isProtected in
                guard let self, self.generation == token else { return }
                if isProtected {
                    self.loading = false
                    self.errorKey = "Summary.RangeEmpty"
                } else {
                    page(nil)
                }
            }))
        } else {
            page(nil)
        }
    }
}
private struct RGSummaryRangeView: View {
    private enum Boundary { case from, to }
    @Environment(\.lang) private var lang
    @Environment(\.rgSettingsColors) private var colors
    @ObservedObject var loader: RGSummaryRangeLoader
    let selectedMessages: [Message]
    let open: ([Message]) -> Void
    let export: ([Message]) -> Void
    @State private var preset = "hour"
    @State private var start = Date().addingTimeInterval(-3600)
    @State private var end = Date()
    @State private var upperBound = Date()
    @State private var editingBoundary: Boundary?
    var body: some View {
        RGSettingsList {
            RGSettingsSection(footer: Text("Summary.RangeNotice".i18n(lang))) {
                Picker("Summary.Range".i18n(lang), selection: $preset) {
                    Text("Summary.LastHour".i18n(lang)).tag("hour")
                    Text("Summary.Today".i18n(lang)).tag("today")
                    Text("Summary.LastDay".i18n(lang)).tag("day")
                    Text("Summary.CustomRange".i18n(lang)).tag("custom")
                }.pickerStyle(.menu).disabled(loader.loading)
                .onChange(of: preset) { newValue in
                    editingBoundary = nil
                    if newValue == "custom" {
                        let now = Date()
                        upperBound = now
                        if end > now { end = now }
                        if start > end { start = end }
                    }
                }
                if preset == "custom" {
                    boundaryRow("Summary.From", date: start, boundary: .from)
                    if editingBoundary == .from && !loader.loading {
                        DatePicker("Summary.From".i18n(lang), selection: $start, in: ...upperBound)
                            .datePickerStyle(.wheel)
                            .labelsHidden()
                            .disabled(loader.loading)
                    }
                    boundaryRow("Summary.To", date: end, boundary: .to)
                    if editingBoundary == .to && !loader.loading {
                        DatePicker("Summary.To".i18n(lang), selection: $end, in: ...upperBound)
                            .datePickerStyle(.wheel)
                            .labelsHidden()
                            .disabled(loader.loading)
                    }
                }
                Button((loader.loading ? "Common.Cancel" : "Summary.LoadRange").i18n(lang)) {
                    if loader.loading { loader.cancel(); return }
                    editingBoundary = nil
                    let now = Date()
                    let from = preset == "today" ? Calendar.current.startOfDay(for: now) : preset == "day" ? now.addingTimeInterval(-86400) : preset == "custom" ? start : now.addingTimeInterval(-3600)
                    loader.load(from: from, to: preset == "custom" ? end : now)
                }
                if loader.loading { ProgressView(loadingStatusText) }
                if let key = loader.errorKey { Text(key.i18n(lang)).foregroundColor(colors.secondary) }
            }
            if !loader.messages.isEmpty {
                RGSettingsSection {
                    let selectedSummary = loader.loadedBytes > 0
                        ? "\(loader.messages.count) (\(max(1, (loader.loadedBytes + 999) / 1000)) KB)"
                        : "\(loader.messages.count)"
                    Text("Summary.Selected".i18n(lang) + " " + selectedSummary)
                    Button("Summary.ReviewRange".i18n(lang)) { open(loader.messages) }
                    Button("Summary.ExportMessages".i18n(lang)) { export(loader.messages) }
                }
            }
            if !selectedMessages.isEmpty { RGSettingsSection { Button("Summary.OnlySelected".i18n(lang)) { open(selectedMessages) } } }
        }.environment(\.locale, Locale(identifier: lang)).onDisappear { loader.cancel() }
    }
    private var loadingStatusText: String {
        if loader.loadedPages > 0 {
            let kb = max(1, (loader.loadedBytes + 999) / 1000)
            return "Summary.LoadingRangeProgress".i18n(lang, args: Int32(clamping: loader.loadedPages), Int32(clamping: loader.loadedCount), Int32(clamping: kb))
        }
        return "Summary.LoadingRange".i18n(lang)
    }
    private func boundaryRow(_ key: String, date: Date, boundary: Boundary) -> some View {
        Button {
            editingBoundary = editingBoundary == boundary ? nil : boundary
        } label: {
            HStack {
                Text(key.i18n(lang)).foregroundColor(colors.primary)
                Spacer()
                Text(formattedDate(date)).foregroundColor(editingBoundary == boundary ? colors.accent : colors.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .disabled(loader.loading)
    }
    private func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.locale = Locale(identifier: lang)
        return formatter.string(from: date)
    }
}
public func rgMessageSummaryRangeController(context: AccountContext, peerId: PeerId, threadId: Int64?, selectedMessages: [Message] = []) -> ViewController? {
    guard RGSimpleSettings.shared.messageSummaryEnabled, peerId.namespace != Namespaces.Peer.SecretChat else { return nil }
    let data = context.sharedContext.currentPresentationData.with { $0 }
    let controller = LegacySwiftUIController(presentation: .navigation, theme: data.theme, strings: data.strings)
    controller.bindAppearance(context.sharedContext.presentationData); controller.title = "Summary.RangeAction".i18n(data.strings.rgLanguageCode)
    let isPeerCopyProtected: () -> Signal<Bool, NoError> = {
        context.account.postbox.transaction { transaction -> Bool in
            if let peer = transaction.getPeer(peerId) {
                if let channel = peer as? TelegramChannel, channel.flags.contains(.copyProtectionEnabled) {
                    return true
                }
                if let group = peer as? TelegramGroup, group.flags.contains(.copyProtectionEnabled) {
                    return true
                }
            }
            if let cachedUserData = transaction.getPeerCachedData(peerId: peerId) as? CachedUserData,
               cachedUserData.flags.contains(.copyProtectionEnabled) || cachedUserData.flags.contains(.myCopyProtectionEnabled) {
                return true
            }
            return false
        }
    }
    let loader = RGSummaryRangeLoader(context: context, peerId: peerId, threadId: threadId, isPeerCopyProtected: isPeerCopyProtected)
    let view = RGSwiftUIView(legacyController: controller, manageSafeArea: true) { RGSummaryRangeView(loader: loader, selectedMessages: selectedMessages, open: { [weak controller] messages in
        let _ = (isPeerCopyProtected() |> deliverOnMainQueue).startStandalone(next: { isProtected in
            guard !isProtected else {
                loader.errorKey = "Summary.ProtectedChat"
                return
            }
            guard let result = rgMessageSummaryController(context: context, messages: messages, permitsTimeRange: true) else { return }
            (controller?.navigationController as? NavigationController)?.pushViewController(result)
        })
    }, export: { [weak controller] messages in
        let _ = (isPeerCopyProtected() |> deliverOnMainQueue).startStandalone(next: { isProtected in
            guard !isProtected else {
                loader.errorKey = "Summary.ProtectedChat"
                return
            }
            rgPresentSummaryMessagesExport(context: context, controller: controller, messages: messages)
        })
    }) }
    controller.bind(controller: UIHostingController(rootView: view, ignoreSafeArea: true)); return controller
}
