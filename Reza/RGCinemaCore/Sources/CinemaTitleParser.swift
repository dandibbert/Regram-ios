import Foundation

public enum CinemaTitleParser {
    private static let videoExtensions: Set<String> = ["mp4", "mkv", "mov", "webm", "avi", "m4v", "ts", "flv", "wmv"]

    private static let chineseDigits: [Character: Int] = [
        "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "兩": 2, "三": 3,
        "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10
    ]

    private static let techKeywords: [(pattern: String, label: String, isResolution: Bool)] = [
        ("(?i)\\b(2160p|4k|uhd)\\b", "4K", true),
        ("(?i)\\b(1440p|2k)\\b", "2K", true),
        ("(?i)\\b(1080p|1080i|fhd)\\b", "1080P", true),
        ("(?i)\\b(720p|hd)\\b", "720P", true),
        ("(?i)\\b(480p|576p)\\b", "480P", true),
        ("(?i)\\b(web-?rip)\\b", "WebRip", false),
        ("(?i)\\b(web-?dl)\\b", "WEB-DL", false),
        ("(?i)\\b(bd-?rip|blu-?ray)\\b", "BDRip", false),
        ("(?i)\\b(hevc|h\\.?265|x265)\\b", "HEVC", false),
        ("(?i)\\b(avc|h\\.?264|x264)\\b", "AVC", false),
        ("(?i)\\b(av1)\\b", "AV1", false),
        ("(?i)\\b(10bit|10-bit)\\b", "10bit", false),
        ("(?i)\\b(hdr10\\+?|hdr|dv|dolby\\s*vision)\\b", "HDR", false),
        ("(?i)\\b(flac|aac|ac3|eac3|dts)\\b", "", false),
        ("(简日双语内嵌|简日双语|简日内嵌|简日|(?i)chs[_+\\- ]jap|(?i)jap[_+\\- ]chs|(?i)sc[_+\\- ]jp)", "简日双语", false),
        ("(繁日双语内嵌|繁日双语|繁日内嵌|繁日|(?i)cht[_+\\- ]jap|(?i)jap[_+\\- ]cht|(?i)tc[_+\\- ]jp)", "繁日双语", false),
        ("(简繁双语|简繁内封|简繁中字|简繁|(?i)chs[_+\\- ]cht)", "简繁中字", false),
        ("(简体中文|简中|(?i)\\bchs\\b)", "简中", false),
        ("(繁体中文|繁中|(?i)\\bcht\\b)", "繁中", false),
        ("(中文字幕|中字|内嵌中字)", "中字", false),
        ("(杜比视界)", "杜比视界", false),
        ("(高码率)", "高码率", false)
    ]

    public static func parse(caption: String, fileName: String?) -> CinemaParsedTitle {
        let hashtags = extractHashtags(from: caption)
        let primaryLine = pickPrimaryLine(caption: caption, fileName: fileName)
        var working = primaryLine
        working = stripURLs(from: working)
        working = stripHashtags(from: working)
        working = stripVideoExtension(from: working)

        var releaseGroup: String?
        var resolution: String?
        var technicalTags: [String] = []
        var year: Int?
        var episodeNumber: Double?
        var isSpecial = false
        var isMovie = false
        var season: Int?
        var arcTitle: String?

        let pipeSegments = splitPipeSegments(working)
        if pipeSegments.count >= 3 {
            let parsedPipe = parsePipeSegments(pipeSegments)
            releaseGroup = parsedPipe.releaseGroup
            working = parsedPipe.titleSegment
            episodeNumber = parsedPipe.episodeNumber
            isSpecial = parsedPipe.isSpecial
            isMovie = parsedPipe.isMovie
            season = parsedPipe.season
            arcTitle = parsedPipe.arcTitle
            year = parsedPipe.year
            resolution = parsedPipe.resolution
            technicalTags = parsedPipe.technicalTags
        } else if let (group, rest) = extractLeadingReleaseGroup(from: working) {
            releaseGroup = group
            working = rest
        }

        let (withoutBrackets, bracketContents) = extractBrackets(from: working)
        working = withoutBrackets

        for content in bracketContents {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if episodeNumber == nil, let ep = parseBracketEpisode(trimmed) {
                episodeNumber = ep.number
                isSpecial = ep.special
                continue
            }
            if year == nil, let y = parseStandaloneYear(trimmed) {
                year = y
                continue
            }
            let extracted = extractTechTags(from: trimmed)
            if resolution == nil, let res = extracted.resolution {
                resolution = res
            }
            for tag in extracted.tags where !technicalTags.contains(tag) {
                technicalTags.append(tag)
            }
            if releaseGroup == nil && extracted.tags.isEmpty && trimmed.count <= 16 && !trimmed.contains("招募") && !trimmed.contains("新番") && !trimmed.contains("合集") {
                releaseGroup = trimmed
            }
        }

        let inlineTech = extractTechTags(from: working)
        if resolution == nil, let res = inlineTech.resolution {
            resolution = res
        }
        for tag in inlineTech.tags where !technicalTags.contains(tag) {
            technicalTags.append(tag)
        }
        if matchesRegex("(?i)\\bmovie\\b|剧场版|劇場版", in: working) {
            isMovie = true
        }
        working = stripInlineTechNoise(from: working)

        if year == nil, let extractedYear = extractInlineYear(from: &working) {
            year = extractedYear
        }

        if let se = extractSeasonEpisodeCode(from: &working) {
            season = se.season
            episodeNumber = se.episode
        }

        if episodeNumber == nil && !isMovie, let ep = extractEpisode(from: &working) {
            episodeNumber = ep.number
            isSpecial = ep.special
        }

        if let seasonResult = extractSeasonAndArc(from: &working) {
            if season == nil {
                season = seasonResult.season
            }
            if let arc = seasonResult.arc, !arc.isEmpty {
                arcTitle = arc
            }
        }

        working = cleanTitleNoise(working)

        let split = splitDualLanguageTitle(working)
        let displayTitle = split.display.isEmpty ? fallbackTitle(caption: caption, fileName: fileName) : split.display
        let originalTitle = split.original

        let franchiseKey = normalizeKey(displayTitle)
        let seriesKey = buildSeriesKey(franchiseKey: franchiseKey, season: season, arcTitle: arcTitle, isMovie: isMovie)
        let scrapeQuery = buildScrapeQuery(displayTitle: displayTitle, originalTitle: originalTitle, season: season, arcTitle: arcTitle, isMovie: isMovie)
        let episodeLabel = makeEpisodeLabel(episodeNumber: episodeNumber, isSpecial: isSpecial, isMovie: isMovie)

        return CinemaParsedTitle(
            displayTitle: displayTitle,
            originalTitle: originalTitle,
            franchiseKey: franchiseKey,
            seriesKey: seriesKey,
            releaseGroup: releaseGroup,
            season: season,
            arcTitle: arcTitle,
            episodeNumber: episodeNumber,
            episodeLabel: episodeLabel,
            isSpecial: isSpecial,
            year: year,
            resolution: resolution,
            technicalTags: technicalTags,
            hashtags: hashtags,
            scrapeQuery: scrapeQuery
        )
    }

    private static func pickPrimaryLine(caption: String, fileName: String?) -> String {
        let lines = caption
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for line in lines {
            let withoutTags = stripHashtags(from: stripURLs(from: line)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !withoutTags.isEmpty {
                return line
            }
        }
        if let fileName = fileName?.trimmingCharacters(in: .whitespacesAndNewlines), !fileName.isEmpty {
            return fileName
        }
        return lines.first ?? ""
    }

    private static func fallbackTitle(caption: String, fileName: String?) -> String {
        if let fileName = fileName?.trimmingCharacters(in: .whitespacesAndNewlines), !fileName.isEmpty {
            return stripVideoExtension(from: fileName)
        }
        let line = caption.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return line.isEmpty ? "未命名视频" : String(line.prefix(60))
    }

    private static func stripVideoExtension(from text: String) -> String {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count >= 2, let ext = parts.last, videoExtensions.contains(ext.lowercased()) {
            return parts.dropLast().joined(separator: ".")
        }
        return text
    }

    private static func stripURLs(from text: String) -> String {
        return replacingRegex("https?://\\S+|t\\.me/\\S+|@[A-Za-z0-9_]{4,}", in: text, with: " ")
    }

    private static func extractHashtags(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "#([\\p{L}\\p{N}_-]+)") else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var result: [String] = []
        for match in regex.matches(in: text, range: range) {
            if let r = Range(match.range(at: 1), in: text) {
                let tag = String(text[r])
                if !result.contains(tag) {
                    result.append(tag)
                }
            }
        }
        return result
    }

    private static func stripHashtags(from text: String) -> String {
        return replacingRegex("#[\\p{L}\\p{N}_-]+", in: text, with: " ")
    }

    private static func extractLeadingReleaseGroup(from text: String) -> (String, String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pipeRange = trimmed.range(of: "|") ?? trimmed.range(of: "｜") {
            let prefix = String(trimmed[..<pipeRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = String(trimmed[pipeRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty && prefix.count <= 24 && !suffix.isEmpty {
                let cleanGroup = prefix.trimmingCharacters(in: CharacterSet(charactersIn: "[]【】() "))
                return (cleanGroup, suffix)
            }
        }
        if let regex = try? NSRegularExpression(pattern: "^(?:\\[([^\\]]{1,24})\\]|【([^】]{1,24})】)\\s*(.+)$") {
            let range = NSRange(trimmed.startIndex..., in: trimmed)
            if let match = regex.firstMatch(in: trimmed, range: range),
               let restRange = Range(match.range(at: 3), in: trimmed) {
                let groupRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
                if let gr = Range(groupRange, in: trimmed) {
                    let group = String(trimmed[gr]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let rest = String(trimmed[restRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !group.isEmpty && !rest.isEmpty && parseBracketEpisode(group) == nil {
                        return (group, rest)
                    }
                }
            }
        }
        return nil
    }

    private static func extractBrackets(from text: String) -> (String, [String]) {
        guard let regex = try? NSRegularExpression(pattern: "\\[([^\\]]+)\\]|【([^】]+)】|\\(([^\\)]+)\\)|（([^）]+)）") else {
            return (text, [])
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var contents: [String] = []
        var cleaned = text
        for match in matches.reversed() {
            var inner = ""
            for group in 1...4 {
                let r = match.range(at: group)
                if r.location != NSNotFound {
                    inner = ns.substring(with: r)
                    break
                }
            }
            let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            let isParen = ns.substring(with: match.range).hasPrefix("(") || ns.substring(with: match.range).hasPrefix("（")
            let isUsefulBracket = !isParen
                || parseStandaloneYear(trimmed) != nil
                || parseBracketEpisode(trimmed) != nil
                || !extractTechTags(from: trimmed).tags.isEmpty
                || extractTechTags(from: trimmed).resolution != nil
            if isUsefulBracket {
                contents.insert(trimmed, at: 0)
                if let range = Range(match.range, in: cleaned) {
                    cleaned.replaceSubrange(range, with: " ")
                }
            }
        }
        return (cleaned, contents)
    }

    private static func parseBracketEpisode(_ content: String) -> (number: Double, special: Bool)? {
        if let regex = try? NSRegularExpression(pattern: "^(?:(?i)(?:ep|e)\\s*)?(\\d{1,4}(?:\\.5)?)(?:v\\d+)?(?:\\s*(?:end|fin|完))?$") {
            let range = NSRange(content.startIndex..., in: content)
            if let match = regex.firstMatch(in: content, range: range),
               let r = Range(match.range(at: 1), in: content),
               let value = Double(content[r]),
               value < 1900 {
                return (value, false)
            }
        }
        if let regex = try? NSRegularExpression(pattern: "^(?i)(?:ova|oad|sp)\\s*(\\d{1,3}(?:\\.5)?)?$") {
            let range = NSRange(content.startIndex..., in: content)
            if let match = regex.firstMatch(in: content, range: range) {
                if match.range(at: 1).location != NSNotFound,
                   let r = Range(match.range(at: 1), in: content),
                   let value = Double(content[r]) {
                    return (value, true)
                }
                return (0, true)
            }
        }
        return nil
    }

    private static func parseStandaloneYear(_ content: String) -> Int? {
        guard let value = Int(content), value >= 1950 && value <= 2099 else { return nil }
        return value
    }

    private static func extractTechTags(from text: String) -> (resolution: String?, tags: [String]) {
        var resolution: String?
        var tags: [String] = []
        for entry in techKeywords {
            if matchesRegex(entry.pattern, in: text) {
                if entry.isResolution {
                    if resolution == nil {
                        resolution = entry.label
                    }
                    if !entry.label.isEmpty && !tags.contains(entry.label) {
                        tags.append(entry.label)
                    }
                } else if !entry.label.isEmpty && !tags.contains(entry.label) {
                    tags.append(entry.label)
                }
            }
        }
        return (resolution, tags)
    }

    private static func stripInlineTechNoise(from text: String) -> String {
        var s = text
        s = replacingRegex("★[^★]{1,20}★", in: s, with: " ")
        s = replacingRegex("(?i)\\b(2160p|1440p|1080p|1080i|720p|480p|4k|uhd|web-?rip|web-?dl|bd-?rip|blu-?ray|remux|hevc|avc|av1|x265|x264|h\\.?265|h\\.?264|10bit|hdr10\\+?|hdr|aac|flac|ac3|eac3|dts|baha|cht|chs)\\b", in: s, with: " ")
        s = replacingRegex("(杜比视界|高码率|中文字幕|简日双语内嵌|简日双语|繁日双语|简繁内封|合集版|无修版|未删减版?)", in: s, with: " ")
        return s
    }

    private static func extractInlineYear(from text: inout String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: "(?:^|[\\s.\\-_])((?:19|20)\\d{2})(?:年)?(?=$|[\\s.\\-_])") else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        if let match = regex.firstMatch(in: text, range: range),
           let numRange = Range(match.range(at: 1), in: text),
           let year = Int(text[numRange]),
           year >= 1950 && year <= 2099 {
            if let full = Range(match.range, in: text) {
                text.replaceSubrange(full, with: " ")
            }
            return year
        }
        return nil
    }

    private static func extractSeasonEpisodeCode(from text: inout String) -> (season: Int, episode: Double)? {
        guard let regex = try? NSRegularExpression(pattern: "(?i)(?:^|[\\s._\\-])S(\\d{1,2})\\s*E(\\d{1,4}(?:\\.5)?)(?:v\\d+)?(?=$|[\\s._\\-])") else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        if let match = regex.firstMatch(in: text, range: range),
           let sRange = Range(match.range(at: 1), in: text),
           let eRange = Range(match.range(at: 2), in: text),
           let sVal = Int(text[sRange]),
           let eVal = Double(text[eRange]) {
            if let full = Range(match.range, in: text) {
                text.replaceSubrange(full, with: " ")
            }
            return (sVal, eVal)
        }
        return nil
    }

    private static func extractEpisode(from text: inout String) -> (number: Double, special: Bool)? {
        let patterns: [(String, Bool)] = [
            ("第\\s*(\\d{1,4}(?:\\.5)?)\\s*(?:集|话|話|期)", false),
            ("(?i)(?:^|[\\s._\\-])(?:EP|E)\\s*(\\d{1,4}(?:\\.5)?)(?:v\\d+)?(?=$|[\\s._\\-])", false),
            ("\\s[-–—]\\s*(\\d{1,4}(?:\\.5)?)(?:v\\d+)?(?:\\s*(?:END|FIN|完))?(?=$|\\s)", false),
            ("(?i)(?:^|\\s)(?:OVA|OAD|SP)\\s*(\\d{1,3}(?:\\.5)?)?(?=$|\\s)", true)
        ]
        for (pattern, isSpec) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            let matches = regex.matches(in: text, range: range)
            if let match = matches.last {
                var value: Double = 0
                if match.numberOfRanges > 1,
                   match.range(at: 1).location != NSNotFound,
                   let r = Range(match.range(at: 1), in: text),
                   let parsed = Double(text[r]) {
                    value = parsed
                } else if !isSpec {
                    continue
                }
                if let full = Range(match.range, in: text) {
                    text.replaceSubrange(full, with: " ")
                }
                return (value, isSpec)
            }
        }
        return nil
    }

    private static func extractSeasonAndArc(from text: inout String) -> (season: Int?, arc: String?)? {
        if let regex = try? NSRegularExpression(pattern: "第\\s*([一二两兩三四五六七八九十\\d]{1,3})\\s*(?:季|期)(?:\\s*([\\p{Han}A-Za-z0-9]{1,10}?篇))?(?:合集版?|合集|全集)?") {
            let range = NSRange(text.startIndex..., in: text)
            if let match = regex.firstMatch(in: text, range: range),
               let numRange = Range(match.range(at: 1), in: text) {
                let seasonNum = parseChineseOrArabicNumber(String(text[numRange]))
                var arc: String?
                if match.range(at: 2).location != NSNotFound,
                   let arcRange = Range(match.range(at: 2), in: text) {
                    arc = String(text[arcRange])
                }
                if let full = Range(match.range, in: text) {
                    text.replaceSubrange(full, with: " ")
                }
                return (seasonNum, arc)
            }
        }
        if let regex = try? NSRegularExpression(pattern: "(?i)(?:Season\\s*(\\d{1,2})|(\\d{1,2})(?:st|nd|rd|th)\\s*Season|\\bS(\\d{1,2})\\b)") {
            let range = NSRange(text.startIndex..., in: text)
            if let match = regex.firstMatch(in: text, range: range) {
                for g in 1...3 {
                    if match.range(at: g).location != NSNotFound,
                       let r = Range(match.range(at: g), in: text),
                       let num = Int(text[r]) {
                        if let full = Range(match.range, in: text) {
                            text.replaceSubrange(full, with: " ")
                        }
                        return (num, nil)
                    }
                }
            }
        }
        if let regex = try? NSRegularExpression(pattern: "([\\p{Han}]{2,8}篇)(?:合集版?|合集|全集)?") {
            let range = NSRange(text.startIndex..., in: text)
            if let match = regex.firstMatch(in: text, range: range),
               let arcRange = Range(match.range(at: 1), in: text) {
                let arc = String(text[arcRange])
                if let full = Range(match.range, in: text) {
                    text.replaceSubrange(full, with: " ")
                }
                return (nil, arc)
            }
        }
        return nil
    }

    private static func parseChineseOrArabicNumber(_ text: String) -> Int? {
        if let value = Int(text) { return value }
        if text == "十" { return 10 }
        let chars = Array(text)
        if chars.count == 1, let v = chineseDigits[chars[0]] {
            return v
        }
        if chars.count == 2 {
            if chars[0] == "十", let ones = chineseDigits[chars[1]] {
                return 10 + ones
            }
            if chars[1] == "十", let tens = chineseDigits[chars[0]] {
                return tens * 10
            }
        }
        if chars.count == 3, chars[1] == "十",
           let tens = chineseDigits[chars[0]],
           let ones = chineseDigits[chars[2]] {
            return tens * 10 + ones
        }
        return nil
    }

    private static func cleanTitleNoise(_ text: String) -> String {
        var s = text
        s = replacingRegex("(合集版|合集|全集|完结)$", in: s, with: "")
        s = s.replacingOccurrences(of: "_", with: " ")
        s = replacingRegex("(?:^|\\s)\\.(?=\\s|$)", in: s, with: " ")
        if !containsCJK(s), s.contains(".") {
            s = replacingRegex("(?<=[A-Za-z0-9])\\.(?=[A-Za-z0-9])", in: s, with: " ")
        }
        s = replacingRegex("\\s+", in: s, with: " ")
        s = s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—/|·:：.")))
        return s
    }

    private static func splitDualLanguageTitle(_ text: String) -> (display: String, original: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", nil) }

        for sep in [" / ", " ／ ", " | "] {
            if let range = trimmed.range(of: sep) {
                let left = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    let leftHasCJK = containsCJK(left)
                    let rightHasCJK = containsCJK(right)
                    if leftHasCJK && !rightHasCJK {
                        return (left, right)
                    }
                    if !leftHasCJK && rightHasCJK {
                        return (right, left)
                    }
                }
            }
        }

        if containsCJK(trimmed) {
            let tokens = trimmed.split(separator: " ").map(String.init)
            if tokens.count >= 2, let firstCJKIdx = tokens.firstIndex(where: { containsCJK($0) }), firstCJKIdx >= 1 {
                let prefixTokens = tokens[..<firstCJKIdx]
                if prefixTokens.allSatisfy({ !containsCJK($0) }) {
                    let original = prefixTokens.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    let chinese = tokens[firstCJKIdx...].joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    let cjkCount = chinese.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
                    if original.count >= 4 && cjkCount >= 2 {
                        return (chinese, original)
                    }
                }
            }
        }

        return (trimmed, nil)
    }

    private static func containsCJK(_ text: String) -> Bool {
        return text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x3040...0x30FF).contains(v)
                || (0xAC00...0xD7AF).contains(v)
        }
    }

    public static func normalizeKey(_ title: String) -> String {
        let simplified = title.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? title
        let folded = simplified
            .folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: Locale(identifier: "zh_CN"))
        let allowed = folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(allowed))
    }

    private static func splitPipeSegments(_ text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "｜", with: "|")
        return normalized
            .components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private struct PipeParseResult {
        var releaseGroup: String?
        var titleSegment: String
        var episodeNumber: Double?
        var isSpecial: Bool = false
        var isMovie: Bool = false
        var season: Int?
        var arcTitle: String?
        var year: Int?
        var resolution: String?
        var technicalTags: [String] = []
    }

    private static func parsePipeSegments(_ segments: [String]) -> PipeParseResult {
        var idx = 0
        var releaseGroup: String?
        if segments.count >= 2 && segments[0].count <= 26 && parseBracketEpisode(segments[0]) == nil {
            releaseGroup = segments[0].trimmingCharacters(in: CharacterSet(charactersIn: "[]【】() "))
            idx = 1
        }
        var titleParts: [String] = []
        var result = PipeParseResult(releaseGroup: releaseGroup, titleSegment: "")

        for i in idx..<segments.count {
            let seg = segments[i]
            if i == idx {
                titleParts.append(seg)
                continue
            }
            if matchesRegex("^(?i)(movie|film|剧场版|劇場版)$", in: seg) {
                result.isMovie = true
                continue
            }
            if result.episodeNumber == nil, let ep = parseBracketEpisode(seg) {
                result.episodeNumber = ep.number
                result.isSpecial = ep.special
                continue
            }
            var mutableSeg = seg
            if result.episodeNumber == nil, let se = extractSeasonEpisodeCode(from: &mutableSeg) {
                result.season = se.season
                result.episodeNumber = se.episode
                continue
            }
            if result.year == nil, let y = parseStandaloneYear(seg) {
                result.year = y
                continue
            }
            let tech = extractTechTags(from: seg)
            let isContainer = matchesRegex("^(?i)(mp4|mkv|avi|mov|ts|webrip|web-dl|bdrip|chs|cht|chs_jap|cht_jap|jap|jpn|eng|aac|flac|hevc|avc|10bit|8bit|hdr)$", in: seg)
            if tech.resolution != nil || !tech.tags.isEmpty || isContainer {
                if result.resolution == nil, let res = tech.resolution {
                    result.resolution = res
                }
                for tag in tech.tags where !result.technicalTags.contains(tag) {
                    result.technicalTags.append(tag)
                }
                continue
            }
            if let seasonRes = extractSeasonAndArc(from: &mutableSeg) {
                if result.season == nil { result.season = seasonRes.season }
                if result.arcTitle == nil { result.arcTitle = seasonRes.arc }
                continue
            }
            if titleParts.count < 2 && seg.count <= 48 && !matchesRegex("^(?i)(v\\d+|end|fin|raw|raws)$", in: seg) {
                titleParts.append(seg)
            }
        }
        result.titleSegment = titleParts.joined(separator: " ")
        return result
    }

    private static func buildSeriesKey(franchiseKey: String, season: Int?, arcTitle: String?, isMovie: Bool) -> String {
        let base = franchiseKey.isEmpty ? "untitled" : franchiseKey
        if isMovie {
            return "\(base)#movie"
        }
        if let season {
            return "\(base)#s\(season)"
        }
        if let arcTitle, !arcTitle.isEmpty {
            return "\(base)#\(normalizeKey(arcTitle))"
        }
        return base
    }

    private static func buildScrapeQuery(displayTitle: String, originalTitle: String?, season: Int?, arcTitle: String?, isMovie: Bool) -> String {
        var parts = [displayTitle]
        if isMovie {
            if !displayTitle.contains("剧场版") && !displayTitle.contains("劇場版") {
                parts.insert("剧场版", at: 0)
            }
        } else if let season, season > 1 {
            parts.append("第\(season)季")
        } else if let arcTitle, !arcTitle.isEmpty {
            parts.append(arcTitle)
        }
        let primary = parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty {
            return primary
        }
        return originalTitle ?? displayTitle
    }

    private static func makeEpisodeLabel(episodeNumber: Double?, isSpecial: Bool, isMovie: Bool) -> String? {
        if isMovie {
            return "剧场版"
        }
        guard let episodeNumber else { return isSpecial ? "特别篇" : nil }
        let formatted = CinemaFormatting.episodeNumber(episodeNumber)
        if isSpecial {
            return episodeNumber > 0 ? "SP \(formatted)" : "特别篇"
        }
        return "第 \(formatted) 集"
    }

    private static func matchesRegex(_ pattern: String, in text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    private static func replacingRegex(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
