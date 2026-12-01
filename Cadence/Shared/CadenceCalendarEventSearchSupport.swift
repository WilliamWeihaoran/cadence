import EventKit
import Foundation

/// The one filter behind `searchEvents` on both platforms.
///
/// `CalendarManager.searchEvents` (macOS) and `iOSCalendarManager.searchEvents` (iOS) carried the
/// same name and the same default arguments (60 past days / 365 future days) and disagreed twice:
/// macOS dropped every all-day event with `filter { !$0.isAllDay }` and matched with a naive
/// `localizedLowercase.contains`, while iOS kept all-day events and matched with
/// `CadenceSearchMatcher`. So Cmd+K on the Mac could not find an all-day event at all, and the
/// events it *did* find were selected by a different rule than the iPhone's.
///
/// The all-day exclusion was not deliberate. macOS's `fetchEvents` / `fetchAllDayEvents` pair
/// genuinely does split on `isAllDay`, because the timeline day canvas and the all-day banner are
/// two surfaces that must not draw each other's events — but neither of them goes through search,
/// and search has one result list with nothing to double-count. The one macOS caller that resolves
/// a picked search result back to an `EKEvent`, `macOSRootCommandActionSupport`, went through this
/// same function, so an all-day event could not be *opened* either.
///
/// Both platforms now call `results(from:query:now:)`. Keep it that way: two `searchEvents` bodies
/// spelling the same intent is exactly how the divergence above happened.
nonisolated enum CadenceCalendarEventSearchSupport {
    /// Title first: `CadenceSearchMatcher` scores the first field as the title and weights a
    /// prefix hit there far above one in the body.
    ///
    /// [[T-16942]]: the title the row draws ("Untitled Event" for a blank one), as `rankingFields`
    /// already scores -- the raw title let a blank event's notes stand in as its title, and
    /// `untitled` did not find the row that says it.
    ///
    /// [[T-18537]]: the location is searched too, as Apple Calendar's own search does -- the capture
    /// card and both event editors let the user type one, and "blue bottle" found nothing. It sits
    /// after notes as body text, so a title hit still ranks first.
    static func searchFields(for event: EKEvent) -> [String] {
        [
            CadenceEventTitleSupport.displayTitle(event.title),
            event.notes ?? "",
            event.location ?? "",
            event.calendar?.title ?? ""
        ]
    }

    /// **[[T-12803]]: the fields a matched event is RANKED on, on both platforms** -- the drawn
    /// title, then `searchFields`' notes, location and calendar, then the row's own day-and-time line.
    ///
    /// iOS Search scored `[title, notes, calendar, day · time]` from a list hand-built in the view
    /// while Cmd+K re-scored the row on the two lines it draws, so an event `results` found through
    /// its notes scored no match on the Mac, sank to `Int.min` and read A to Z ([[T-8201]]: one
    /// query over one calendar, two orders). Both now read this one list; the day-and-time line is
    /// passed in because each platform draws its own spelling of it, and `CadenceSearchMatcher`
    /// strips the separator. The gate stays `searchFields` -- this list is a superset of it, so
    /// everything the gate finds still scores.
    static func rankingFields(for event: EKEvent, dayTimeLine: String) -> [String] {
        [CadenceEventTitleSupport.displayTitle(event.title)]
            + searchFields(for: event).dropFirst()
            + [dayTimeLine]
    }

    static func matches(query: String, event: EKEvent) -> Bool {
        CadenceSearchMatcher.matchScore(query: query, fields: searchFields(for: event)) != nil
    }

    /// **[[T-15554]]: the one window both `searchEvents` callers ask for, idle or searching.**
    ///
    /// iOS Search asked for `0` back / `30` ahead with nothing typed while Cmd+K asked for the
    /// managers' `60` / `365` defaults, so a quiet month read "nothing coming up" on the phone and
    /// listed the next events on the Mac over the same calendars ([[T-8201]]). The idle list is
    /// already narrowed by `isUpcoming` below, so asking for the past costs nothing it shows.
    /// Both managers' defaults, iOS Search and Cmd+K all read these two constants.
    static let windowPastDays = 60
    static let windowFutureDays = 365

    /// An empty query means "what is coming up", not "everything in the window" — the window
    /// reaches `windowPastDays` into the past, which is not a useful thing to list unprompted.
    static func isUpcoming(_ event: EKEvent, now: Date) -> Bool {
        (event.endDate ?? now) >= now
    }

    /// The start this file orders on: `startDate`, or the occurrence's own date when EventKit hands
    /// back a series member with no start of its own.
    static func startInstant(of event: EKEvent) -> Date {
        event.startDate ?? event.occurrenceDate ?? Date.distantFuture
    }

    /// The identity leg of `precedes` — **`CadenceEventNoteSupport.rawIdentifier`**, not a second
    /// spelling of it.
    ///
    /// It was two re-typed lines until T-403. `CadenceEventNoteSupport` owns what an event
    /// identifier *is*, and the reason this could not simply call it was isolation, not intent:
    /// `precedes` is handed to `sorted(by:)` from `iOSCalendarManager.fetchEvents` as a plain
    /// function value, so it must stay `nonisolated`, and `rawIdentifier` was main-actor isolated
    /// under `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`. The fix is on the owner: `rawIdentifier`
    /// is `nonisolated` now, so the borrow is free and the copy is gone. That file's header argues
    /// against a *third* copy of an identity predicate; this was the fourth.
    ///
    /// The one behavioural difference the borrow brings is the case a re-spelling could not reach:
    /// an event with neither an `eventIdentifier` nor a `calendarItemIdentifier` used to sort under
    /// the empty string, and now gets `rawIdentifier`'s deterministic fallback. EventKit mints a
    /// `calendarItemIdentifier` for even a never-saved `EKEvent`, so this is a hole being closed
    /// rather than a case being changed.
    ///
    /// Still **not** `identifier(for:)`: that appends an `#occurrence=` suffix, and occurrences of
    /// one series differ in `startInstant`, which is compared first — so the suffix could never
    /// break a tie this leg is asked to break. The comparator stays exposed field-by-field below,
    /// so the leg can be pinned against chosen identities rather than against whatever EventKit
    /// happens to mint.
    static func identity(of event: EKEvent) -> String {
        CadenceEventNoteSupport.rawIdentifier(for: event)
    }

    /// **T-373.** A **total** order: start, then title, then identity.
    ///
    /// It was called total while it stopped at title. Two events sharing a start *and* a title are
    /// not the exotic case the name implied they were — a recurring meeting fetched across a window
    /// gives one per occurrence, an all-day event starts at midnight like every other all-day
    /// event, and a calendar subscribed to twice yields the same meeting twice. Tied, `sorted` was
    /// free to return either arrangement, so the Mac's Cmd+K results and the iPhone's event list
    /// could reorder themselves between two identical reads.
    ///
    /// Deliberately not a `Comparable` conformance on some wrapper, for the reason
    /// `CadenceMCPOrdering.precedes` gives: the title leg is case-insensitive while a synthesized
    /// `==` would not be, which would leave `"standup"` and `"Standup"` neither ordered nor equal.
    static func precedes(_ lhs: EKEvent, _ rhs: EKEvent) -> Bool {
        isOrderedBefore(
            lhsStart: startInstant(of: lhs),
            lhsTitle: lhs.title ?? "",
            lhsIdentity: identity(of: lhs),
            rhsStart: startInstant(of: rhs),
            rhsTitle: rhs.title ?? "",
            rhsIdentity: identity(of: rhs)
        )
    }

    /// The comparator over the three fields it reads, so a test can pin every leg — the identity
    /// one included — without an `EKEventStore` that has saved anything. The same shape
    /// `CadenceCalendarSorting.isOrderedBefore` uses, and for the same reason.
    static func isOrderedBefore(
        lhsStart: Date,
        lhsTitle: String,
        lhsIdentity: String,
        rhsStart: Date,
        rhsTitle: String,
        rhsIdentity: String
    ) -> Bool {
        if lhsStart != rhsStart { return lhsStart < rhsStart }
        let titles = lhsTitle.localizedCaseInsensitiveCompare(rhsTitle)
        if titles != .orderedSame { return titles == .orderedAscending }
        return lhsIdentity < rhsIdentity
    }

    /// What a matched event is RANKED by in a searching Events section, field by field so a test
    /// can state every leg without an `EKEventStore` that has saved anything.
    struct SearchRankKey: Equatable {
        let score: Int
        /// `isUpcoming` at the ranking instant -- the idle list's own test, so "upcoming" means one
        /// thing on this screen whether or not anything is typed.
        let isUpcoming: Bool
        let start: Date
        let title: String
        let identity: String
    }

    /// **[[T-14622]]: the Events section's search order on both platforms** -- score, then time,
    /// then title, then identity. Cmd+K (`GlobalSearchIndexSupport.eventResults`) and iOS Search
    /// (`iOSSearchIndexSupport.rankedEventResults`) both rank through `rankMatches`, which sorts on
    /// this.
    ///
    /// The time leg: upcoming occurrences (still running included) before past ones; upcoming
    /// soonest first, past most-recent first. Every occurrence of a recurring series scores and
    /// titles alike, so under `CadenceSearchMatcher.rank` the order fell to the identity leg, whose
    /// `#occurrence=<yyyy-MM-dd>` suffix sorts from the START of the 60-days-back window: "standup"
    /// listed the standups of two months ago and hid the next one behind "N more results". It
    /// comes before title so two same-titled series ("1:1") interleave by date instead of listing
    /// one series whole before the other. Identity stays the last leg, so the order is still total.
    static func isRankedBefore(_ lhs: SearchRankKey, _ rhs: SearchRankKey) -> Bool {
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        if lhs.isUpcoming != rhs.isUpcoming { return lhs.isUpcoming }
        if lhs.start != rhs.start { return lhs.isUpcoming ? lhs.start < rhs.start : lhs.start > rhs.start }
        let titles = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        if titles != .orderedSame { return titles == .orderedAscending }
        return lhs.identity < rhs.identity
    }

    /// Rank pre-scored event matches by `isRankedBefore`. Decorate-sort-undecorate, as
    /// `CadenceSearchMatcher.rank` does, so each key is built once per item. The row's own drawn
    /// title and id are passed in, so the title and identity legs are the ones the row shows.
    static func rankMatches<Item>(
        _ items: [Item],
        now: Date,
        event: (Item) -> EKEvent,
        score: (Item) -> Int,
        title: (Item) -> String,
        identity: (Item) -> String
    ) -> [Item] {
        items
            .map { item in
                let matched = event(item)
                return (item: item, key: SearchRankKey(
                    score: score(item),
                    isUpcoming: isUpcoming(matched, now: now),
                    start: startInstant(of: matched),
                    title: title(item),
                    identity: identity(item)
                ))
            }
            .sorted { isRankedBefore($0.key, $1.key) }
            .map(\.item)
    }

    /// Resolve a picked search result back to its `EKEvent`.
    ///
    /// This is the *inverse* of `results(from:query:now:)`, not a use of it. The identifier already
    /// names exactly one event, so every filter search applies is wrong here — and one of them was
    /// actively harmful: `macOSRootCommandActionSupport` resolved a Cmd+K event result by calling
    /// `searchEvents(matching: "")` and scanning the answer, which took the `isUpcoming` branch
    /// above. Search reaches 60 days into the past, so a finished event could be *found* and then
    /// not *opened* — picking it navigated nowhere and silently dropped you on today's calendar.
    ///
    /// Recurrence is why this scans the fetched window rather than asking `EKEventStore` for the
    /// identifier: a search result carries an *occurrence* identifier, and
    /// `EKEventStore.event(withIdentifier:)` hands back the series' base event, whose `startDate`
    /// is the first occurrence rather than the one that was picked.
    ///
    /// `@MainActor` inside an otherwise `nonisolated` enum because `CadenceEventNoteSupport` — the
    /// single owner of what an event identifier *is* — is main-actor isolated under the app's
    /// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`. Borrowing the identity rule and paying for the
    /// isolation is the trade this file already argues for elsewhere; re-spelling `identifier ==`
    /// here to stay nonisolated would be a fourth copy of a predicate that has shipped wrong three
    /// times. The only caller is a main-actor command handler, so nothing is given up.
    @MainActor
    static func event(from events: [EKEvent], identifier: String) -> EKEvent? {
        guard !identifier.isEmpty else { return nil }
        return events.first { CadenceEventNoteSupport.matches($0, identifier: identifier) }
    }

    static func results(from events: [EKEvent], query: String, now: Date = Date()) -> [EKEvent] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = trimmed.isEmpty
            ? events.filter { isUpcoming($0, now: now) }
            : events.filter { matches(query: trimmed, event: $0) }
        return filtered.sorted(by: precedes)
    }
}
