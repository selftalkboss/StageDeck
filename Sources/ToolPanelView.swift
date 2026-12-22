import AppKit
import SwiftUI

enum ToolTab: String, CaseIterable, Identifiable {
    case translate = "翻译"
    case todo = "待办"
    case notes = "记事夹"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .translate: return "character.book.closed.fill"
        case .todo: return "checkmark.circle.fill"
        case .notes: return "note.text"
        }
    }
}

enum StageDeckFocusHelper {
    /// Activates the StageDeck panel strictly when the user clicks a text input so Chinese/English IME works natively.
    static func activateForTyping() {
        NSApp.activate(ignoringOtherApps: true)
        if let panel = NSApp.windows.first(where: { $0 is StageDeckPanel }) {
            panel.makeKeyAndOrderFront(nil)
        }
    }
}

struct ToolPanelView: View {
    @ObservedObject var translateEngine: TranslateEngine
    @ObservedObject var notionEngine: NotionSyncEngine
    @Binding var selectedTab: ToolTab

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Segmented Tab Bar
            HStack(spacing: 4) {
                ForEach(ToolTab.allCases) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(tab.rawValue)
                                .font(.system(size: 11.5, weight: selectedTab == tab ? .bold : .medium))
                            if tab == .todo {
                                let openCount = notionEngine.todos.filter { !$0.isDone }.count
                                if openCount > 0 {
                                    Text("\(openCount)")
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 0.5)
                                        .background(Color.blue.opacity(0.35))
                                        .cornerRadius(4)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            selectedTab == tab
                            ? Color.white.opacity(0.16)
                            : Color.white.opacity(0.04)
                        )
                        .foregroundColor(selectedTab == tab ? .white : .white.opacity(0.65))
                        .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 6)

            Divider().background(Color.white.opacity(0.12))

            // Active Tab Body
            Group {
                switch selectedTab {
                case .translate:
                    TranslateTabView(engine: translateEngine)
                case .todo:
                    TodoTabView(engine: notionEngine)
                case .notes:
                    NotesTabView(engine: notionEngine)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Color.black.opacity(0.24))
    }
}

// MARK: - Tab 1: Google Translate + IPA Phonetics + Voice Playback

struct TranslateTabView: View {
    @ObservedObject var engine: TranslateEngine
    @State private var copiedToast = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Controls row: Direction menu + Paste & Translate + Clear
            HStack(spacing: 6) {
                Menu {
                    ForEach(TranslateDirection.allCases) { dir in
                        Button(dir.rawValue) {
                            engine.direction = dir
                            if !engine.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                engine.translateNow(autoSpeakEnglish: false)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(engine.direction.rawValue)
                            .font(.system(size: 10.5, weight: .semibold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(Color.white.opacity(0.10))
                    .foregroundColor(Color(red: 0.45, green: 0.82, blue: 1.0))
                    .cornerRadius(5)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    engine.pasteAndTranslate()
                } label: {
                    Label("粘贴即翻", systemImage: "doc.on.clipboard")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(Color.blue.opacity(0.28))
                        .foregroundColor(.white.opacity(0.92))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)

                Spacer()

                if engine.hasVocabNotion {
                    Button {
                        engine.autoLogVocab.toggle()
                    } label: {
                        HStack(spacing: 3) {
                            Circle()
                                .fill(engine.autoLogVocab ? Color.green : Color.white.opacity(0.3))
                                .frame(width: 5.5, height: 5.5)
                            Text("记生词")
                                .font(.system(size: 9.5, weight: .medium))
                        }
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.08))
                        .foregroundColor(engine.autoLogVocab ? .white.opacity(0.88) : .white.opacity(0.45))
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                    .help("自动把查过的词语收录到 Notion 生词本")

                    Button {
                        engine.openVocabInBrowser()
                    } label: {
                        Text("生词本↗")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.10))
                            .foregroundColor(Color(red: 0.98, green: 0.80, blue: 0.35))
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                    .help("在浏览器打开 Notion 总裁生词本")
                }

                if !engine.inputText.isEmpty {
                    Button {
                        engine.clearInput()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                }
            }

            // Input Box
            HStack(spacing: 6) {
                TextField("输入单词或句子，回车翻译并读音...", text: $engine.inputText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.09))
                    .cornerRadius(7)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(Color.white.opacity(0.18), lineWidth: 1)
                    )
                    .simultaneousGesture(TapGesture().onEnded {
                        StageDeckFocusHelper.activateForTyping()
                    })
                    .onChange(of: engine.inputText) { _ in
                        engine.scheduleAutoTranslate()
                    }
                    .onSubmit {
                        engine.translateNow(autoSpeakEnglish: true)
                    }

                Button {
                    engine.translateNow(autoSpeakEnglish: true)
                } label: {
                    Group {
                        if engine.isTranslating {
                            ProgressView()
                                .scaleEffect(0.55)
                                .frame(width: 14, height: 14)
                        } else {
                            Text("译")
                                .font(.system(size: 11.5, weight: .bold))
                        }
                    }
                    .frame(width: 30, height: 28)
                    .background(Color(red: 0.22, green: 0.56, blue: 0.96))
                    .foregroundColor(.white)
                    .cornerRadius(7)
                }
                .buttonStyle(.plain)
            }

            if !engine.errorMessage.isEmpty {
                Text(engine.errorMessage)
                    .font(.system(size: 11))
                    .foregroundColor(.orange)
            }

            // Translation Result Area
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 7) {
                    if let res = engine.result {
                        VStack(alignment: .leading, spacing: 6) {
                            // Translated Text + Copy
                            HStack(alignment: .top, spacing: 6) {
                                Text(res.translatedText)
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundColor(.white)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                HStack(spacing: 4) {
                                    if engine.hasVocabNotion {
                                        if !engine.vocabStatusText.isEmpty {
                                            Text(engine.vocabStatusText)
                                                .font(.system(size: 9.5, weight: .medium))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 3)
                                                .background(Color.yellow.opacity(0.18))
                                                .foregroundColor(Color(red: 0.98, green: 0.84, blue: 0.42))
                                                .cornerRadius(4)
                                        } else {
                                            Button {
                                                engine.saveCurrentToVocabManually()
                                            } label: {
                                                Text("+生词本")
                                                    .font(.system(size: 9.5, weight: .medium))
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 3)
                                                    .background(Color.white.opacity(0.10))
                                                    .foregroundColor(Color(red: 0.98, green: 0.84, blue: 0.42))
                                                    .cornerRadius(4)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }

                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(res.translatedText, forType: .string)
                                        copiedToast = true
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedToast = false }
                                    } label: {
                                        Text(copiedToast ? "已复制" : "复制")
                                            .font(.system(size: 10, weight: .medium))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 3)
                                            .background(Color.white.opacity(0.12))
                                            .foregroundColor(copiedToast ? .green : .white.opacity(0.85))
                                            .cornerRadius(4)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            // Phonetics & Voice Playback Strip
                            if !res.englishTerm.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        // US Accent Button + IPA
                                        Button {
                                            engine.speak(text: res.englishTerm, accent: "us")
                                        } label: {
                                            HStack(spacing: 4) {
                                                Image(systemName: engine.isSpeaking && engine.speakingAccent == "us" ? "speaker.wave.3.fill" : "speaker.wave.2.fill")
                                                    .font(.system(size: 10))
                                                Text(res.phoneticUS.isEmpty ? "美音朗读" : "美 \(res.phoneticUS)")
                                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                                    .lineLimit(1)
                                            }
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3.5)
                                            .background(Color(red: 0.20, green: 0.62, blue: 0.95).opacity(0.26))
                                            .foregroundColor(Color(red: 0.62, green: 0.88, blue: 1.0))
                                            .cornerRadius(5)
                                        }
                                        .buttonStyle(.plain)

                                        // UK Accent Button + IPA
                                        Button {
                                            engine.speak(text: res.englishTerm, accent: "uk")
                                        } label: {
                                            HStack(spacing: 4) {
                                                Image(systemName: engine.isSpeaking && engine.speakingAccent == "uk" ? "speaker.wave.3.fill" : "speaker.wave.2.fill")
                                                    .font(.system(size: 10))
                                                Text(res.phoneticUK.isEmpty ? "英音" : "英 \(res.phoneticUK)")
                                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                                    .lineLimit(1)
                                            }
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3.5)
                                            .background(Color(red: 0.56, green: 0.44, blue: 0.96).opacity(0.24))
                                            .foregroundColor(Color(red: 0.82, green: 0.76, blue: 1.0))
                                            .cornerRadius(5)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            } else {
                                // Non-English target (e.g. Japanese / Traditional Chinese)
                                HStack(spacing: 6) {
                                    if !res.targetRomanization.isEmpty {
                                        Text(res.targetRomanization)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(Color(red: 0.62, green: 0.88, blue: 1.0))
                                            .lineLimit(2)
                                    }
                                    Button {
                                        engine.speak(text: res.translatedText, accent: res.targetLang)
                                    } label: {
                                        HStack(spacing: 3) {
                                            Image(systemName: "speaker.wave.2.fill")
                                                .font(.system(size: 10))
                                            Text("朗读译文")
                                                .font(.system(size: 10.5, weight: .medium))
                                        }
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3.5)
                                        .background(Color.green.opacity(0.24))
                                        .foregroundColor(Color(red: 0.55, green: 0.95, blue: 0.72))
                                        .cornerRadius(5)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            // Dictionary meanings (if single word / phrase)
                            if !res.dictMeanings.isEmpty {
                                VStack(alignment: .leading, spacing: 2.5) {
                                    ForEach(res.dictMeanings, id: \.self) { line in
                                        Text(line)
                                            .font(.system(size: 11))
                                            .foregroundColor(.white.opacity(0.76))
                                            .lineLimit(2)
                                    }
                                }
                                .padding(.top, 2)
                            }
                        }
                        .padding(9)
                        .background(Color.white.opacity(0.06))
                        .cornerRadius(8)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.white.opacity(0.10), lineWidth: 1)
                        )
                    } else {
                        Text("输入任意英文或中文词句，自动谷歌翻译，附带美/英音标与真人语音朗读。")
                            .font(.system(size: 11.5))
                            .foregroundColor(.white.opacity(0.45))
                            .padding(.top, 8)
                    }

                    // Recent History Chips
                    if !engine.history.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("最近查词")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.white.opacity(0.45))
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 5)], alignment: .leading, spacing: 5) {
                                ForEach(engine.history.prefix(8)) { h in
                                    Button {
                                        engine.selectHistory(h)
                                        if !h.englishTerm.isEmpty {
                                            engine.speak(text: h.englishTerm, accent: "us")
                                        }
                                    } label: {
                                        Text(h.sourceText)
                                            .font(.system(size: 10.5))
                                            .lineLimit(1)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 3)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(Color.white.opacity(0.07))
                                            .foregroundColor(.white.opacity(0.8))
                                            .cornerRadius(5)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                }
            }
        }
        .padding(8)
    }
}

// MARK: - Tab 2: Notion-Synced To-Do List

struct TodoTabView: View {
    @ObservedObject var engine: NotionSyncEngine
    @State private var draftTitle: String = ""
    @State private var draftPriority: String = "中"
    @State private var hideCompleted: Bool = false

    private var visibleTodos: [DeckItem] {
        hideCompleted ? engine.todos.filter { !$0.isDone } : engine.todos
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Sync status bar
            HStack(spacing: 6) {
                Circle()
                    .fill(engine.isConfigured ? Color.green : Color.orange)
                    .frame(width: 6, height: 6)
                Text(engine.syncStatusText)
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.65))
                    .lineLimit(1)

                Spacer()

                Button {
                    hideCompleted.toggle()
                } label: {
                    Text(hideCompleted ? "显示全部" : "藏已完成")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.65))
                }
                .buttonStyle(.plain)

                Button {
                    engine.syncFromNotion()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.8))
                }
                .buttonStyle(.plain)
                .help("立即与 Notion 双向同步")

                if engine.isConfigured {
                    Button {
                        engine.openNotionInBrowser()
                    } label: {
                        Text("Notion↗")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.10))
                            .foregroundColor(Color(red: 0.52, green: 0.84, blue: 1.0))
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }
            }

            // Quick Add Row
            HStack(spacing: 5) {
                Button {
                    switch draftPriority {
                    case "高": draftPriority = "中"
                    case "中": draftPriority = "低"
                    default: draftPriority = "高"
                    }
                } label: {
                    Text(draftPriority)
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 22, height: 26)
                        .background(priorityColor(draftPriority).opacity(0.28))
                        .foregroundColor(priorityColor(draftPriority))
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .help("切换优先级（高/中/低）")

                TextField("添加待办，回车即同步 Notion...", text: $draftTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5.5)
                    .background(Color.white.opacity(0.09))
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.white.opacity(0.16), lineWidth: 1)
                    )
                    .simultaneousGesture(TapGesture().onEnded {
                        StageDeckFocusHelper.activateForTyping()
                    })
                    .onSubmit {
                        submitTodo()
                    }

                Button {
                    submitTodo()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11.5, weight: .bold))
                        .frame(width: 26, height: 26)
                        .background(Color(red: 0.20, green: 0.72, blue: 0.52))
                        .foregroundColor(.white)
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
            }

            // Todo Items List
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 5) {
                    if visibleTodos.isEmpty {
                        Text("暂无待办，在上方输入回车即可自动写入 Notion。")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.42))
                            .padding(.top, 10)
                    } else {
                        ForEach(visibleTodos) { item in
                            TodoRowView(
                                item: item,
                                priorityColor: priorityColor(item.priority),
                                onToggle: { engine.toggleTodo(item) },
                                onCyclePriority: { engine.cyclePriority(item) },
                                onDelete: { engine.deleteItem(item) }
                            )
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(8)
    }

    private func submitTodo() {
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        engine.addTodo(title: trimmed, priority: draftPriority)
        draftTitle = ""
    }

    private func priorityColor(_ p: String) -> Color {
        switch p {
        case "高": return Color(red: 1.0, green: 0.42, blue: 0.42)
        case "中": return Color(red: 1.0, green: 0.74, blue: 0.28)
        default: return Color.white.opacity(0.55)
        }
    }
}

struct TodoRowView: View {
    let item: DeckItem
    let priorityColor: Color
    let onToggle: () -> Void
    let onCyclePriority: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Button(action: onToggle) {
                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundColor(item.isDone ? Color.green : Color.white.opacity(0.55))
            }
            .buttonStyle(.plain)

            Button(action: onCyclePriority) {
                Circle()
                    .fill(priorityColor)
                    .frame(width: 7, height: 7)
            }
            .buttonStyle(.plain)
            .help("点击切换优先级")

            Text(item.title)
                .font(.system(size: 12))
                .strikethrough(item.isDone, color: .white.opacity(0.4))
                .foregroundColor(item.isDone ? .white.opacity(0.42) : .white.opacity(0.92))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onTapGesture { onToggle() }

            if hovering {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                        .foregroundColor(.red.opacity(0.75))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.white.opacity(hovering ? 0.09 : 0.05))
        .cornerRadius(7)
        .onHover { hovering = $0 }
    }
}

// MARK: - Tab 3: Notion-Synced Quick Notes (记事夹)

struct NotesTabView: View {
    @ObservedObject var engine: NotionSyncEngine
    @State private var draftTitle: String = ""
    @State private var draftDetail: String = ""
    @State private var showComposer: Bool = false
    @State private var copiedID: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Top controls
            HStack(spacing: 6) {
                Button {
                    showComposer.toggle()
                    if showComposer {
                        StageDeckFocusHelper.activateForTyping()
                    }
                } label: {
                    Label(showComposer ? "收起新建" : "新建记事", systemImage: showComposer ? "chevron.up" : "square.and.pencil")
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.54, green: 0.40, blue: 0.96).opacity(0.35))
                        .foregroundColor(.white)
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)

                Button {
                    if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !clip.isEmpty {
                        let firstLine = clip.components(separatedBy: .newlines).first ?? clip
                        let title = String(firstLine.prefix(26))
                        engine.addNote(title: title, detail: clip)
                    }
                } label: {
                    Label("存剪贴板", systemImage: "doc.on.clipboard")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.09))
                        .foregroundColor(.white.opacity(0.88))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .help("一键把当前剪贴板存成记事并同步到 Notion")

                Spacer()

                Button {
                    engine.syncFromNotion()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.8))
                }
                .buttonStyle(.plain)

                if engine.isConfigured {
                    Button {
                        engine.openNotionInBrowser()
                    } label: {
                        Text("Notion↗")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.10))
                            .foregroundColor(Color(red: 0.52, green: 0.84, blue: 1.0))
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }
            }

            if showComposer {
                VStack(alignment: .leading, spacing: 5) {
                    TextField("标题（可留空自动截取）", text: $draftTitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.09))
                        .cornerRadius(6)
                        .simultaneousGesture(TapGesture().onEnded {
                            StageDeckFocusHelper.activateForTyping()
                        })

                    ZStack(alignment: .topLeading) {
                        if draftDetail.isEmpty {
                            Text("输入灵感、临时文本、链接或备忘...")
                                .font(.system(size: 11))
                                .foregroundColor(.white.opacity(0.35))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                        TextEditor(text: $draftDetail)
                            .font(.system(size: 11.5))
                            .foregroundColor(.white)
                            .scrollContentBackground(.hidden)
                            .frame(height: 66)
                            .padding(3)
                            .simultaneousGesture(TapGesture().onEnded {
                                StageDeckFocusHelper.activateForTyping()
                            })
                    }
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.white.opacity(0.14), lineWidth: 1)
                    )

                    HStack {
                        Spacer()
                        Button {
                            engine.addNote(title: draftTitle, detail: draftDetail)
                            draftTitle = ""
                            draftDetail = ""
                            showComposer = false
                        } label: {
                            Text("保存并同步 Notion")
                                .font(.system(size: 10.5, weight: .bold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4.5)
                                .background(Color(red: 0.54, green: 0.40, blue: 0.96))
                                .foregroundColor(.white)
                                .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(7)
                .background(Color.white.opacity(0.05))
                .cornerRadius(8)
            }

            // Notes Cards List
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if engine.notes.isEmpty {
                        Text("记事夹为空。点「新建记事」或「存剪贴板」即可秒存并同步 Notion。")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.42))
                            .padding(.top, 10)
                    } else {
                        ForEach(engine.notes) { note in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(note.title)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundColor(.white.opacity(0.94))
                                        .lineLimit(1)
                                    Spacer()
                                    Button {
                                        let payload = note.detail.isEmpty ? note.title : note.detail
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(payload, forType: .string)
                                        copiedID = note.id
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                            if copiedID == note.id { copiedID = nil }
                                        }
                                    } label: {
                                        Text(copiedID == note.id ? "已复制" : "复制")
                                            .font(.system(size: 9.5, weight: .medium))
                                            .foregroundColor(copiedID == note.id ? .green : .white.opacity(0.65))
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        engine.deleteItem(note)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 10))
                                            .foregroundColor(.red.opacity(0.7))
                                    }
                                    .buttonStyle(.plain)
                                }
                                if !note.detail.isEmpty && note.detail != note.title {
                                    Text(note.detail)
                                        .font(.system(size: 10.5))
                                        .foregroundColor(.white.opacity(0.68))
                                        .lineLimit(3)
                                }
                            }
                            .padding(8)
                            .background(Color.white.opacity(0.06))
                            .cornerRadius(7)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(Color.white.opacity(0.09), lineWidth: 1)
                            )
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(8)
    }
}
