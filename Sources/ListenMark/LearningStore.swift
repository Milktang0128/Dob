import Foundation
import Combine

/// Persists the 学习模式 (回译-复述) items — a separate store from `ArchiveStore`
/// because a `LearningItem` is a bounded, multi-day pipeline with explicit
/// stages, not a single archived interaction. Mirrors `HistoryStore`/`ArchiveStore`'s
/// load/save shape.
final class LearningStore: ObservableObject {
    static let shared = LearningStore()

    @Published private(set) var items: [LearningItem] = []

    private let jsonURL: URL

    init() {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppFlavor.supportFolderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        jsonURL = base.appendingPathComponent("learning.json")
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: jsonURL),
              let list = try? JSONDecoder.iso.decode([LearningItem].self, from: data) else { return }
        items = list
        promoteDueCoolingItems()
    }

    func add(_ item: LearningItem) {
        items.insert(item, at: 0)
        save()
    }

    func update(_ item: LearningItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[i] = item
        save()
    }

    func delete(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    /// Items whose current stage the user can act on right now. Call this (or
    /// let `load()`/`add`/`update` call it) before reading so `.cooling` items
    /// past their 48h window have already been promoted to `.backTranslating`.
    func dueItems(now: Date = Date()) -> [LearningItem] {
        promoteDueCoolingItems(now: now)
        return items.filter { $0.stage != .cooling && $0.stage != .done }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func dueCount(now: Date = Date()) -> Int {
        dueItems(now: now).count
    }

    /// A `.cooling` item's stage is only a snapshot — the 48h wait is tracked
    /// by `scheduledBackTranslationAt`. Promoting it here (rather than having
    /// every view branch on the date) keeps `stage` the single source of truth
    /// the UI switches on.
    private func promoteDueCoolingItems(now: Date = Date()) {
        var changed = false
        for i in items.indices where items[i].stage == .cooling {
            guard let at = items[i].scheduledBackTranslationAt, now >= at else { continue }
            items[i].stage = .backTranslating
            changed = true
        }
        if changed { save() }
    }

    private func save() {
        if let data = try? JSONEncoder.iso.encode(items) {
            try? data.write(to: jsonURL, options: .atomic)
        }
    }
}
