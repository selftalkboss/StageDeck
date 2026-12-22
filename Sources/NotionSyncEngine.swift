import AppKit
import Foundation
import SwiftUI

enum DeckItemKind: String, Codable, CaseIterable {
    case todo = "待办"
    case note = "记事"
}

struct DeckItem: Identifiable, Codable, Equatable {
    var id: String
    var notionPageID: String?
    var kind: DeckItemKind
    var title: String
    var detail: String
    var isDone: Bool
    var priority: String // "高" | "中" | "低"
    var updatedAt: Date
}

struct NotionConfig: Codable {
    var token: String
    var database_id: String
    var database_url: String?
    var vocab_database_id: String?
    var vocab_database_url: String?
}

final class NotionSyncEngine: ObservableObject {
    @Published var items: [DeckItem] = []
    @Published var isSyncing: Bool = false
    @Published var isConfigured: Bool = false
    @Published var syncStatusText: String = "本地模式"
    @Published var lastSyncTime: Date? = nil
    @Published var databaseURL: String = ""

    private var config: NotionConfig? = nil
    private var syncTimer: Timer?
    private let configDir: URL
    private let configFile: URL
    private let localCacheFile: URL
    private let queue = DispatchQueue(label: "com.stboss.stagedeck.notion", qos: .utility)

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.configDir = home.appendingPathComponent(".config/stagedeck", isDirectory: true)
        self.configFile = configDir.appendingPathComponent("notion.json")
        self.localCacheFile = configDir.appendingPathComponent("local_items.json")

        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        loadLocalCache()
        loadNotionConfig()

        if isConfigured {
            syncFromNotion()
            startPeriodicSync()
        }
    }

    var todos: [DeckItem] {
        items
            .filter { $0.kind == .todo }
            .sorted { a, b in
                if a.isDone != b.isDone { return !a.isDone }
                let pa = priorityRank(a.priority)
                let pb = priorityRank(b.priority)
                if pa != pb { return pa < pb }
                return a.updatedAt > b.updatedAt
            }
    }

    var notes: [DeckItem] {
        items
            .filter { $0.kind == .note }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private func priorityRank(_ p: String) -> Int {
        switch p {
        case "高": return 0
        case "中": return 1
        default: return 2
        }
    }

    func loadNotionConfig() {
        guard FileManager.default.fileExists(atPath: configFile.path),
              let data = try? Data(contentsOf: configFile),
              let cfg = try? JSONDecoder().decode(NotionConfig.self, from: data),
              !cfg.token.isEmpty, !cfg.database_id.isEmpty else {
            isConfigured = false
            syncStatusText = "仅本地（未配 Notion）"
            return
        }
        config = cfg
        isConfigured = true
        databaseURL = cfg.database_url ?? "https://www.notion.so/\(cfg.database_id.replacingOccurrences(of: "-", with: ""))"
        syncStatusText = "Notion 已连接"
    }

    private func loadLocalCache() {
        guard let data = try? Data(contentsOf: localCacheFile) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let cached = try? dec.decode([DeckItem].self, from: data) {
            items = cached
        }
    }

    private func saveLocalCache() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        if let data = try? enc.encode(items) {
            try? data.write(to: localCacheFile, options: .atomic)
        }
    }

    private func startPeriodicSync() {
        syncTimer?.invalidate()
        syncTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.syncFromNotion(silent: true)
        }
    }

    func openNotionInBrowser() {
        guard !databaseURL.isEmpty, let url = URL(string: databaseURL) else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - CRUD Operations (Optimistic Local + Async Notion Push)

    func addTodo(title: String, priority: String = "中") {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let newItem = DeckItem(
            id: UUID().uuidString,
            notionPageID: nil,
            kind: .todo,
            title: clean,
            detail: "",
            isDone: false,
            priority: priority,
            updatedAt: Date()
        )
        items.insert(newItem, at: 0)
        saveLocalCache()
        pushNewItemToNotion(newItem)
    }

    func addNote(title: String, detail: String) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDetail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty || !cleanDetail.isEmpty else { return }
        let finalTitle = cleanTitle.isEmpty ? String(cleanDetail.prefix(24)) : cleanTitle
        let newItem = DeckItem(
            id: UUID().uuidString,
            notionPageID: nil,
            kind: .note,
            title: finalTitle,
            detail: cleanDetail,
            isDone: false,
            priority: "中",
            updatedAt: Date()
        )
        items.insert(newItem, at: 0)
        saveLocalCache()
        pushNewItemToNotion(newItem)
    }

    func toggleTodo(_ item: DeckItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[idx].isDone.toggle()
        items[idx].updatedAt = Date()
        let updated = items[idx]
        saveLocalCache()

        guard let cfg = config, let pageID = updated.notionPageID else { return }
        queue.async { [weak self] in
            let body: [String: Any] = [
                "properties": [
                    "完成": ["checkbox": updated.isDone]
                ]
            ]
            _ = self?.notionRequest(method: "PATCH", path: "/v1/pages/\(pageID)", token: cfg.token, body: body)
        }
    }

    func cyclePriority(_ item: DeckItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let nextP: String
        switch items[idx].priority {
        case "高": nextP = "中"
        case "中": nextP = "低"
        default: nextP = "高"
        }
        items[idx].priority = nextP
        items[idx].updatedAt = Date()
        let updated = items[idx]
        saveLocalCache()

        guard let cfg = config, let pageID = updated.notionPageID else { return }
        queue.async { [weak self] in
            let body: [String: Any] = [
                "properties": [
                    "优先级": ["select": ["name": nextP]]
                ]
            ]
            _ = self?.notionRequest(method: "PATCH", path: "/v1/pages/\(pageID)", token: cfg.token, body: body)
        }
    }

    func updateNote(_ item: DeckItem, title: String, detail: String) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        items[idx].title = cleanTitle.isEmpty ? "无标题记事" : cleanTitle
        items[idx].detail = detail
        items[idx].updatedAt = Date()
        let updated = items[idx]
        saveLocalCache()

        guard let cfg = config, let pageID = updated.notionPageID else { return }
        queue.async { [weak self] in
            let body: [String: Any] = [
                "properties": [
                    "内容": ["title": [["text": ["content": String(updated.title.prefix(1900))]]]],
                    "详情": ["rich_text": updated.detail.isEmpty ? [] : [["text": ["content": String(updated.detail.prefix(1900))]]]]
                ]
            ]
            _ = self?.notionRequest(method: "PATCH", path: "/v1/pages/\(pageID)", token: cfg.token, body: body)
        }
    }

    func deleteItem(_ item: DeckItem) {
        items.removeAll { $0.id == item.id }
        saveLocalCache()

        guard let cfg = config, let pageID = item.notionPageID else { return }
        queue.async { [weak self] in
            let body: [String: Any] = ["archived": true]
            _ = self?.notionRequest(method: "PATCH", path: "/v1/pages/\(pageID)", token: cfg.token, body: body)
        }
    }

    // MARK: - Notion Bidirectional Sync

    private func pushNewItemToNotion(_ item: DeckItem) {
        guard let cfg = config else { return }
        queue.async { [weak self] in
            guard let self = self else { return }
            var props: [String: Any] = [
                "内容": ["title": [["text": ["content": String(item.title.prefix(1900))]]]],
                "完成": ["checkbox": item.isDone],
                "类型": ["select": ["name": item.kind.rawValue]],
                "优先级": ["select": ["name": item.priority]]
            ]
            if !item.detail.isEmpty {
                props["详情"] = ["rich_text": [["text": ["content": String(item.detail.prefix(1900))]]]]
            }
            let payload: [String: Any] = [
                "parent": ["database_id": cfg.database_id],
                "properties": props
            ]
            if let resp = self.notionRequest(method: "POST", path: "/v1/pages", token: cfg.token, body: payload),
               let pageID = resp["id"] as? String {
                DispatchQueue.main.async {
                    if let idx = self.items.firstIndex(where: { $0.id == item.id }) {
                        self.items[idx].notionPageID = pageID
                        self.saveLocalCache()
                    }
                    self.lastSyncTime = Date()
                    self.syncStatusText = "已同步 Notion"
                }
            }
        }
    }

    func syncFromNotion(silent: Bool = false) {
        if config == nil {
            loadNotionConfig()
        }
        guard let cfg = config else { return }

        DispatchQueue.main.async {
            if !silent {
                self.isSyncing = true
                self.syncStatusText = "同步中..."
            }
        }

        let unsyncedLocals = items.filter { $0.notionPageID == nil }

        queue.async { [weak self] in
            guard let self = self else { return }

            // First push any locally created unsynced items up to Notion
            for local in unsyncedLocals {
                var props: [String: Any] = [
                    "内容": ["title": [["text": ["content": String(local.title.prefix(1900))]]]],
                    "完成": ["checkbox": local.isDone],
                    "类型": ["select": ["name": local.kind.rawValue]],
                    "优先级": ["select": ["name": local.priority]]
                ]
                if !local.detail.isEmpty {
                    props["详情"] = ["rich_text": [["text": ["content": String(local.detail.prefix(1900))]]]]
                }
                let payload: [String: Any] = [
                    "parent": ["database_id": cfg.database_id],
                    "properties": props
                ]
                _ = self.notionRequest(method: "POST", path: "/v1/pages", token: cfg.token, body: payload)
            }

            // Pull latest pages from Notion database
            let queryPayload: [String: Any] = [
                "page_size": 80,
                "sorts": [
                    ["timestamp": "last_edited_time", "direction": "descending"]
                ]
            ]
            guard let resp = self.notionRequest(method: "POST", path: "/v1/databases/\(cfg.database_id)/query", token: cfg.token, body: queryPayload),
                  let results = resp["results"] as? [[String: Any]] else {
                DispatchQueue.main.async {
                    self.isSyncing = false
                    self.syncStatusText = "同步失败（保留本地）"
                }
                return
            }

            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let isoFallback = ISO8601DateFormatter()

            var remoteItems: [DeckItem] = []
            for page in results {
                if (page["archived"] as? Bool) == true { continue }
                guard let pid = page["id"] as? String,
                      let props = page["properties"] as? [String: Any] else { continue }

                // Extract title from "内容" or first title property
                var titleText = ""
                if let titleProp = props["内容"] as? [String: Any],
                   let arr = titleProp["title"] as? [[String: Any]] {
                    titleText = arr.compactMap { $0["plain_text"] as? String }.joined()
                } else {
                    for (_, v) in props {
                        if let dict = v as? [String: Any], (dict["type"] as? String) == "title",
                           let arr = dict["title"] as? [[String: Any]] {
                            titleText = arr.compactMap { $0["plain_text"] as? String }.joined()
                            break
                        }
                    }
                }
                if titleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }

                let isDone = (props["完成"] as? [String: Any])?["checkbox"] as? Bool ?? false
                let kindRaw = ((props["类型"] as? [String: Any])?["select"] as? [String: Any])?["name"] as? String ?? "待办"
                let kind: DeckItemKind = (kindRaw == "记事" || kindRaw == "灵感") ? .note : .todo
                let prio = ((props["优先级"] as? [String: Any])?["select"] as? [String: Any])?["name"] as? String ?? "中"

                var detailText = ""
                if let richProp = props["详情"] as? [String: Any],
                   let arr = richProp["rich_text"] as? [[String: Any]] {
                    detailText = arr.compactMap { $0["plain_text"] as? String }.joined()
                }

                let editedStr = page["last_edited_time"] as? String ?? ""
                let editedDate = iso.date(from: editedStr) ?? isoFallback.date(from: editedStr) ?? Date()

                remoteItems.append(DeckItem(
                    id: pid,
                    notionPageID: pid,
                    kind: kind,
                    title: titleText,
                    detail: detailText,
                    isDone: isDone,
                    priority: prio,
                    updatedAt: editedDate
                ))
            }

            DispatchQueue.main.async {
                self.items = remoteItems
                self.saveLocalCache()
                self.isSyncing = false
                self.lastSyncTime = Date()
                let df = DateFormatter()
                df.dateFormat = "HH:mm"
                self.syncStatusText = "Notion \(df.string(from: Date()))"
            }
        }
    }

    private func notionRequest(method: String, path: String, token: String, body: [String: Any]?) -> [String: Any]? {
        guard let url = URL(string: "https://api.notion.com\(path)") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body = body {
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }

        let sem = DispatchSemaphore(value: 0)
        var parsed: [String: Any]? = nil
        let task = URLSession.shared.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let d = data,
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                parsed = obj
            }
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 14)
        return parsed
    }
}
