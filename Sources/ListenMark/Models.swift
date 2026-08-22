import Foundation

/// A toolbar action — built-in or user-defined. LLM actions carry a system
/// prompt; `read` (needsLLM == false) just speaks the original text.
struct ActionDef: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var icon: String
    var enabled: Bool
    var isBuiltin: Bool
    var needsLLM: Bool
    var prompt: String
    var hotKeyCode: Int?
    var hotKeyMods: Int?
    var hotKeyDisplay: String?

    init(id: String, name: String, icon: String, enabled: Bool, isBuiltin: Bool,
         needsLLM: Bool, prompt: String, hotKeyCode: Int? = nil,
         hotKeyMods: Int? = nil, hotKeyDisplay: String? = nil) {
        self.id = id
        self.name = name
        self.icon = icon
        self.enabled = enabled
        self.isBuiltin = isBuiltin
        self.needsLLM = needsLLM
        self.prompt = prompt
        self.hotKeyCode = hotKeyCode
        self.hotKeyMods = hotKeyMods
        self.hotKeyDisplay = hotKeyDisplay
    }
}

/// One archived interaction. `action`/`icon` are stored by value so custom and
/// renamed actions still render correctly in the archive.
struct Entry: Identifiable, Codable {
    var id: UUID = UUID()
    var date: Date = Date()
    var action: String
    var icon: String?
    var sourceApp: String
    var sourceMetadata: SourceMetadata? = nil
    var original: String
    var response: String?
    var responseModel: String? = nil
    var comparison: ComparisonRecord? = nil
    var contextUsed: Bool?
    var contextExcerpt: String?
    /// Intentional, user-entered labels. Optional so archives written before
    /// labels existed continue decoding without migration.
    var tags: [String]? = nil
    // Multi-turn conversation (nil for single-shot entries; back-compatible).
    var conversationTurns: [ConversationTurn]? = nil
    // Spaced-repetition state (optional → back-compatible with old archives).
    var reviewCount: Int?
    var lastReviewed: Date?
    var mastered: Bool?
}

/// 学习模式 — 回译-复述循环. `writing`: 选中自己写的中文, 显形阶段生成参考英译作为
/// 金标准. `reading`: 选中读到的英文, 作者原文本身就是金标准, 显形阶段跳过生成.
enum LearningDirection: String, Codable {
    case writing
    case reading
}

/// The stage a `LearningItem` is currently in. Advanced explicitly by
/// `LearningStore`, not derived — keeps due-queries and persistence simple.
enum LearningStage: String, Codable {
    // 显形：draft your own translation, then (writing direction only) generate
    // a reference and fill the gap list. Reading direction has no "waiting for
    // generation" moment — the gold standard (author's original) exists from
    // the start — so this single stage covers both without an artificial split.
    case displayForm
    case cooling             // 回译：冷却期，未到 48h
    case backTranslating     // 回译：已到期，待用户回译+对勘
    case reciting            // 复述：待做 4/3/2 计时复述
    case feedback            // 回流：待记录写回内容
    case done
}

struct LearningGap: Codable, Identifiable, Equatable {
    enum Category: String, Codable, CaseIterable, Hashable {
        case vocabulary, syntax, register

        var label: String {
            switch self {
            case .vocabulary: return AppFlavor.text("词汇", "Vocabulary")
            case .syntax: return AppFlavor.text("句法", "Syntax")
            case .register: return AppFlavor.text("语域", "Register")
            }
        }
    }
    var id: UUID = UUID()
    var category: Category
    var note: String
}

/// One learning item working through the four-beat cycle (显形→回译→复述→回流).
/// AI supplies infrastructure only — reference text, playback, timing, storage —
/// never the noticing/judging the method depends on (no auto-generated gap
/// lists, no auto-graded back-translation).
struct LearningItem: Identifiable, Codable {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var direction: LearningDirection
    var sourceApp: String?
    var originalText: String            // 母语原文（写作=中文，阅读=作者英文）
    var userDraftTranslation: String?   // 显形：用户自己先译的版本
    var goldStandardText: String?       // 回译/复述的对照目标
    // 脚手架提示：一次调用取回最多 3 级递进提示（诊断→释义/骨架→局部线索），按需
    // 逐级展示，绝不在用户开口要之前主动弹出。hintsRevealed 是展示到第几级。
    var hintCategory: LearningGap.Category?
    var hints: [String] = []
    var hintsRevealed: Int = 0
    var gaps: [LearningGap] = []        // 差距清单，UI 上限 3 条
    var scheduledBackTranslationAt: Date?
    var userBackTranslation: String?
    var backTranslationNotes: String?   // 用户手写的两类偏差对勘笔记
    var recitationRounds: Int = 0       // 已完成的复述轮数（0-3）
    var feedbackNote: String?           // 回流：写回原文/笔记的内容
    var stage: LearningStage = .displayForm
}

/// One turn in a multi-turn conversation (the 对话 skill and global follow-up).
/// `languageIsEnglish` is captured when the turn is created so old turns keep
/// rendering with the labels they were written in even if the UI language flips.
struct ConversationTurn: Codable, Equatable, Identifiable {
    enum Role: String, Codable { case user, assistant }
    var id: UUID = UUID()
    var role: Role
    var text: String
    var date: Date = Date()
    var model: String? = nil
    var languageIsEnglish: Bool = false
}

/// In-memory state for a running 对话 / 追问 conversation. Deliberately NOT
/// Codable and never persisted: it lives for the lifetime of one panel session.
/// The system prompt, first user payload, provider, and context are all frozen
/// at turn 0 so follow-ups never re-grab Accessibility text or swap models.
struct ConversationState {
    var rootAction: ActionDef          // skill that opened the thread (icon/name)
    var provider: LLMProviderConfig    // frozen first-turn provider
    var systemPrompt: String           // frozen base prompt (skill prompt or 对话 base)
    var frozenFirstUserPayload: String // frozen first user message (selection + context)
    var contextUsed: Bool
    var contextExcerpt: String?
    var sourceApp: String
    var sourceMetadata: SourceMetadata?
    var turns: [ConversationTurn]      // visible user/assistant turns (no system/context)
    var startedAt: Date = Date()
    var archived: Bool = false         // committed to the Archive at least once
    var committedEntryID: UUID?        // archive Entry id, so re-commits update in place
    var archiveTags: [String] = []     // user-entered labels preserved across re-commits
}

enum ArchiveTags {
    static func parse(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;；\n\t")
        let parts = raw.components(separatedBy: separators)
        var result: [String] = []

        for part in parts {
            let tag = part
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            guard !tag.isEmpty,
                  tag.count <= 40,
                  !result.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) else { continue }
            result.append(tag)
        }
        return result
    }

    static func merging(_ existing: [String], with additions: [String]) -> [String] {
        parse((existing + additions).joined(separator: ","))
    }
}

/// Silent recent-history item. This deliberately omits full-text context so it
/// stays lightweight and separate from intentional archive entries.
struct HistoryEntry: Identifiable, Codable {
    var id: UUID = UUID()
    var date: Date = Date()
    var action: String
    var icon: String?
    var sourceApp: String
    var original: String
    var response: String?
    var responseModel: String? = nil
    var comparison: ComparisonRecord? = nil
}

struct SourceMetadata: Codable, Equatable {
    var appName: String
    var bundleIdentifier: String?
    var windowTitle: String?
    var pageTitle: String?
    var pageURL: String?

    init(appName: String,
         bundleIdentifier: String? = nil,
         windowTitle: String? = nil,
         pageTitle: String? = nil,
         pageURL: String? = nil) {
        self.appName = appName
        self.bundleIdentifier = SourceMetadata.clean(bundleIdentifier)
        self.windowTitle = SourceMetadata.clean(windowTitle)
        self.pageTitle = SourceMetadata.clean(pageTitle)
        self.pageURL = SourceMetadata.clean(pageURL)
    }

    var searchText: String {
        [appName, windowTitle, pageTitle, pageURL]
            .compactMap { $0 }
            .joined(separator: "\n")
    }

    var compactSummary: String? {
        if let pageTitle, !pageTitle.isEmpty { return pageTitle }
        if let windowTitle, !windowTitle.isEmpty, windowTitle != appName { return windowTitle }
        return nil
    }

    var hasReadableContext: Bool {
        if let pageURL, !pageURL.isEmpty { return true }
        if let pageTitle, !pageTitle.isEmpty { return true }
        if let windowTitle, !windowTitle.isEmpty, windowTitle != appName { return true }
        return false
    }

    var modelContextBlock: String? {
        var lines: [String] = []
        lines.append(AppFlavor.text("应用：\(appName)", "App: \(appName)"))
        if let pageTitle, !pageTitle.isEmpty {
            lines.append(AppFlavor.text("网页标题：\(pageTitle)", "Page title: \(pageTitle)"))
        } else if let windowTitle, !windowTitle.isEmpty, windowTitle != appName {
            lines.append(AppFlavor.text("窗口标题：\(windowTitle)", "Window title: \(windowTitle)"))
        }
        if let pageURL, !pageURL.isEmpty {
            lines.append(AppFlavor.text("网页链接：\(pageURL)", "Page URL: \(pageURL)"))
        }
        guard lines.count > 1 || bundleIdentifier != nil else { return nil }
        return lines.joined(separator: "\n")
    }

    var markdownBlock: String? {
        var lines: [String] = []
        lines.append("**\(AppFlavor.text("来源", "Source"))**：\(appName.markdownInlineEscaped)")
        if let pageTitle, !pageTitle.isEmpty {
            lines.append("**\(AppFlavor.text("页面", "Page"))**：\(pageTitle.markdownInlineEscaped)")
        } else if let windowTitle, !windowTitle.isEmpty, windowTitle != appName {
            lines.append("**\(AppFlavor.text("窗口", "Window"))**：\(windowTitle.markdownInlineEscaped)")
        }
        if let pageURL, !pageURL.isEmpty {
            lines.append("**\(AppFlavor.text("链接", "URL"))**：<\(pageURL)>")
        }
        guard lines.count > 1 else { return nil }
        return lines.joined(separator: "\n")
    }

    private static func clean(_ value: String?) -> String? {
        let clean = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return clean.isEmpty ? nil : clean
    }
}

struct LLMProviderConfig: Identifiable, Equatable {
    var id: String
    var label: String
    var baseURL: String
    var apiKey: String
    var model: String
    var isDefault: Bool = false
}

struct LLMServiceProvider: Identifiable, Codable, Equatable {
    var id: String
    var label: String
    var baseURL: String
    var apiKey: String
    var model: String
    var enabled: Bool
    var compareEnabled: Bool
    var presetID: String?

    init(id: String = UUID().uuidString,
         label: String,
         baseURL: String,
         apiKey: String = "",
         model: String,
         enabled: Bool = true,
         compareEnabled: Bool = false,
         presetID: String? = nil) {
        self.id = id
        self.label = label
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.enabled = enabled
        self.compareEnabled = compareEnabled
        self.presetID = presetID
    }

    var isConfigured: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var runtimeConfig: LLMProviderConfig {
        LLMProviderConfig(id: id, label: label, baseURL: baseURL, apiKey: apiKey, model: model)
    }
}

struct CompareModelResult: Identifiable, Equatable {
    var id: String
    var label: String
    var model: String
    var text: String
    var isLoading: Bool
    var error: String?
}

struct ModelRunResult: Identifiable, Codable, Equatable {
    var id: String
    var label: String
    var model: String
    var status: String
    var response: String?
    var error: String?
}

struct ComparisonRecord: Codable, Equatable {
    var primaryID: String
    var selectedID: String
    var results: [ModelRunResult]
}

/// Lightweight spaced-repetition schedule for 今日回响.
enum ReviewSchedule {
    /// Intervals after each review, in seconds: 1d → 3d → 7d → 16d → 35d → 90d.
    static let intervals: [TimeInterval] = [86_400, 259_200, 604_800, 1_382_400, 3_024_000, 7_776_000]

    static func interval(forCount c: Int) -> TimeInterval {
        intervals[max(0, min(c, intervals.count - 1))]
    }

    /// Baseline a due date is measured from: last review, or creation if never reviewed.
    static func base(_ e: Entry) -> Date { e.lastReviewed ?? e.date }

    static func isDue(_ e: Entry, now: Date) -> Bool {
        if e.mastered == true { return false }
        // Multi-turn conversations are working notes, not review cards — keep
        // them out of the spaced-repetition queue.
        if e.conversationTurns != nil { return false }
        return now.timeIntervalSince(base(e)) >= interval(forCount: e.reviewCount ?? 0)
    }
}

extension String {
    /// Rough CJK/Kana/Hangul check — used to pick a voice.
    var containsCJK: Bool {
        for s in unicodeScalars {
            let v = s.value
            if (0x4E00...0x9FFF).contains(v) || (0x3040...0x30FF).contains(v) || (0xAC00...0xD7AF).contains(v) {
                return true
            }
        }
        return false
    }

    var preview: String {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count <= 24 ? t : String(t.prefix(24)) + "…"
    }

    var markdownInlineEscaped: String {
        replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "*", with: "\\*")
            .replacingOccurrences(of: "_", with: "\\_")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
    }
}

extension JSONDecoder {
    static var iso: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

extension JSONEncoder {
    static var iso: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }
}
