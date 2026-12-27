// SPDX-FileCopyrightText: Copyright (c) 2026 Rohin Agrawal
// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0

import Foundation

/// Persistent, deduplicated, capped clipboard history.
///
/// - Stores items in insertion-order with the most-recent at index 0.
/// - Re-inserting an item with an existing `contentHash` resurfaces it
///   (without duplicating) and preserves its pinned state.
/// - Eviction removes oldest UNPINNED items first when over capacity;
///   pinned items always survive.
/// - Persists to a single JSON file in `directory`.
public final class HistoryStore {

    public private(set) var items: [ClipboardItem] = []

    private let directory: URL
    private let fileURL: URL
    private let maxItems: Int
    private var observers: [UUID: ([ClipboardItem]) -> Void] = [:]

    public init(directory: URL, maxItems: Int) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent("history.json")
        self.maxItems = maxItems
        load()
    }

    // MARK: - Mutation

    public func insert(_ item: ClipboardItem) {
        var fresh = item
        if let existing = items.first(where: { $0.contentHash == item.contentHash }) {
            if fresh.trigger == nil, existing.trigger != nil {
                // Re-copy of a SNIPPET's content: resurface the existing
                // item wholesale (payload, pin, trigger, id) instead of
                // adopting the incoming bytes. Two reasons:
                //  1. Without at least trigger inheritance, a re-copy would
                //     silently kill the snippet (a fresh factory item has
                //     trigger=nil, and SnippetMatcher needs pinned AND a
                //     non-empty trigger). That was the original v2.4.0 bug.
                //  2. Adopting the incoming PAYLOAD would be worse than the
                //     original bug: a rich-text contentHash covers only the
                //     PLAIN text, so a clip with identical visible text but
                //     different RTF (fonts, colors, even an injected
                //     hyperlink) collides with the snippet, and the trigger
                //     would silently rebind to bytes the user never
                //     approved. SnippetEngine pastes rich, so the swap
                //     would be invisible until it fires somewhere real.
                // To change what a snippet expands to, edit it explicitly
                // (⌘E, or set a trigger on the new item).
                fresh = existing
            } else {
                // Plain re-copy of known content: preserve its pinned
                // state. An incoming item that defines its own trigger
                // wins wholesale; that's an explicit user action.
                fresh.pinned = existing.pinned
            }
        }
        items.removeAll { $0.contentHash == item.contentHash }
        items.insert(fresh, at: 0)
        evict()
        save()
        notify()
    }

    /// Set or clear a snippet trigger for `id`. Setting a non-nil trigger
    /// auto-pins the item — an unpinned snippet would silently disappear
    /// once it scrolled past the history cap, which is never what the user
    /// meant. Clearing the trigger does NOT auto-unpin (user can unpin
    /// separately if they want).
    public func setTrigger(id: UUID, trigger: String?) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].trigger = trigger
        if trigger != nil { items[idx].pinned = true }
        save()
        notify()
    }

    /// All items that have a non-nil, non-empty trigger. Most-recent first.
    public var snippets: [ClipboardItem] {
        items.filter { ($0.trigger?.isEmpty == false) }
    }

    /// Items in the order the picker (and the menu-bar "Recent" list,
    /// and search results) should render them.
    ///
    /// Pinned items are **always** hoisted to the top while preserving
    /// their relative recency; unpinned items follow in their existing
    /// chronological order. The sort is **stable**: relative order
    /// inside each group is the same as in `items`.
    ///
    /// This used to be opt-in via a `pinnedFirst: Bool` parameter
    /// (default off). Rohin reported (with a screenshot) that the pin
    /// button was a no-op in the picker — items he'd pinned still got
    /// pushed down the list as new content was copied. The fix is to
    /// drop the parameter entirely: pinning means "show me first" and
    /// "survive eviction," not just the latter. If you genuinely want
    /// pure recency order without pinning influence, the storage
    /// `items` property remains chronological — but for any USER-
    /// facing surface (picker, menu Recent, search) call this method.
    public func sortedForDisplay() -> [ClipboardItem] {
        var pinned: [ClipboardItem] = []
        var rest: [ClipboardItem] = []
        for item in items {
            if item.pinned { pinned.append(item) } else { rest.append(item) }
        }
        return pinned + rest
    }

    /// Pin or unpin the item with `id`.
    ///
    /// **Unpin keeps the item where it visually sits.** When you unpin,
    /// the item is moved to the front of the recency store so it becomes
    /// the most-recent *unpinned* item — which means `sortedForDisplay()`
    /// places it at the top of the unpinned section, immediately below
    /// any still-pinned items. It does NOT fall back to its original
    /// (possibly very old) chronological slot.
    ///
    /// Why: while an item is pinned it lives at the top of the picker.
    /// Before this change, unpinning an old item sent it back to where it
    /// was first copied — often the very bottom of the list, "super far
    /// away" — so unpin felt like the item vanished. Now unpinning leaves
    /// it right where your eye already is. Pinned-always-first still holds
    /// (an unpinned item can never sit above a pinned one), so "stays put"
    /// resolves to "top of the unpinned section."
    ///
    /// Pinning is unchanged: the item keeps its recency slot and
    /// `sortedForDisplay()` hoists it into the pinned block.
    public func togglePin(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let wasPinned = items[idx].pinned
        items[idx].pinned.toggle()
        if wasPinned {
            // Unpinning: lift the item to the front of the recency store so
            // it stays at the top of the unpinned section instead of
            // teleporting back to its origin.
            let item = items.remove(at: idx)
            items.insert(item, at: 0)
        }
        save()
        notify()
    }

    /// Idempotently PINS the item whose `contentHash` matches (sets
    /// `pinned = true`; never toggles). Returns true if a matching item was
    /// found. This is the store-side primitive behind the `--pin-current`
    /// IPC ("pin whatever is on the clipboard now"): unlike `togglePin`, a
    /// repeated external pin request can never accidentally UNPIN an item
    /// that is already pinned. No-ops (and skips the save/notify) when the
    /// item is already pinned, so re-pinning is free and non-disruptive.
    @discardableResult
    public func pin(contentHash: String) -> Bool {
        guard let idx = items.firstIndex(where: { $0.contentHash == contentHash }) else { return false }
        if !items[idx].pinned {
            items[idx].pinned = true
            save()
            notify()
        }
        return true
    }

    public func remove(id: UUID) {
        items.removeAll { $0.id == id }
        save()
        notify()
    }

    /// Drops unpinned entries (keeps pinned).
    public func clear() {
        items.removeAll { !$0.pinned }
        save()
        notify()
    }

    /// Drops everything including pinned entries.
    public func clearAll() {
        items.removeAll()
        save()
        notify()
    }

    // MARK: - Query

    /// Case-insensitive substring search on `preview`. Results are
    /// always pinned-first (matches the picker's display order).
    public func search(_ query: String) -> [ClipboardItem] {
        let pool = sortedForDisplay()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return pool }
        return pool.filter { $0.preview.range(of: q, options: .caseInsensitive) != nil }
    }

    // MARK: - Observation

    public struct Token: Hashable, Sendable {
        public let id: UUID
        public init(id: UUID = UUID()) { self.id = id }
    }

    @discardableResult
    public func subscribe(_ handler: @escaping ([ClipboardItem]) -> Void) -> Token {
        let token = Token()
        observers[token.id] = handler
        return token
    }

    public func unsubscribe(_ token: Token) {
        observers.removeValue(forKey: token.id)
    }

    private func notify() {
        for handler in observers.values { handler(items) }
    }

    // MARK: - Eviction

    /// The recency rail's guaranteed floor, as a fraction of `maxItems`.
    ///
    /// A quarter, and never less than one. Proportional rather than a flat
    /// number so it means the same thing for a 10-item store as for a 500-item
    /// one; a flat floor would silently raise the effective cap of a small
    /// store and break the "pins win over the cap" tests at `maxItems: 3`.
    static func reservedUnpinnedSlots(maxItems: Int) -> Int {
        max(1, maxItems / 4)
    }

    /// Keep all pinned items, then keep the most recent unpinned items.
    ///
    /// Pinned items always survive: pin survival wins over the cap, and that is
    /// deliberate. What was NOT deliberate, and what this floor fixes:
    ///
    /// The allowance used to be `max(maxItems - pinnedCount, 0)`. That reads as
    /// "pins take priority, unpinned gets the remainder", which is right until
    /// pinnedCount REACHES maxItems. Then the remainder is exactly zero, and a
    /// clipboard manager with zero unpinned slots is not a clipboard manager:
    /// every new copy is inserted at index 0 and discarded by this very
    /// function before `save()` ever sees it. No error, no log, no eviction of
    /// anything visible. It just stops recording, and the picker keeps showing
    /// the same frozen list, so the failure looks like "the app is stale"
    /// rather than "the app is full".
    ///
    /// Measured on Rohin's machine 2026-07-29: `history.json` held 200 items of
    /// which 200 were pinned (`maxItems` is 200), and a freshly copied sentinel
    /// string never appeared in the file at all. The 188
    /// `pinCurrent: insert-then-miss` lines in the diagnostic log are the same
    /// bug seen from the other side: `--pin-current` inserted an item, this
    /// function dropped it, and the follow-up `pin(contentHash:)` could not
    /// find what had just been inserted. That log line was the only symptom
    /// the app ever emitted, and nothing was reading it.
    ///
    /// The upstream cause was a daemon pinning a regenerated artifact, and that
    /// is fixed at the source. This is the second line of defence: whatever
    /// fills the pin list, from any source, the recency rail keeps a floor of
    /// slots so copying never silently stops working.
    ///
    /// The trade: total item count can now exceed `maxItems` by up to the
    /// reserve when the pin list is very full. That is the right way to spend
    /// the budget. The alternative, evicting pins to stay under the cap, throws
    /// away something the user explicitly asked to keep in order to honour a
    /// number they never set.
    private func evict() {
        let pinnedCount = items.lazy.filter(\.pinned).count
        let allowedUnpinned = max(maxItems - pinnedCount,
                                  Self.reservedUnpinnedSlots(maxItems: maxItems))
        var unpinnedRemaining = allowedUnpinned
        var kept: [ClipboardItem] = []
        kept.reserveCapacity(min(items.count, maxItems + allowedUnpinned))
        for item in items {
            if item.pinned {
                kept.append(item)
            } else if unpinnedRemaining > 0 {
                kept.append(item)
                unpinnedRemaining -= 1
            }
        }
        items = kept
    }

    // MARK: - Persistence

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else { return }
        do {
            let decoded = try JSONDecoder().decode([ClipboardItem].self, from: data)
            items = decoded
            evict()
        } catch {
            // Corrupt file — start fresh; next save will overwrite.
            items = []
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(items)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // best effort — log to stderr but don't crash the daemon
            FileHandle.standardError.write(Data("multipaste: history save failed: \(error)\n".utf8))
        }
    }

    /// Forces an immediate synchronous flush. For tests.
    public func flushForTesting() {
        save()
    }
}
