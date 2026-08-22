import AppKit
import SwiftUI

/// 学习模式 window — a list of `LearningItem`s on the left, a stage-specific
/// panel on the right. Every panel that asks the user to translate, compare,
/// or notice something is a plain text field: the AI only ever supplies
/// infrastructure (reference text, playback, timing, storage) — never the
/// gap list or the back-translation grading, or the method's value collapses.
struct LearningView: View {
    @ObservedObject private var store = LearningStore.shared
    @State private var selectedID: UUID?

    init(focusItemID: UUID? = nil) {
        _selectedID = State(initialValue: focusItemID)
    }

    private var sortedItems: [LearningItem] {
        store.items.sorted {
            if ($0.stage == .done) != ($1.stage == .done) { return $1.stage == .done }
            return $0.createdAt > $1.createdAt
        }
    }

    private var selectedItem: LearningItem? {
        guard let selectedID else { return nil }
        return store.items.first { $0.id == selectedID }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedID) {
                ForEach(sortedItems) { item in
                    LearningRow(item: item).tag(item.id)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 320)
        } detail: {
            detail
        }
        .navigationTitle(AppFlavor.text("学习", "Learn"))
        .onAppear {
            if selectedID == nil || !store.items.contains(where: { $0.id == selectedID }) {
                selectedID = sortedItems.first?.id
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let item = selectedItem {
            Group {
                switch item.stage {
                case .displayForm:
                    DisplayFormPanel(item: item, onUpdate: update)
                case .cooling:
                    CoolingPanel(item: item)
                case .backTranslating:
                    BackTranslationPanel(item: item, onUpdate: update)
                case .reciting:
                    RecitationPanel(item: item, onUpdate: update)
                case .feedback:
                    FeedbackPanel(item: item, onUpdate: update, onArchive: archive)
                case .done:
                    DonePanel(item: item, onDelete: delete)
                }
            }
            .id(item.id)   // fresh identity per item so each panel's local @State doesn't leak across items
        } else {
            emptyState
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "graduationcap")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text(AppFlavor.text("选中你写的中文或读到的英文，用工具条上的「学习」开始",
                                "Select something you wrote or are reading, then use the Learn action"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func update(_ item: LearningItem) {
        LearningStore.shared.update(item)
    }

    private func delete(_ item: LearningItem) {
        LearningStore.shared.delete(item.id)
    }

    private func archive(_ item: LearningItem) {
        let entry = Entry(action: AppFlavor.text("学习", "Learn"),
                          icon: "graduationcap.fill",
                          sourceApp: item.sourceApp ?? "",
                          original: item.originalText,
                          response: learningSummary(item),
                          contextUsed: false)
        ArchiveStore.shared.add(entry)
    }

    private func learningSummary(_ item: LearningItem) -> String {
        var lines: [String] = []
        if let draft = item.userDraftTranslation { lines.append(AppFlavor.text("你的草稿：\(draft)", "Your draft: \(draft)")) }
        if let gold = item.goldStandardText {
            lines.append(item.direction == .writing
                         ? AppFlavor.text("参考译文：\(gold)", "Reference: \(gold)")
                         : AppFlavor.text("作者原文：\(gold)", "Author's original: \(gold)"))
        }
        for gap in item.gaps { lines.append("· [\(gap.category.label)] \(gap.note)") }
        if let notes = item.backTranslationNotes, !notes.isEmpty {
            lines.append(AppFlavor.text("对勘笔记：\(notes)", "Comparison notes: \(notes)"))
        }
        if let feedback = item.feedbackNote, !feedback.isEmpty {
            lines.append(AppFlavor.text("回流笔记：\(feedback)", "Feedback note: \(feedback)"))
        }
        return lines.joined(separator: "\n\n")
    }
}

private struct LearningRow: View {
    let item: LearningItem

    private var stageLabel: String {
        switch item.stage {
        case .displayForm: return AppFlavor.text("待显形", "To draft")
        case .cooling: return AppFlavor.text("冷却中", "Cooling")
        case .backTranslating: return AppFlavor.text("待回译", "Back-translate")
        case .reciting: return AppFlavor.text("待复述", "Recite")
        case .feedback: return AppFlavor.text("待回流", "Feedback")
        case .done: return AppFlavor.text("已完成", "Done")
        }
    }

    private var stageColor: Color {
        switch item.stage {
        case .cooling, .done: return .secondary
        default: return .accentColor
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: item.direction == .writing ? "pencil" : "book")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(item.originalText)
                    .font(.system(size: 13))
                    .lineLimit(1)
            }
            HStack(spacing: 6) {
                Text(stageLabel)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(stageColor)
                if item.stage == .cooling, let at = item.scheduledBackTranslationAt {
                    let hours = max(0, Int(at.timeIntervalSinceNow / 3600))
                    Text(AppFlavor.text("还需 \(hours) 小时", "\(hours)h left"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - 显形

private struct DisplayFormPanel: View {
    let item: LearningItem
    let onUpdate: (LearningItem) -> Void

    @State private var draft: String
    @State private var gaps: [LearningGap]
    @State private var generating = false
    @State private var errorText: String?

    // 脚手架提示：按需、分级，永不主动弹出。
    @State private var hintCategory: LearningGap.Category?
    @State private var hints: [String]
    @State private var hintsRevealed: Int
    @State private var hintLoading = false
    @State private var hintError: String?

    init(item: LearningItem, onUpdate: @escaping (LearningItem) -> Void) {
        self.item = item
        self.onUpdate = onUpdate
        _draft = State(initialValue: item.userDraftTranslation ?? "")
        _gaps = State(initialValue: item.gaps)
        _hintCategory = State(initialValue: item.hintCategory)
        _hints = State(initialValue: item.hints)
        _hintsRevealed = State(initialValue: item.hintsRevealed)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                sourceBlock
                draftBlock
                hintBlock
                if let gold = item.goldStandardText {
                    goldStandardBlock(gold)
                    gapBlock
                    submitButton
                } else {
                    generateButton
                }
                if let errorText {
                    Text(errorText).font(.caption).foregroundStyle(.red)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(AppFlavor.text("显形", "Beat 1 · Display form"))
                .font(.title3.weight(.semibold))
            Text(AppFlavor.text("先不借助任何工具，自己译一遍。卡壳的地方就是学习点。",
                                "Translate it yourself first, no tools. Where you get stuck is the learning event."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var sourceBlock: some View {
        labeledBlock(item.direction == .writing ? AppFlavor.text("原文（中文）", "Original (Chinese)") : AppFlavor.text("原文（英文）", "Original (English)"),
                    text: item.originalText)
    }

    private var draftBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AppFlavor.text("你的译文", "Your translation"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextEditor(text: $draft)
                .font(.system(size: 14))
                .frame(minHeight: 90)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.15)))
        }
    }

    /// Scaffolding: on-demand only, never proactive. One call fetches all three
    /// graduated tiers at once (diagnostic nudge → same-language paraphrase or
    /// structural skeleton → partial lexical reveal); the button just reveals
    /// the next cached tier after that — no repeat calls, no auto-popup.
    @ViewBuilder
    private var hintBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(0..<hintsRevealed, id: \.self) { i in
                HStack(alignment: .top, spacing: 6) {
                    Text("\(i + 1)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 14)
                        .background(Circle().fill(Color.secondary.opacity(0.15)))
                    Text(hints[i])
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                Button {
                    if hints.isEmpty {
                        requestHint()
                    } else {
                        hintsRevealed = min(hintsRevealed + 1, hints.count)
                        persistHints()
                    }
                } label: {
                    if hintLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(hintButtonTitle, systemImage: "lightbulb")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(hintLoading || (hintsRevealed >= 3 && !hints.isEmpty))
                if let hintError {
                    Text(hintError).font(.caption).foregroundStyle(.red)
                }
            }
        }
    }

    private var hintButtonTitle: String {
        if hints.isEmpty { return AppFlavor.text("卡住了？", "Stuck?") }
        if hintsRevealed >= hints.count { return AppFlavor.text("提示用完了", "No more hints") }
        return AppFlavor.text("再给一点提示", "Give me a bit more")
    }

    private func requestHint() {
        hintLoading = true
        hintError = nil
        Task {
            do {
                let prompt = AppFlavor.text(
                    """
                    你在给学外语的人做分级提示，绝不能直接给答案。任务：判断ta翻译下面这段原文时最可能卡在词汇、句法还是语域，然后给三级递进提示——一级比一级具体，但任何一级都不能直接写出关键词或完整正确的译句。
                    第一级：只指出卡壳的类型，不透露具体内容，控制在一句话内。
                    第二级：给同语言的释义、搭配或结构骨架（骨架可用占位符如"[主语]+[情态动词]+..."），仍不给出具体的词或完整答案，一到两句话。
                    第三级：给最后一点线索，比如词的首字母加大致长度，或该语法结构的名称，但绝不给出完整的词或完整正确的句子，一句话内。
                    只输出如下 JSON，不要任何解释、不要代码块标记：
                    {"category":"vocabulary 或 syntax 或 register","hint1":"...","hint2":"...","hint3":"..."}
                    """,
                    """
                    You're giving a language learner graduated hints — never the direct answer. Task: judge whether they're most likely stuck on vocabulary, syntax, or register while translating the text below, then give three progressive hint tiers — each more specific than the last, but none may state the key word or a complete correct translation outright.
                    Tier 1: name only the kind of difficulty, no specific content, one sentence.
                    Tier 2: a same-language paraphrase, collocation, or structural skeleton (skeletons may use placeholders like "[subject]+[modal]+..."), still without the specific word or full answer, one or two sentences.
                    Tier 3: one last clue — e.g. the word's first letter and rough length, or the grammar pattern's name — but never the complete word or a complete correct sentence, one sentence.
                    Output only this JSON, no explanation, no code fences:
                    {"category":"vocabulary or syntax or register","hint1":"...","hint2":"...","hint3":"..."}
                    """
                )
                let text = "\(AppFlavor.text("原文", "Original text")):\n\(item.originalText)\n\n\(AppFlavor.text("ta目前的翻译草稿（可能是空的）", "Their draft so far (may be empty)")):\n\(draft)"
                let raw = try await LLMClient.complete(prompt: prompt, text: text)
                guard let parsed = HintResponse.parse(raw) else { throw HintParseError.malformed }
                await MainActor.run {
                    hintCategory = parsed.category
                    hints = parsed.tiers
                    hintsRevealed = 1
                    hintLoading = false
                    persistHints()
                }
            } catch {
                await MainActor.run {
                    hintError = error.localizedDescription
                    hintLoading = false
                }
            }
        }
    }

    private func persistHints() {
        var updated = item
        updated.userDraftTranslation = draft
        updated.hintCategory = hintCategory
        updated.hints = hints
        updated.hintsRevealed = hintsRevealed
        onUpdate(updated)
    }

    private var generateButton: some View {
        Button {
            generate()
        } label: {
            if generating {
                ProgressView().controlSize(.small)
            } else {
                Label(AppFlavor.text("生成参考译文", "Generate reference translation"), systemImage: "sparkles")
            }
        }
        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || generating)
    }

    private func goldStandardBlock(_ text: String) -> some View {
        labeledBlock(item.direction == .writing ? AppFlavor.text("参考译文", "Reference translation") : AppFlavor.text("作者原文（金标准）", "Author's original (gold standard)"),
                    text: text, tint: .accentColor)
    }

    private var gapBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(AppFlavor.text("差距清单（最多 3 条）", "Gap list (up to 3)"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if gaps.count < 3 {
                    Button {
                        gaps.append(LearningGap(category: .vocabulary, note: ""))
                    } label: {
                        Image(systemName: "plus.circle")
                    }
                    .buttonStyle(.plain)
                }
            }
            ForEach($gaps) { $gap in
                HStack(spacing: 8) {
                    Picker("", selection: $gap.category) {
                        ForEach(LearningGap.Category.allCases, id: \.self) { c in
                            Text(c.label).tag(c)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 100)
                    TextField(AppFlavor.text("差在哪儿", "What's the gap"), text: $gap.note)
                    Button {
                        gaps.removeAll { $0.id == gap.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                }
            }
            if gaps.isEmpty {
                Text(AppFlavor.text("对照参考译文，手写 2-3 条差距，按词汇/句法/语域归类。",
                                    "Compare against the reference and write 2-3 gaps by hand, categorized."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var validGaps: [LearningGap] {
        gaps.filter { !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var submitButton: some View {
        Button(AppFlavor.text("提交，进入回译（48 小时后）", "Submit — enters back-translation in 48h")) {
            var updated = item
            updated.userDraftTranslation = draft
            updated.gaps = validGaps
            updated.stage = .cooling
            updated.scheduledBackTranslationAt = Date().addingTimeInterval(48 * 3600)
            onUpdate(updated)
        }
        .buttonStyle(.borderedProminent)
        .disabled(validGaps.isEmpty)
    }

    private func generate() {
        generating = true
        errorText = nil
        Task {
            do {
                let prompt = AppFlavor.text(
                    "把下面这段中文译成自然、准确、书面语域的英文。只输出译文本身，不要解释、引号或前后缀。",
                    "Translate the following into natural, accurate written English. Output only the translation, no explanation, quotes, or prefix."
                )
                let result = try await LLMClient.complete(prompt: prompt, text: item.originalText)
                await MainActor.run {
                    var updated = item
                    updated.userDraftTranslation = draft
                    updated.goldStandardText = result.trimmingCharacters(in: .whitespacesAndNewlines)
                    onUpdate(updated)
                    generating = false
                }
            } catch {
                await MainActor.run {
                    errorText = error.localizedDescription
                    generating = false
                }
            }
        }
    }

    private func labeledBlock(_ title: String, text: String, tint: Color = .secondary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 14))
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.08)))
        }
    }
}

private struct HintResponse {
    let category: LearningGap.Category
    let tiers: [String]   // [hint1, hint2, hint3], least → most revealing

    static func parse(_ raw: String) -> HintResponse? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            var lines = text.components(separatedBy: "\n")
            if lines.first?.hasPrefix("```") == true { lines.removeFirst() }
            if lines.last?.hasPrefix("```") == true { lines.removeLast() }
            text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let categoryRaw = obj["category"] as? String,
              let hint1 = obj["hint1"] as? String,
              let hint2 = obj["hint2"] as? String,
              let hint3 = obj["hint3"] as? String else { return nil }
        let category = LearningGap.Category(rawValue: categoryRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) ?? .vocabulary
        let tiers = [hint1, hint2, hint3].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard tiers.allSatisfy({ !$0.isEmpty }) else { return nil }
        return HintResponse(category: category, tiers: tiers)
    }
}

private enum HintParseError: Error, LocalizedError {
    case malformed
    var errorDescription: String? {
        AppFlavor.text("提示生成失败，格式不对，可以再试一次", "Hint generation failed — malformed response, try again")
    }
}

// MARK: - 冷却

private struct CoolingPanel: View {
    let item: LearningItem
    @State private var now = Date()

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "hourglass")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text(AppFlavor.text("冷却中", "Cooling down"))
                .font(.title3.weight(.semibold))
            Text(AppFlavor.text("先让参考译文离开短期记忆，48 小时后回来做回译——这段等待本身是方法的一部分。",
                                "Let the reference leave short-term memory. Come back in 48h for back-translation — the wait is part of the method."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            if let at = item.scheduledBackTranslationAt {
                Text(remainingText(at))
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { now = $0 }
    }

    private func remainingText(_ at: Date) -> String {
        let seconds = max(0, Int(at.timeIntervalSince(now)))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        return AppFlavor.text("还需 \(hours) 小时 \(minutes) 分钟", "\(hours)h \(minutes)m left")
    }
}

// MARK: - 回译

private struct BackTranslationPanel: View {
    let item: LearningItem
    let onUpdate: (LearningItem) -> Void

    @State private var backTranslation: String
    @State private var notes: String
    @State private var revealed: Bool

    init(item: LearningItem, onUpdate: @escaping (LearningItem) -> Void) {
        self.item = item
        self.onUpdate = onUpdate
        _backTranslation = State(initialValue: item.userBackTranslation ?? "")
        _notes = State(initialValue: item.backTranslationNotes ?? "")
        _revealed = State(initialValue: item.userBackTranslation != nil)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                goldStandardBlock
                backTranslationBlock
                if revealed {
                    originalBlock
                    notesBlock
                    doneButton
                } else {
                    revealButton
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(AppFlavor.text("回译", "Beat 2 · Back-translation"))
                .font(.title3.weight(.semibold))
            Text(AppFlavor.text("只看下面这段，倒译回原文的语言。别偷看原文。",
                                "Only look at the text below and translate it back. Don't peek at the original."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var goldStandardBlock: some View {
        labeledBlock(item.direction == .writing ? AppFlavor.text("参考译文（英文）", "Reference (English)") : AppFlavor.text("作者原文（英文）", "Author's original (English)"),
                    text: item.goldStandardText ?? "", tint: .accentColor)
    }

    private var backTranslationBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.direction == .writing ? AppFlavor.text("你倒译回的中文", "Your back-translation (Chinese)") : AppFlavor.text("你倒译回的英文", "Your back-translation (English)"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextEditor(text: $backTranslation)
                .font(.system(size: 14))
                .frame(minHeight: 90)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.15)))
                .disabled(revealed)
        }
    }

    private var revealButton: some View {
        Button(AppFlavor.text("完成，对照原文", "Done — compare with the original")) {
            var updated = item
            updated.userBackTranslation = backTranslation
            onUpdate(updated)
            revealed = true
        }
        .buttonStyle(.borderedProminent)
        .disabled(backTranslation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var originalBlock: some View {
        labeledBlock(AppFlavor.text("原文", "Original"), text: item.originalText)
    }

    private var notesBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AppFlavor.text("对勘笔记——哪里没接住原意，哪里被语法逼出了不同的结构",
                                "Comparison notes — where it missed the meaning, where grammar forced a different structure"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextEditor(text: $notes)
                .font(.system(size: 14))
                .frame(minHeight: 70)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.15)))
        }
    }

    private var doneButton: some View {
        Button(AppFlavor.text("进入复述", "Continue to recitation")) {
            var updated = item
            updated.userBackTranslation = backTranslation
            updated.backTranslationNotes = notes
            updated.stage = .reciting
            onUpdate(updated)
        }
        .buttonStyle(.borderedProminent)
    }

    private func labeledBlock(_ title: String, text: String, tint: Color = .secondary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 14))
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.08)))
        }
    }
}

// MARK: - 复述

private struct RecitationPanel: View {
    let item: LearningItem
    let onUpdate: (LearningItem) -> Void

    private static let roundDurations: [Int] = [60, 45, 30]   // seconds; 4/3/2 technique scaled to a single sentence/passage

    @ObservedObject private var speaker = Speaker.shared
    @State private var round: Int
    @State private var remaining: Int
    @State private var running = false
    @State private var timer: Timer?

    init(item: LearningItem, onUpdate: @escaping (LearningItem) -> Void) {
        self.item = item
        self.onUpdate = onUpdate
        let r = min(item.recitationRounds, Self.roundDurations.count - 1)
        _round = State(initialValue: r)
        _remaining = State(initialValue: Self.roundDurations[r])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            goldStandardBlock
            roundIndicator
            timerBlock
            controls
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { timer?.invalidate() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(AppFlavor.text("复述", "Beat 3 · Recitation"))
                .font(.title3.weight(.semibold))
            Text(AppFlavor.text("脱稿说出来，三轮时间递减。这一步不录音、不打分——开口本身就是训练。",
                                "Speak it out loud, unscripted, three rounds with less time each. No recording or scoring — speaking it is the point."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var goldStandardBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.goldStandardText ?? "")
                .font(.system(size: 18, weight: .medium))
                .textSelection(.enabled)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.06)))
            Button {
                Speaker.shared.speak(item.goldStandardText ?? "")
            } label: {
                Label(speaker.isPlaying ? AppFlavor.text("朗读中…", "Playing…") : AppFlavor.text("试听", "Preview"), systemImage: "speaker.wave.2")
            }
            .disabled(speaker.isPreparing || speaker.isPlaying)
        }
    }

    private var roundIndicator: some View {
        HStack(spacing: 6) {
            ForEach(0..<Self.roundDurations.count, id: \.self) { i in
                Circle()
                    .fill(i < item.recitationRounds ? Color.accentColor : Color.secondary.opacity(0.25))
                    .frame(width: 8, height: 8)
            }
            Text(AppFlavor.text("第 \(round + 1) 轮 / 共 \(Self.roundDurations.count) 轮", "Round \(round + 1) of \(Self.roundDurations.count)"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var timerBlock: some View {
        Text(timeString(remaining))
            .font(.system(size: 44, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(running ? Color.accentColor : .secondary)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if running {
                Button(AppFlavor.text("暂停", "Pause")) { stop() }
            } else {
                Button(remaining == Self.roundDurations[round] ? AppFlavor.text("开始本轮", "Start round") : AppFlavor.text("继续", "Resume")) {
                    start()
                }
                .buttonStyle(.borderedProminent)
            }
            Button(AppFlavor.text("重来本轮", "Restart round")) {
                stop()
                remaining = Self.roundDurations[round]
            }
            Spacer()
            if item.recitationRounds >= Self.roundDurations.count {
                Button(AppFlavor.text("进入回流", "Continue to feedback")) {
                    var updated = item
                    updated.stage = .feedback
                    onUpdate(updated)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func start() {
        running = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            if remaining > 0 {
                remaining -= 1
            } else {
                completeRound()
            }
        }
    }

    private func stop() {
        running = false
        timer?.invalidate()
        timer = nil
    }

    private func completeRound() {
        stop()
        var updated = item
        updated.recitationRounds = max(updated.recitationRounds, round + 1)
        onUpdate(updated)
        if round + 1 < Self.roundDurations.count {
            round += 1
            remaining = Self.roundDurations[round]
        }
    }

    private func timeString(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

// MARK: - 回流

private struct FeedbackPanel: View {
    let item: LearningItem
    let onUpdate: (LearningItem) -> Void
    let onArchive: (LearningItem) -> Void

    @State private var note: String
    @State private var copied = false
    @State private var archived = false

    init(item: LearningItem, onUpdate: @escaping (LearningItem) -> Void, onArchive: @escaping (LearningItem) -> Void) {
        self.item = item
        self.onUpdate = onUpdate
        self.onArchive = onArchive
        _note = State(initialValue: item.feedbackNote ?? "")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                summaryBlock
                noteBlock
                actions
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(AppFlavor.text("回流", "Beat 4 · Feed back"))
                .font(.title3.weight(.semibold))
            Text(item.direction == .writing
                 ? AppFlavor.text("英文逼出的区分，要写回你的中文原文吗？", "Did English force a distinction worth writing back into your Chinese draft?")
                 : AppFlavor.text("从作者原文里学到的表达，值得记进你自己的写作笔记吗？", "Is there a phrasing from the author worth keeping in your own writing notes?"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var summaryBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AppFlavor.text("定稿表达", "Finalized phrasing")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(item.goldStandardText ?? "")
                .font(.system(size: 14))
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        }
    }

    private var noteBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AppFlavor.text("笔记", "Note")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            TextEditor(text: $note)
                .font(.system(size: 14))
                .frame(minHeight: 90)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.15)))
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(item.goldStandardText ?? "", forType: .string)
                copied = true
            } label: {
                Label(copied ? AppFlavor.text("已复制", "Copied") : AppFlavor.text("复制精修表达", "Copy finalized phrasing"),
                      systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            Button(AppFlavor.text("留档", "Archive")) {
                var updated = item
                updated.feedbackNote = note
                onUpdate(updated)
                onArchive(updated)
                archived = true
            }
            .disabled(archived)
            Spacer()
            Button(AppFlavor.text("完成", "Done")) {
                var updated = item
                updated.feedbackNote = note
                updated.stage = .done
                onUpdate(updated)
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

// MARK: - 完成

private struct DonePanel: View {
    let item: LearningItem
    let onDelete: (LearningItem) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                    Text(AppFlavor.text("四拍已完成", "All four beats complete")).font(.title3.weight(.semibold))
                }
                recap(AppFlavor.text("原文", "Original"), item.originalText)
                if let draft = item.userDraftTranslation, !draft.isEmpty {
                    recap(AppFlavor.text("你的草稿", "Your draft"), draft)
                }
                if let gold = item.goldStandardText {
                    recap(item.direction == .writing ? AppFlavor.text("参考译文", "Reference") : AppFlavor.text("作者原文", "Author's original"), gold)
                }
                if !item.gaps.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppFlavor.text("差距清单", "Gaps")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(item.gaps) { gap in
                            Text("· [\(gap.category.label)] \(gap.note)").font(.system(size: 13))
                        }
                    }
                }
                if let notes = item.backTranslationNotes, !notes.isEmpty {
                    recap(AppFlavor.text("对勘笔记", "Comparison notes"), notes)
                }
                if let feedback = item.feedbackNote, !feedback.isEmpty {
                    recap(AppFlavor.text("回流笔记", "Feedback note"), feedback)
                }
                Button(role: .destructive) {
                    onDelete(item)
                } label: {
                    Label(AppFlavor.text("删除记录", "Delete"), systemImage: "trash")
                }
                .padding(.top, 8)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func recap(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(.system(size: 13)).textSelection(.enabled)
        }
    }
}
