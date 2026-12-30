//
//  JournalViewModel.swift
//  Cycle
//
//  Created by Takeshi Ogata on 2025/11/09.
//

import Foundation
import Combine
import SwiftUI

/// ジャーナル機能のビジネスロジックとステート管理を担当
///
/// 主な責務:
/// - エントリの作成・編集・削除
/// - タグ管理
/// - 日付ベースのフィルタリング
/// - 検索機能
/// - 週カレンダーのナビゲーション
@MainActor
final class JournalViewModel: ObservableObject {
    // MARK: - Published Properties

    /// 全てのジャーナルエントリ
    @Published private(set) var entries: [JournalEntry] = []

    /// ユーザーが作成した利用可能なタグ一覧
    @Published var availableTags: [String] = []

    /// 現在選択されている日付
    @Published var selectedDate: Date = Date()

    /// 現在の週のオフセット（0が今週）
    @Published var currentWeekOffset: Int = 0

    /// 検索テキスト
    @Published var searchText: String = ""

    /// 検索で選択されているタグ
    @Published var selectedSearchTags: [String] = []

    /// 検索モードかどうか
    @Published var isSearching: Bool = false

    /// 検索画面のタブ選択（0: 検索, 1: 全て）
    @Published var searchViewTab: Int = 0

    /// サーバー同期中かどうか
    @Published private(set) var isSyncing: Bool = false

    /// サーバー同期エラー。オフライン時はセットしない。
    @Published private(set) var syncError: String?

    private let journalService: JournalSyncing
    private var cancellables = Set<AnyCancellable>()
    private var syncTask: Task<Void, Never>?
    private var syncRequested = false
    private var syncGeneration = UUID()

    // MARK: - Initialization

    init(
        journalService: JournalSyncing = JournalService(),
        networkMonitor: NetworkMonitor = .shared
    ) {
        self.journalService = journalService
        entries = JournalStore.loadAll()
        availableTags = loadAvailableTags()

        networkMonitor.$isConnected
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak self] _ in
                self?.scheduleSync()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .localDataScopeDidChange)
            .sink { [weak self] _ in
                self?.reloadForCurrentUser()
            }
            .store(in: &cancellables)
    }

    /// データをリロード（外部からのデータ変更後に呼ぶ）
    func reloadData() {
        entries = JournalStore.loadAll()
        availableTags = loadAvailableTags()
    }

    private func reloadForCurrentUser() {
        syncTask?.cancel()
        syncGeneration = UUID()
        syncRequested = false
        isSyncing = false
        syncError = nil
        reloadData()
    }

    // MARK: - Computed Properties

    /// 選択された日付のエントリ（新しい順）
    var todays: [JournalEntry] {
        entries.filter { Calendar.current.isDate($0.date, inSameDayAs: selectedDate) && $0.deletedAt == nil }
               .sorted { $0.date > $1.date }
    }

    /// 検索条件に一致するエントリ（新しい順）
    var searchResults: [JournalEntry] {
        var results = entries.filter { $0.deletedAt == nil }

        if !searchText.isEmpty {
            results = results.filter { entry in
                entry.text.localizedCaseInsensitiveContains(searchText)
            }
        }

        if !selectedSearchTags.isEmpty {
            results = results.filter { entry in
                selectedSearchTags.contains { tag in
                    entry.tags.contains(tag)
                }
            }
        }

        return results.sorted { $0.date > $1.date }
    }

    /// 全てのエントリ（新しい順）
    var allEntries: [JournalEntry] {
        entries.filter { $0.deletedAt == nil }
               .sorted { $0.date > $1.date }
    }

    /// 最近削除したエントリ（削除日時の降順）
    var deletedEntries: [JournalEntry] {
        entries.filter { $0.deletedAt != nil }
               .sorted { $0.deletedAt! > $1.deletedAt! }
    }

    /// 連続記録日数。
    /// 今日を起点に、エントリのある日が何日連続しているかを数える。
    /// 今日まだ書いていない場合は昨日を起点にする（書く前にストリークが
    /// 0 に見えてしまわないように）。
    var streakDays: Int {
        let calendar = Calendar.current
        let activeDays = Set(
            entries.filter { $0.deletedAt == nil }
                .map { calendar.startOfDay(for: $0.date) }
        )
        guard !activeDays.isEmpty else { return 0 }

        var day = calendar.startOfDay(for: Date())
        if !activeDays.contains(day) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day),
                  activeDays.contains(yesterday) else { return 0 }
            day = yesterday
        }

        var streak = 0
        while activeDays.contains(day) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return streak
    }

    /// 利用可能な全てのタグ（作成済み + エントリで使用中）
    var allTags: [String] {
        let entryTags = entries.flatMap { $0.tags }
        let entryTagsSet = Set(entryTags)

        // availableTagsの順序を維持し、その後にエントリのみで使用されているタグを追加
        var result = availableTags
        for tag in entryTagsSet {
            if !result.contains(tag) {
                result.append(tag)
            }
        }
        return result
    }

    // MARK: - Entry Management

    /// 新しいエントリを追加
    /// - Parameter quotedEntryId: 過去のジャーナルを引用して書く場合の引用元ID
    func addEntry(text: String, tags: [String] = [], quotedEntryId: UUID? = nil) {
        guard let trimmedText = trimText(text), !trimmedText.isEmpty else { return }
        let newEntry = JournalEntry(
            text: trimmedText,
            tags: tags,
            quotedEntryId: quotedEntryId,
            updatedAt: Date()
        )
        entries.append(newEntry)
        if quotedEntryId != nil {
            selectedDate = newEntry.date
        }
        persist()
    }

    /// エントリが直接引用しているジャーナルを取得する。
    /// 論理削除済みの引用元も本文が残っているため返す。
    func quotedSource(of entry: JournalEntry) -> JournalEntry? {
        guard let id = entry.quotedEntryId else { return nil }
        return quoteSource(withID: id)
    }

    /// 引用チェーンを最古の引用元から現在のエントリまでの順で返す。
    /// 壊れたデータに循環参照があっても、同じIDは再訪しない。
    func quoteChain(for entry: JournalEntry) -> [JournalEntry] {
        var chain = [entry]
        var visited: Set<UUID> = [entry.id]
        var current = entry

        while let sourceID = current.quotedEntryId,
              !visited.contains(sourceID),
              let source = quoteSource(withID: sourceID) {
            chain.append(source)
            visited.insert(sourceID)
            current = source
        }

        return chain.reversed()
    }

    /// 一覧のバッジへ表示する、現在のエントリを除いた引用件数。
    /// 引用元が完全削除済みでも、参照自体が残っていれば最低1件とする。
    func quoteCount(of entry: JournalEntry) -> Int {
        guard entry.quotedEntryId != nil else { return 0 }
        return max(1, quoteChain(for: entry).count - 1)
    }

    /// 引用チェーンが、完全削除された引用元で途切れているかを返す。
    /// 循環参照による打ち切りは、削除として扱わない。
    func quoteChainHasMissingSource(for entry: JournalEntry) -> Bool {
        guard let unresolvedSourceID = quoteChain(for: entry).first?.quotedEntryId else {
            return false
        }
        return quoteSource(withID: unresolvedSourceID) == nil
    }

    /// サーバーで完全削除されたエントリは空のtombstoneとして同期されるため、
    /// 引用元としては存在しないものとして扱う。
    private func quoteSource(withID id: UUID) -> JournalEntry? {
        entries.first {
            $0.id == id && !($0.deletedAt != nil && $0.text.isEmpty)
        }
    }

    func storeWorkspaceEntry(id: UUID, text: String, date: Date, memo: Bool) {
        if let i = entries.firstIndex(where: { $0.id == id }) {
            entries[i].tags.removeAll { $0 == "メモ" }
            if memo { entries[i].tags.append("メモ") }
            entries[i].text = text
            entries[i].deletedAt = nil
            entries[i].touch()
        } else {
            entries.append(JournalEntry(id: id, date: date, text: text, tags: memo ? ["メモ"] : [], updatedAt: Date()))
        }
        persist()
    }

    /// エントリを更新
    func updateEntry(_ entry: JournalEntry, newText: String, newTags: [String]) {
        guard let index = findEntryIndex(entry) else { return }
        entries[index].text = newText
        entries[index].tags = newTags
        entries[index].touch()
        persist()
    }

    /// エントリを削除（論理削除）
    func deleteEntry(_ entry: JournalEntry) {
        guard let index = findEntryIndex(entry) else { return }
        entries[index].deletedAt = Date()
        entries[index].touch()
        persist()
    }

    /// エントリを復元
    func restoreEntry(_ entry: JournalEntry) {
        guard let index = findEntryIndex(entry) else { return }
        entries[index].deletedAt = nil
        entries[index].touch()
        persist()
    }

    /// エントリを完全に削除（物理削除）
    func permanentlyDeleteEntry(_ entry: JournalEntry) {
        JournalStore.addPendingDeletedEntryID(entry.id)
        entries.removeAll { $0.id == entry.id }
        persist()
    }

    // MARK: - Server Sync

    func syncWithServer() async {
        guard APIClient.shared.getAuthToken() != nil else { return }
        if isSyncing {
            syncRequested = true
            return
        }

        let generation = syncGeneration
        isSyncing = true
        defer {
            if generation == syncGeneration { isSyncing = false }
        }

        repeat {
            syncRequested = false
            let pending = JournalStore.loadPendingDeletedEntryIDs()
            let sent = Set(pending)
            do {
                let response = try await journalService.sync(
                    entries: entries,
                    deletedEntryIds: pending,
                    lastPulledAt: JournalStore.loadLastSyncedAt()
                )
                guard generation == syncGeneration else { return }
                let current = JournalStore.loadPendingDeletedEntryIDs()
                mergeServerEntries(response.journals, ignoring: sent.union(current))
                JournalStore.savePendingDeletedEntryIDs(current.filter { !sent.contains($0) })
                JournalStore.saveLastSyncedAt(response.serverTime)
                syncError = nil
                persist(sync: false)
            } catch {
                guard generation == syncGeneration else { return }
                syncError = (error as? APIError)?.isRetryable == true ? nil : error.localizedDescription
            }
        } while syncRequested && APIClient.shared.getAuthToken() != nil
    }

    // MARK: - Tag Management

    /// タグを追加
    func addTag(_ tag: String) {
        guard let trimmed = trimText(tag), !trimmed.isEmpty else { return }
        guard !allTags.contains(trimmed) else { return }

        availableTags.append(trimmed)
        saveAvailableTags()
    }

    /// タグを削除
    /// - Note: 全てのエントリからも削除されます
    func removeTag(_ tag: String) {
        availableTags.removeAll { $0 == tag }
        removeTagFromAllEntries(tag)
        saveAvailableTags()
    }

    /// タグの並び替え
    func moveTags(from source: IndexSet, to destination: Int) {
        availableTags.move(fromOffsets: source, toOffset: destination)
        for i in entries.indices {
            entries[i].tags = entrySortedTags(entries[i].tags)
        }
        persist()
        saveAvailableTags()
    }

    /// タグ名を変更
    /// - Note: 全てのエントリ内の同タグも更新されます
    func renameTag(_ oldTag: String, to newTag: String) {
        guard let trimmed = trimText(newTag), !trimmed.isEmpty else { return }
        guard !allTags.contains(trimmed) else { return }
        if let index = availableTags.firstIndex(of: oldTag) {
            availableTags[index] = trimmed
        }
        for i in entries.indices {
            if let tagIndex = entries[i].tags.firstIndex(of: oldTag) {
                entries[i].tags[tagIndex] = trimmed
            }
        }
        persist()
        saveAvailableTags()
    }

    // MARK: - Date & Calendar Helpers

    /// 指定した日付にエントリが存在するか確認
    func hasEntries(on date: Date) -> Bool {
        entries.contains { $0.deletedAt == nil && Calendar.current.isDate($0.date, inSameDayAs: date) }
    }

    // MARK: - Week Navigation Helpers

    /// 指定したオフセットの週の日付配列を取得（日曜始まり）
    /// - Parameter offset: 今週からのオフセット（0が今週、-1が先週、1が来週）
    /// - Returns: 7日分の日付配列
    func getWeekDays(offset: Int) -> [Date] {
        var calendar = Calendar.current
        calendar.firstWeekday = 1

        let today = Date()
        let targetDate = calendar.date(byAdding: .weekOfYear, value: offset, to: today) ?? today
        let components = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: targetDate)
        let sunday = calendar.date(from: components) ?? targetDate

        return (0..<7).compactMap { day in
            calendar.date(byAdding: .day, value: day, to: sunday)
        }
    }

    /// 現在の週オフセットに合わせて選択日を更新
    /// 選択日が現在の週に含まれていない場合、週の最初の日に設定
    func updateSelectedDateForCurrentWeek() {
        let currentWeek = getWeekDays(offset: currentWeekOffset)
        if !currentWeek.contains(where: { Calendar.current.isDate($0, inSameDayAs: selectedDate) }) {
            if let firstDay = currentWeek.first {
                selectedDate = firstDay
            }
        }
    }

    /// 指定した日付にジャンプ（週オフセットも自動調整）
    func jumpToDate(_ date: Date) {
        selectedDate = date

        let today = Date()
        let calendar = Calendar.current
        let todayComponents = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: today)
        let targetComponents = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)

        if let todayYear = todayComponents.yearForWeekOfYear,
           let todayWeek = todayComponents.weekOfYear,
           let targetYear = targetComponents.yearForWeekOfYear,
           let targetWeek = targetComponents.weekOfYear {
            let yearDiff = targetYear - todayYear
            let weekDiff = targetWeek - todayWeek
            currentWeekOffset = yearDiff * 52 + weekDiff
        }
    }

    // MARK: - Private Helpers - Tag Sorting

    /// availableTagsの順序に従ってタグを並び替え
    private func entrySortedTags(_ tags: [String]) -> [String] {
        tags.sorted { a, b in
            let ia = availableTags.firstIndex(of: a) ?? Int.max
            let ib = availableTags.firstIndex(of: b) ?? Int.max
            return ia < ib
        }
    }

    // MARK: - Private Helpers - Finding

    /// エントリのインデックスを検索
    private func findEntryIndex(_ entry: JournalEntry) -> Int? {
        entries.firstIndex(where: { $0.id == entry.id })
    }

    // MARK: - Private Helpers - Updating

    /// 全てのエントリから指定したタグを削除
    private func removeTagFromAllEntries(_ tag: String) {
        for entry in entries where entry.tags.contains(tag) {
            let newTags = entry.tags.filter { $0 != tag }
            updateEntry(entry, newText: entry.text, newTags: newTags)
        }
    }

    // MARK: - Private Helpers - Validation

    /// テキストをトリム
    private func trimText(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Private Helpers - Persistence

    /// エントリをストレージに保存
    private func persist(sync: Bool = true) {
        JournalStore.saveAll(entries)
        if sync {
            scheduleSync()
        }
    }

    private func scheduleSync() {
        guard APIClient.shared.getAuthToken() != nil else { return }
        if isSyncing {
            syncRequested = true
            return
        }
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.syncTask = nil
            await self?.syncWithServer()
        }
    }

    private func mergeServerEntries(_ journals: [JournalData], ignoring ignoredIDs: Set<UUID>) {
        for journal in journals {
            let remote = JournalEntry(apiData: journal)
            if ignoredIDs.contains(remote.id) {
                entries.removeAll { $0.id == remote.id }
                continue
            }

            if let index = entries.firstIndex(where: { $0.id == remote.id }) {
                if remote.syncUpdatedAt >= entries[index].syncUpdatedAt {
                    entries[index] = remote
                }
            } else {
                entries.append(remote)
            }
        }
    }

    /// UserDefaultsから利用可能なタグを読み込み
    private func loadAvailableTags() -> [String] {
        guard let data = UserDefaults.standard.data(
            forKey: UserDataScope.scopedDefaultsKey("availableTags")
        ),
              let tags = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return tags
    }

    /// 利用可能なタグをUserDefaultsに保存
    private func saveAvailableTags() {
        if let data = try? JSONEncoder().encode(availableTags) {
            UserDefaults.standard.set(
                data,
                forKey: UserDataScope.scopedDefaultsKey("availableTags")
            )
        }
    }
}
