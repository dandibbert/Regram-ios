// MARK: Regram — summarize only the selected text after an explicit upload confirmation.
import Foundation
import SwiftUI
import UIKit
import AccountContext
import Display
import TelegramCore
import Postbox
import RGSwiftUI
import RGSimpleSettings
import RGStrings
import RGSettingsUI
import RGGTranslate
import SwiftSignalKit
import LocalizedPeerData
import UndoUI
import TranslateUI // MARK: Regram

struct RGSummaryExportEntry: Equatable {
    let timestamp: Int32
    let sender: String?
    let text: String
}

func rgFormatSummaryExportText(_ entries: [RGSummaryExportEntry], timeZone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return entries.map { entry in
        let dateText = formatter.string(from: Date(timeIntervalSince1970: Double(entry.timestamp)))
        let sender = entry.sender?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let header = sender.isEmpty ? "[\(dateText)]" : "[\(dateText)] \(sender)"
        return "\(header)\n\(entry.text)"
    }.joined(separator: "\n\n---\n\n")
}

func rgSummaryExportFilename(date: Date = Date(), timeZone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return "Reza-messages-\(formatter.string(from: date)).txt"
}

private func rgMessageExcludedFromSummary(_ message: Message) -> Bool {
    if message.id.peerId.namespace == Namespaces.Peer.SecretChat || message.containsSecretMedia || message.isCopyProtected() || message.flags.contains(.CopyProtected) {
        return true
    }
    if let peer = message.peers[message.id.peerId] {
        if let channel = peer as? TelegramChannel, channel.flags.contains(.copyProtectionEnabled) {
            return true
        }
        if let group = peer as? TelegramGroup, group.flags.contains(.copyProtectionEnabled) {
            return true
        }
    }
    if message.attributes.contains(where: { $0 is RGRevokedMessageAttribute || $0 is AutoremoveTimeoutMessageAttribute || $0 is AutoclearTimeoutMessageAttribute }) {
        return true
    }
    return false
}

func rgExportableSummaryMessages(_ messages: [Message]) -> [Message] {
    return messages.sorted { $0.index < $1.index }.filter { !rgMessageExcludedFromSummary($0) && !$0.rgTextContent.isEmpty }
}

func rgPresentSummaryMessagesExport(context: AccountContext, controller: ViewController?, messages: [Message]) {
    let exportable = rgExportableSummaryMessages(messages)
    guard !exportable.isEmpty, let controller else { return }
    let data = context.sharedContext.currentPresentationData.with { $0 }
    let entries = exportable.map { message -> RGSummaryExportEntry in
        let peer = message.author ?? message.peers[message.id.peerId]
        let sender = peer.map { EnginePeer($0).displayTitle(strings: data.strings, displayOrder: data.nameDisplayOrder) }
        return RGSummaryExportEntry(timestamp: message.timestamp, sender: sender, text: message.rgTextContent)
    }
    let lang = data.strings.rgLanguageCode
    DispatchQueue.global(qos: .userInitiated).async { [weak controller] in
        let content = rgFormatSummaryExportText(entries)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("reza-messages-" + UUID().uuidString)
        let file = directory.appendingPathComponent(rgSummaryExportFilename())
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(content.utf8).write(to: file, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            DispatchQueue.main.async { [weak controller] in
                guard let controller else { return }
                let current = context.sharedContext.currentPresentationData.with { $0 }
                controller.present(UndoOverlayController(presentationData: current, content: .info(title: nil, text: "Summary.ExportFailed".i18n(lang), timeout: nil, customUndoText: nil), elevatedLayout: false, action: { _ in false }), in: .window(.root))
            }
            return
        }
        DispatchQueue.main.async { [weak controller] in
            guard let controller, var presenter = controller.view.window?.rootViewController else {
                try? FileManager.default.removeItem(at: directory)
                return
            }
            while let next = presenter.presentedViewController { presenter = next }
            let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            share.popoverPresentationController?.sourceView = presenter.view
            share.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
            share.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: directory) }
            presenter.present(share, animated: true)
        }
    }
}

private struct RGMessageSummaryView: View {
    @Environment(\.lang) private var lang
    @Environment(\.rgSettingsColors) private var colors
    let text: String
    let count: Int
    let summaryLanguage: String
    let configure: () -> Void
    let exportMessages: () -> Void
    let dismissKeyboard: () -> Void
    @State private var busy = false
    @State private var stage: RGSummaryStage?
    @State private var chunkMaxBytes = RGSimpleSettings.shared.summaryChunkMaxBytes
    @State private var question = ""
    @State private var result = ""
    @State private var errorText = ""
    @State private var request = MetaDisposable()

    private var totalBytes: Int { text.utf8.count }
    private var totalKB: Int { max(1, (totalBytes + 999) / 1000) }
    private var plannedChunkCount: Int {
        guard !text.isEmpty, totalBytes <= rgSummaryMaxTotalBytes else { return 0 }
        return rgSummarySplitChunks(text, maxChunkBytes: chunkMaxBytes).count
    }

    private var progressText: String {
        switch stage {
        case .none, .some(.single):
            return "Summary.ProgressSingle".i18n(lang)
        case let .some(.chunk(index, total)):
            return "Summary.ProgressChunk".i18n(lang, args: Int32(clamping: index), Int32(clamping: total))
        case let .some(.merge(_, batchIndex, batchTotal)):
            if batchTotal <= 1 {
                return "Summary.ProgressMerge".i18n(lang)
            }
            return "Summary.ProgressMergeBatch".i18n(lang, args: Int32(clamping: batchIndex), Int32(clamping: batchTotal))
        }
    }

    private var progressFraction: Double? {
        switch stage {
        case .none, .some(.single):
            return nil
        case let .some(.chunk(index, total)):
            guard total > 1 else { return nil }
            let raw = Double(max(0, index - 1)) / Double(total + 1)
            return min(0.95, max(0.05, raw))
        case let .some(.merge(_, batchIndex, batchTotal)):
            if batchTotal <= 1 {
                return 0.92
            }
            let raw = 0.75 + 0.2 * Double(max(0, batchIndex - 1)) / Double(max(1, batchTotal))
            return min(0.95, max(0.75, raw))
        }
    }

    var body: some View {
        RGSettingsList {
            RGSettingsSection {
                Text("Summary.Selected".i18n(lang) + " \(count)")
                if totalBytes > 0 && totalBytes <= rgSummaryMaxTotalBytes {
                    if plannedChunkCount > 1 {
                        Text("Summary.BatchPlanChunked".i18n(lang, args: Int32(clamping: totalKB), Int32(clamping: plannedChunkCount)))
                            .foregroundColor(colors.secondary)
                    } else {
                        Text("Summary.BatchPlanSingle".i18n(lang, args: Int32(clamping: totalKB)))
                            .foregroundColor(colors.secondary)
                    }
                }
                Text(text).lineLimit(12).foregroundColor(colors.secondary)
                Button("Summary.ExportMessages".i18n(lang), action: exportMessages).disabled(text.isEmpty)
            }
            RGSettingsSection(header: Text("Summary.QuestionHeader".i18n(lang)), footer: Text("Summary.QuestionNotice".i18n(lang))) {
                ZStack(alignment: .topLeading) {
                    RGSettingsTextEditor(text: $question)
                        .frame(minHeight: 72)
                        .disabled(busy)
                    if question.isEmpty {
                        Text("Summary.QuestionPlaceholder".i18n(lang))
                            .foregroundColor(colors.secondary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
                if !question.isEmpty {
                    Button("Summary.QuestionClear".i18n(lang)) { question = "" }.disabled(busy)
                }
            }
            RGSettingsSection(footer: Text("Summary.UploadNotice".i18n(lang))) {
                Button("Summary.Start".i18n(lang), action: start).disabled(busy || text.isEmpty || totalBytes > rgSummaryMaxTotalBytes)
                Button("Summary.Configure".i18n(lang), action: configure)
                if totalBytes > rgSummaryMaxTotalBytes { Text("Summary.TooLarge".i18n(lang)).foregroundColor(colors.secondary) }
            }
            if busy {
                RGSettingsSection {
                    if let fraction = progressFraction {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(progressText).foregroundColor(colors.secondary)
                            ProgressView(value: fraction)
                        }
                    } else {
                        ProgressView(progressText)
                    }
                    Button("Common.Cancel".i18n(lang)) {
                        request.set(nil)
                        busy = false
                        stage = nil
                    }
                }
            }
            if !errorText.isEmpty { Text(errorText).foregroundColor(colors.destructive) }
            if !result.isEmpty { RGSettingsSection(header: Text("Summary.Result".i18n(lang))) { Text(result).textSelection(.enabled); RGCopyButton("Summary.Copy", value: { result }) } }
        }
        .onAppear { chunkMaxBytes = RGSimpleSettings.shared.summaryChunkMaxBytes }
        .onDisappear { request.set(nil); busy = false; stage = nil }
    }
    private func start() {
        guard RGSimpleSettings.shared.messageSummaryEnabled else { return }
        dismissKeyboard()
        let settings = RGSimpleSettings.shared
        chunkMaxBytes = settings.summaryChunkMaxBytes
        let configuration = RGLLMTranslationConfiguration(format: RGLLMAPIFormat(rawValue: settings.summaryLLMAPIFormat) ?? .openai, baseURL: settings.summaryLLMBaseURL, endpoint: settings.summaryLLMEndpoint, apiKey: settings.summaryLLMAPIKey, model: settings.summaryLLMModel, prompt: settings.summaryLLMPrompt, temperature: Double(settings.summaryLLMTemperatureTenthsValue) / 10)
        guard !configuration.model.isEmpty else { configure(); return }
        errorText = ""; busy = true
        stage = plannedChunkCount > 1 ? .chunk(index: 1, total: plannedChunkCount) : .single
        request.set((llmSummarizeWithProgress(text, language: summaryLanguage, configuration: configuration, maxChunkBytes: chunkMaxBytes, maxTotalBytes: rgSummaryMaxTotalBytes, focusQuestion: question) |> deliverOnMainQueue).start(next: { event in
            switch event {
            case let .progress(nextStage):
                stage = nextStage
            case let .completed(value):
                result = value
                busy = false
                stage = nil
            }
        }, error: { error in
            errorText = error.message
            busy = false
            stage = nil
        }))
    }
}

public func rgMessageSummaryController(context: AccountContext, messages: [Message], permitsTimeRange: Bool = false) -> ViewController? {
    guard RGSimpleSettings.shared.messageSummaryEnabled, !messages.isEmpty, messages.count <= (permitsTimeRange ? 5000 : 100), messages.allSatisfy({ !rgMessageExcludedFromSummary($0) }) else { return nil }
    let messages = messages.sorted { $0.index < $1.index }.filter { !$0.rgTextContent.isEmpty }
    guard !messages.isEmpty else { return nil }
    let data = context.sharedContext.currentPresentationData.with { $0 }
    let controller = LegacySwiftUIController(presentation: .navigation, theme: data.theme, strings: data.strings)
    controller.bindAppearance(context.sharedContext.presentationData)
    controller.title = "Summary.Action".i18n(data.strings.rgLanguageCode)
    let summaryLanguage = translationInterfaceLanguage(strings: data.strings)
    let view = RGSwiftUIView(legacyController: controller, manageSafeArea: true) {
        RGMessageSummaryView(text: messages.map(\.rgTextContent).joined(separator: "\n\n---\n\n"), count: messages.count, summaryLanguage: summaryLanguage, configure: { [weak controller] in
            (controller?.navigationController as? NavigationController)?.pushViewController(rgLLMSummarySettingsController(context: context))
        }, exportMessages: { [weak controller] in
            rgPresentSummaryMessagesExport(context: context, controller: controller, messages: messages)
        }, dismissKeyboard: { [weak controller] in
            controller?.view.endEditing(true)
        })
    }
    controller.bind(controller: UIHostingController(rootView: view, ignoreSafeArea: true))
    return controller
}
