import AppKit
import AVFoundation
import Foundation
import SwiftUI

enum TranslateDirection: String, CaseIterable, Identifiable {
    case auto = "自动(中↔英)"
    case zhToEn = "中 → 英"
    case enToZh = "英 → 中"
    case zhToJa = "中 → 日"
    case zhToTw = "中 → 繁"

    var id: String { rawValue }
}

struct TranslationResult: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var sourceText: String
    var translatedText: String
    var sourceLang: String
    var targetLang: String
    var englishTerm: String
    var phoneticUS: String
    var phoneticUK: String
    var targetRomanization: String
    var dictMeanings: [String]
    var timestamp: Date = Date()
}

final class TranslateEngine: NSObject, ObservableObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    @Published var inputText: String = ""
    @Published var direction: TranslateDirection = .auto
    @Published var isTranslating: Bool = false
    @Published var isSpeaking: Bool = false
    @Published var speakingAccent: String = ""
    @Published var result: TranslationResult? = nil
    @Published var errorMessage: String = ""
    @Published var history: [TranslationResult] = []
    @Published var autoLogVocab: Bool = true {
        didSet { UserDefaults.standard.set(autoLogVocab, forKey: "sd_autoLogVocab") }
    }
    @Published var hasVocabNotion: Bool = false
    @Published var vocabURL: String = ""
    @Published var vocabStatusText: String = ""

    private var audioPlayer: AVAudioPlayer?
    private let synthesizer = AVSpeechSynthesizer()
    private var debounceWork: DispatchWorkItem?
    private var vocabSettleWork: DispatchWorkItem?
    private var currentRequestToken: UUID = UUID()
    private var lastLoggedResultID: UUID? = nil
    private var lastLoggedPageID: String? = nil
    private var vocabToken: String = ""
    private var vocabDBID: String = ""
    private let vocabQueue = DispatchQueue(label: "com.stboss.stagedeck.vocab", qos: .utility)
    private let historyKey = "sd_translate_history_v1"

    override init() {
        super.init()
        if UserDefaults.standard.object(forKey: "sd_autoLogVocab") != nil {
            self.autoLogVocab = UserDefaults.standard.bool(forKey: "sd_autoLogVocab")
        }
        synthesizer.delegate = self
        loadHistory()
        loadVocabConfig()
    }

    func loadVocabConfig() {
        let cfgPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/stagedeck/notion.json")
        guard let data = try? Data(contentsOf: cfgPath),
              let cfg = try? JSONDecoder().decode(NotionConfig.self, from: data),
              !cfg.token.isEmpty,
              let vdb = cfg.vocab_database_id, !vdb.isEmpty else {
            hasVocabNotion = false
            return
        }
        vocabToken = cfg.token
        vocabDBID = vdb
        vocabURL = cfg.vocab_database_url ?? "https://www.notion.so/\(vdb.replacingOccurrences(of: "-", with: ""))"
        hasVocabNotion = true
    }

    func openVocabInBrowser() {
        guard !vocabURL.isEmpty, let url = URL(string: vocabURL) else { return }
        NSWorkspace.shared.open(url)
    }

    private func loadHistory() {
        guard let data = UserDefaults.standard.data(forKey: historyKey),
              let items = try? JSONDecoder().decode([TranslationResult].self, from: data) else { return }
        history = items
        if result == nil, let first = items.first {
            result = first
        }
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(Array(history.prefix(15))) {
            UserDefaults.standard.set(data, forKey: historyKey)
        }
    }

    private func pushHistory(_ item: TranslationResult) {
        let newLow = item.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // If user is still typing a longer version of the previous entry from the last 15s (e.g. "are" -> "are you" -> "are you ok"), replace it cleanly!
        if let first = history.first {
            let oldLow = first.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if Date().timeIntervalSince(first.timestamp) < 15,
               (newLow.hasPrefix(oldLow) || oldLow.hasPrefix(newLow)) {
                history.removeFirst()
            }
        }
        history.removeAll { $0.sourceText.caseInsensitiveCompare(item.sourceText) == .orderedSame && $0.targetLang == item.targetLang }
        history.insert(item, at: 0)
        if history.count > 15 {
            history = Array(history.prefix(15))
        }
        saveHistory()
    }

    func containsChinese(_ s: String) -> Bool {
        for scalar in s.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value) {
                return true
            }
        }
        return false
    }

    func resolvedTargetLang(for text: String) -> String {
        switch direction {
        case .auto:
            return containsChinese(text) ? "en" : "zh-CN"
        case .zhToEn:
            return "en"
        case .enToZh:
            return "zh-CN"
        case .zhToJa:
            return "ja"
        case .zhToTw:
            return "zh-TW"
        }
    }

    func scheduleAutoTranslate() {
        debounceWork?.cancel()
        vocabSettleWork?.cancel()
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = ""
            vocabStatusText = ""
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.translateNow(autoSpeakEnglish: false, immediateVocabLog: false)
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    func pasteAndTranslate() {
        guard let str = NSPasteboard.general.string(forType: .string) else { return }
        let clean = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        inputText = clean
        translateNow(autoSpeakEnglish: true, immediateVocabLog: true)
    }

    func selectHistory(_ item: TranslationResult) {
        vocabSettleWork?.cancel()
        inputText = item.sourceText
        result = item
        errorMessage = ""
        vocabStatusText = ""
    }

    func clearInput() {
        debounceWork?.cancel()
        vocabSettleWork?.cancel()
        inputText = ""
        errorMessage = ""
        vocabStatusText = ""
    }

    func translateNow(autoSpeakEnglish: Bool = false, immediateVocabLog: Bool = true) {
        debounceWork?.cancel()
        vocabSettleWork?.cancel()
        let query = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        let targetLang = resolvedTargetLang(for: query)
        let reqToken = UUID()
        currentRequestToken = reqToken
        isTranslating = true
        errorMessage = ""
        vocabStatusText = ""

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let fetched = self.fetchGoogleDictChrome(query: query, targetLang: targetLang)
                ?? self.fetchGoogleClients5(query: query, targetLang: targetLang)
                ?? self.fetchMyMemory(query: query, targetLang: targetLang)

            DispatchQueue.main.async {
                guard self.currentRequestToken == reqToken else { return }
                self.isTranslating = false
                guard let res = fetched else {
                    self.errorMessage = "翻译请求失败，请检查网络或代理连接"
                    return
                }
                self.result = res
                self.pushHistory(res)

                // Enrich English IPA phonetics asynchronously (non-blocking)
                if !res.englishTerm.isEmpty {
                    self.enrichEnglishPhonetics(for: res, reqToken: reqToken)
                }

                if autoSpeakEnglish && !res.englishTerm.isEmpty && res.englishTerm.split(separator: " ").count <= 5 {
                    self.speak(text: res.englishTerm, accent: "us")
                }

                // Auto-record into Notion Vocabulary Book (with 2.2s anti-typo settle for typing)
                if self.autoLogVocab && self.hasVocabNotion {
                    let wordKey = self.canonicalVocabWord(for: res)
                    if wordKey.count >= 2 && wordKey.count <= 80 {
                        if immediateVocabLog {
                            // Wait 0.9s so IPA enrichment can finish first, then save!
                            let w = DispatchWorkItem { [weak self] in
                                guard let self = self, let cur = self.result, cur.id == res.id else { return }
                                self.saveResultToVocabNotion(cur, force: false)
                            }
                            self.vocabSettleWork = w
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: w)
                        } else {
                            let w = DispatchWorkItem { [weak self] in
                                guard let self = self, let cur = self.result, cur.id == res.id else { return }
                                self.saveResultToVocabNotion(cur, force: false)
                            }
                            self.vocabSettleWork = w
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: w)
                        }
                    }
                }
            }
        }
    }

    // Primary: Google Translate dict-chrome-ex (returns translation + IPA/pinyin + dictionary meanings)
    private func fetchGoogleDictChrome(query: String, targetLang: String) -> TranslationResult? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://translate.googleapis.com/translate_a/single?client=dict-chrome-ex&sl=auto&tl=\(targetLang)&dt=t&dt=rm&dt=bd&q=\(encoded)") else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")

        guard let data = syncData(for: req),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let segs = arr.first as? [Any] else {
            return nil
        }

        var translatedParts: [String] = []
        var targetRom = ""
        var sourceRom = ""

        for segAny in segs {
            guard let seg = segAny as? [Any] else { continue }
            if let t = seg.first as? String {
                translatedParts.append(t)
            } else {
                if seg.count > 2, let tr = seg[2] as? String, !tr.isEmpty {
                    targetRom = tr
                }
                if seg.count > 3, let sr = seg[3] as? String, !sr.isEmpty {
                    sourceRom = sr
                }
            }
        }

        let translated = translatedParts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !translated.isEmpty else { return nil }

        let srcLang = (arr.count > 2 ? (arr[2] as? String) : nil) ?? (containsChinese(query) ? "zh-CN" : "en")

        var dictMeanings: [String] = []
        if arr.count > 1, let bdList = arr[1] as? [Any] {
            for entryAny in bdList.prefix(4) {
                guard let entry = entryAny as? [Any],
                      let pos = entry.first as? String,
                      entry.count > 1,
                      let terms = entry[1] as? [String], !terms.isEmpty else { continue }
                let shortPos = abbreviatePOS(pos)
                dictMeanings.append("\(shortPos) \(terms.prefix(5).joined(separator: "、"))")
            }
        }

        let isSourceEnglish = srcLang.lowercased().hasPrefix("en") && !containsChinese(query)
        let isTargetEnglish = targetLang.lowercased().hasPrefix("en")
        let englishTerm = isSourceEnglish ? query : (isTargetEnglish ? translated : "")

        var usIPA = ""
        if isSourceEnglish && !sourceRom.isEmpty {
            usIPA = formatIPA(sourceRom)
        } else if isTargetEnglish && !targetRom.isEmpty {
            usIPA = formatIPA(targetRom)
        }

        return TranslationResult(
            sourceText: query,
            translatedText: translated,
            sourceLang: srcLang,
            targetLang: targetLang,
            englishTerm: englishTerm,
            phoneticUS: usIPA,
            phoneticUK: "",
            targetRomanization: targetRom,
            dictMeanings: dictMeanings
        )
    }

    // Fallback 2: clients5.google.com
    private func fetchGoogleClients5(query: String, targetLang: String) -> TranslationResult? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://clients5.google.com/translate_a/t?client=dict-chrome-ex&sl=auto&tl=\(targetLang)&q=\(encoded)") else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let data = syncData(for: req),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return nil }

        var translated = ""
        var srcLang = containsChinese(query) ? "zh-CN" : "en"
        if let firstArr = arr.first as? [Any], let t = firstArr.first as? String {
            translated = t
            if firstArr.count > 1, let sl = firstArr[1] as? String { srcLang = sl }
        } else if let t = arr.first as? String {
            translated = t
        }
        guard !translated.isEmpty else { return nil }

        let isSourceEnglish = srcLang.lowercased().hasPrefix("en") && !containsChinese(query)
        let isTargetEnglish = targetLang.lowercased().hasPrefix("en")
        let englishTerm = isSourceEnglish ? query : (isTargetEnglish ? translated : "")

        return TranslationResult(
            sourceText: query,
            translatedText: translated,
            sourceLang: srcLang,
            targetLang: targetLang,
            englishTerm: englishTerm,
            phoneticUS: "",
            phoneticUK: "",
            targetRomanization: "",
            dictMeanings: []
        )
    }

    // Fallback 3: MyMemory
    private func fetchMyMemory(query: String, targetLang: String) -> TranslationResult? {
        let srcLang = containsChinese(query) ? "zh-CN" : "en"
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let pair = "\(srcLang)|\(targetLang)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.mymemory.translated.net/get?q=\(encoded)&langpair=\(pair)") else {
            return nil
        }
        let req = URLRequest(url: url, timeoutInterval: 8)
        guard let data = syncData(for: req),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rd = dict["responseData"] as? [String: Any],
              let translated = rd["translatedText"] as? String,
              !translated.isEmpty else { return nil }

        let isSourceEnglish = srcLang == "en"
        let isTargetEnglish = targetLang.lowercased().hasPrefix("en")
        let englishTerm = isSourceEnglish ? query : (isTargetEnglish ? translated : "")

        return TranslationResult(
            sourceText: query,
            translatedText: translated,
            sourceLang: srcLang,
            targetLang: targetLang,
            englishTerm: englishTerm,
            phoneticUS: "",
            phoneticUK: "",
            targetRomanization: "",
            dictMeanings: []
        )
    }

    private func enrichEnglishPhonetics(for base: TranslationResult, reqToken: UUID) {
        let clean = base.englishTerm
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: .punctuationCharacters)
        let wordCount = clean.split(separator: " ").count
        guard wordCount >= 1 && wordCount <= 4 else { return }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            var foundUS = base.phoneticUS
            var foundUK = base.phoneticUK

            // Try Youdao JSON API first (fast, returns both usphone & ukphone even for multi-word phrases!)
            if let encoded = clean.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               let url = URL(string: "https://dict.youdao.com/jsonapi?q=\(encoded)") {
                var req = URLRequest(url: url, timeoutInterval: 5)
                req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
                if let data = self.syncData(for: req),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let ec = json["ec"] as? [String: Any],
                   let words = ec["word"] as? [[String: Any]],
                   let first = words.first {
                    if let usp = first["usphone"] as? String, !usp.isEmpty {
                        foundUS = self.formatIPA(usp)
                    }
                    if let ukp = first["ukphone"] as? String, !ukp.isEmpty {
                        foundUK = self.formatIPA(ukp)
                    }
                }
            }

            // If still missing and single word, try dictionaryapi.dev
            if foundUS.isEmpty && wordCount == 1,
               let encoded = clean.lowercased().addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
               let url = URL(string: "https://api.dictionaryapi.dev/api/v2/entries/en/\(encoded)") {
                var req = URLRequest(url: url, timeoutInterval: 5)
                req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
                if let data = self.syncData(for: req),
                   let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                   let first = arr.first {
                    if let ph = first["phonetic"] as? String, !ph.isEmpty {
                        foundUS = self.formatIPA(ph)
                    } else if let phs = first["phonetics"] as? [[String: Any]] {
                        for p in phs {
                            if let txt = p["text"] as? String, !txt.isEmpty {
                                foundUS = self.formatIPA(txt)
                                break
                            }
                        }
                    }
                }
            }

            guard foundUS != base.phoneticUS || foundUK != base.phoneticUK else { return }
            DispatchQueue.main.async {
                guard self.currentRequestToken == reqToken, var cur = self.result else { return }
                cur.phoneticUS = foundUS
                cur.phoneticUK = foundUK
                self.result = cur
                self.pushHistory(cur)
                // If already logged to Notion for this exact lookup, quietly patch updated IPA
                if self.lastLoggedResultID == cur.id, let pid = self.lastLoggedPageID {
                    self.patchVocabIPA(pageID: pid, result: cur)
                }
            }
        }
    }

    // MARK: - Notion Vocabulary Book (生词本自动收录 + 智能去重计数)

    func saveCurrentToVocabManually() {
        guard let cur = result else { return }
        vocabSettleWork?.cancel()
        saveResultToVocabNotion(cur, force: true)
    }

    private func canonicalVocabWord(for res: TranslationResult) -> String {
        if !res.englishTerm.isEmpty {
            return res.englishTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return res.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func buildVocabMeaning(for res: TranslationResult, wordKey: String) -> String {
        let base: String
        if wordKey.caseInsensitiveCompare(res.sourceText) == .orderedSame {
            base = res.translatedText
        } else {
            base = res.sourceText
        }
        if res.dictMeanings.isEmpty {
            return base
        }
        return "\(base) ｜ \(res.dictMeanings.prefix(3).joined(separator: "；"))"
    }

    private func buildVocabPhonetic(for res: TranslationResult) -> String {
        var parts: [String] = []
        if !res.phoneticUS.isEmpty { parts.append("美 \(res.phoneticUS)") }
        if !res.phoneticUK.isEmpty && res.phoneticUK != res.phoneticUS { parts.append("英 \(res.phoneticUK)") }
        if parts.isEmpty && !res.targetRomanization.isEmpty {
            parts.append(res.targetRomanization)
        }
        return parts.joined(separator: "  ")
    }

    private func vocabDirectionTag(for res: TranslationResult) -> String {
        if res.targetLang == "ja" { return "中→日" }
        if res.targetLang == "zh-TW" { return "中→繁" }
        if res.targetLang.lowercased().hasPrefix("en") { return "中→英" }
        return "英→中"
    }

    private func saveResultToVocabNotion(_ res: TranslationResult, force: Bool) {
        if !hasVocabNotion { loadVocabConfig() }
        guard hasVocabNotion, !vocabToken.isEmpty, !vocabDBID.isEmpty else { return }

        // Prevent duplicate count increment for the exact same lookup session unless user clicks manual save
        if !force && lastLoggedResultID == res.id { return }

        let wordKey = canonicalVocabWord(for: res)
        guard !wordKey.isEmpty else { return }
        let meaning = buildVocabMeaning(for: res, wordKey: wordKey)
        let ipa = buildVocabPhonetic(for: res)
        let dirTag = vocabDirectionTag(for: res)
        let nowISO = ISO8601DateFormatter().string(from: Date())
        let token = vocabToken
        let dbID = vocabDBID

        DispatchQueue.main.async {
            self.vocabStatusText = "入生词本..."
        }

        vocabQueue.async { [weak self] in
            guard let self = self else { return }

            // 1. Query existing row by exact word (deduplication)
            let queryBody: [String: Any] = [
                "page_size": 1,
                "filter": [
                    "property": "词语",
                    "title": ["equals": String(wordKey.prefix(180))]
                ]
            ]
            let queryResp = self.notionJSONRequest(method: "POST", path: "/v1/databases/\(dbID)/query", token: token, body: queryBody)
            if let existingList = queryResp?["results"] as? [[String: Any]],
               let existing = existingList.first,
               let pageID = existing["id"] as? String {
                let props = existing["properties"] as? [String: Any]
                let oldCount = Int((props?["查词次数"] as? [String: Any])?["number"] as? Double ?? 1)
                let newCount = oldCount + 1

                var patchProps: [String: Any] = [
                    "查词次数": ["number": newCount],
                    "最近查词时间": ["date": ["start": nowISO]]
                ]
                if !ipa.isEmpty {
                    patchProps["音标"] = ["rich_text": [["text": ["content": String(ipa.prefix(200))]]]]
                }
                if !meaning.isEmpty {
                    patchProps["释义"] = ["rich_text": [["text": ["content": String(meaning.prefix(1800))]]]]
                }

                if self.notionJSONRequest(method: "PATCH", path: "/v1/pages/\(pageID)", token: token, body: ["properties": patchProps]) != nil {
                    DispatchQueue.main.async {
                        self.lastLoggedResultID = res.id
                        self.lastLoggedPageID = pageID
                        if self.result?.id == res.id {
                            self.vocabStatusText = "📚 生词本 ×\(newCount)"
                        }
                    }
                }
                return
            }

            // 2. Create brand-new vocabulary entry
            var createProps: [String: Any] = [
                "词语": ["title": [["text": ["content": String(wordKey.prefix(180))]]]],
                "释义": ["rich_text": [["text": ["content": String(meaning.prefix(1800))]]]],
                "方向": ["select": ["name": dirTag]],
                "查词次数": ["number": 1],
                "最近查词时间": ["date": ["start": nowISO]],
                "掌握状态": ["select": ["name": "生词"]],
                "原文": ["rich_text": [["text": ["content": String(res.sourceText.prefix(500))]]]]
            ]
            if !ipa.isEmpty {
                createProps["音标"] = ["rich_text": [["text": ["content": String(ipa.prefix(200))]]]]
            }
            let createBody: [String: Any] = [
                "parent": ["database_id": dbID],
                "properties": createProps
            ]
            if let created = self.notionJSONRequest(method: "POST", path: "/v1/pages", token: token, body: createBody),
               let pageID = created["id"] as? String {
                DispatchQueue.main.async {
                    self.lastLoggedResultID = res.id
                    self.lastLoggedPageID = pageID
                    if self.result?.id == res.id {
                        self.vocabStatusText = "📚 已入生词本"
                    }
                }
            } else {
                DispatchQueue.main.async {
                    if self.result?.id == res.id {
                        self.vocabStatusText = ""
                    }
                }
            }
        }
    }

    private func patchVocabIPA(pageID: String, result res: TranslationResult) {
        guard hasVocabNotion, !vocabToken.isEmpty else { return }
        let ipa = buildVocabPhonetic(for: res)
        guard !ipa.isEmpty else { return }
        let token = vocabToken
        vocabQueue.async { [weak self] in
            let body: [String: Any] = [
                "properties": [
                    "音标": ["rich_text": [["text": ["content": String(ipa.prefix(200))]]]]
                ]
            ]
            _ = self?.notionJSONRequest(method: "PATCH", path: "/v1/pages/\(pageID)", token: token, body: body)
        }
    }

    private func notionJSONRequest(method: String, path: String, token: String, body: [String: Any]) -> [String: Any]? {
        guard let url = URL(string: "https://api.notion.com\(path)") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let data = syncData(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    // MARK: - Real Human Voice Pronunciation (Youdao US/UK MP3 -> Google TTS -> macOS Offline Fallback)

    func speak(text: String, accent: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        stopSpeaking()
        isSpeaking = true
        speakingAccent = accent

        // Keep TTS payload reasonable length
        let speakText = String(trimmed.prefix(240))

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            var audioData: Data? = nil

            if accent == "us" || accent == "uk" {
                let ydType = (accent == "uk") ? 1 : 2
                if let enc = speakText.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                   let url = URL(string: "https://dict.youdao.com/dictvoice?audio=\(enc)&type=\(ydType)") {
                    var req = URLRequest(url: url, timeoutInterval: 6)
                    req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
                    if let d = self.syncData(for: req), d.count > 800 {
                        audioData = d
                    }
                }
                if audioData == nil {
                    let tl = (accent == "uk") ? "en-GB" : "en-US"
                    audioData = self.fetchGoogleTTS(text: speakText, lang: tl)
                }
            } else {
                let tl = accent.isEmpty ? (self.containsChinese(speakText) ? "zh-CN" : "en-US") : accent
                audioData = self.fetchGoogleTTS(text: speakText, lang: tl)
            }

            DispatchQueue.main.async {
                if let mp3 = audioData {
                    do {
                        let player = try AVAudioPlayer(data: mp3)
                        player.delegate = self
                        player.prepareToPlay()
                        self.audioPlayer = player
                        if player.play() {
                            return
                        }
                    } catch {
                        // Fall through to native macOS TTS
                    }
                }
                // Guaranteed offline macOS native voice fallback
                let utt = AVSpeechUtterance(string: speakText)
                switch accent {
                case "uk": utt.voice = AVSpeechSynthesisVoice(language: "en-GB")
                case "us": utt.voice = AVSpeechSynthesisVoice(language: "en-US")
                case "ja": utt.voice = AVSpeechSynthesisVoice(language: "ja-JP")
                case "zh-TW": utt.voice = AVSpeechSynthesisVoice(language: "zh-TW")
                case "zh-CN", "zh": utt.voice = AVSpeechSynthesisVoice(language: "zh-CN")
                default:
                    utt.voice = AVSpeechSynthesisVoice(language: self.containsChinese(speakText) ? "zh-CN" : "en-US")
                }
                utt.rate = AVSpeechUtteranceDefaultSpeechRate * 0.96
                self.synthesizer.speak(utt)
            }
        }
    }

    func stopSpeaking() {
        audioPlayer?.stop()
        audioPlayer = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
        speakingAccent = ""
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            self.isSpeaking = false
            self.speakingAccent = ""
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async {
            self.isSpeaking = false
            self.speakingAccent = ""
        }
    }

    private func fetchGoogleTTS(text: String, lang: String) -> Data? {
        guard let enc = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://translate.google.com/translate_tts?ie=UTF-8&client=tw-ob&tl=\(lang)&q=\(enc)") else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        if let d = syncData(for: req), d.count > 800 {
            return d
        }
        return nil
    }

    private func syncData(for request: URLRequest) -> Data? {
        let sem = DispatchSemaphore(value: 0)
        var resultData: Data? = nil
        let task = URLSession.shared.dataTask(with: request) { data, resp, _ in
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                resultData = data
            }
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 9)
        return resultData
    }

    private func formatIPA(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if s.hasPrefix("/") && s.hasSuffix("/") { return s }
        return "/\(s.trimmingCharacters(in: CharacterSet(charactersIn: "/[]")))/"
    }

    private func abbreviatePOS(_ pos: String) -> String {
        switch pos.lowercased() {
        case "noun": return "n."
        case "verb": return "v."
        case "adjective": return "adj."
        case "adverb": return "adv."
        case "preposition": return "prep."
        case "conjunction": return "conj."
        case "pronoun": return "pron."
        case "interjection": return "int."
        default: return pos
        }
    }
}
