import Darwin
import Dispatch
import Foundation
import SwiftData

/// Fixed-format content budgets shared by providers and views; these count selected entries,
/// not pixels measured after WidgetKit lays out the view.
nonisolated enum CadenceWidgetFamilyLayout: CaseIterable, Sendable {
    case small, medium, large, extraLarge

    /// `.medium` is 2, not 3. Three rows plus a header needed about 215pt against the ~134pt a
    /// `systemMedium` tile actually gives the view, so the header was pushed off the top and the
    /// third row sliced by the bottom edge (T-7121). This is still an entry count and still
    /// carries the caveat above; what makes 2 the right count is that the drawn result was looked
    /// at on both standing simulators, not that the arithmetic came out.
    var todayTaskLimit: Int {
        switch self {
        case .small: 1
        case .medium: 2
        case .large: 2
        case .extraLarge: 8
        }
    }

    /// Whether a Today task row drops a container name that does not fit WHOLE (pill alone)
    /// rather than truncating it. Only the iPad extra-large columns: they are narrow enough that
    /// truncation left a two-character stub, `[S` (T-7126). The medium rows and the large queue
    /// card share the same row and are wide enough that a truncated name still reads, so there it
    /// truncates as it did before `eff2f35b` (T-7211 (b)).
    ///
    /// [[T-7421]] (3), owner-decided 2026-11-02: between the two, the extra-large row keeps a
    /// TRUNCATING middle option once the name can have at least
    /// `todayRowTruncatedContainerNameMinimumEms` caption ems beside the pill, and drops it only
    /// below that. The medium and large rows truncate the same overflow, and a truncated name
    /// still identifies the list where a missing one says nothing; the floor is what keeps
    /// T-7126's two-character `[S` stub out.
    var todayRowDropsContainerNameThatDoesNotFit: Bool { self == .extraLarge }

    /// The narrowest a truncated container name may be drawn on a row that otherwise drops it, in
    /// multiples of the caption size: four ems is ~38pt at the extra-large 9.5pt caption, room for
    /// about five characters and the ellipsis -- well past T-7126's two-character stub.
    static let todayRowTruncatedContainerNameMinimumEms: Double = 4

    /// The floor `countChip` may shrink a Calendar day's `d`/`p` chip to. `systemSmall` draws the
    /// two chips side by side in one ~30pt line (iPhone; ~34pt on the iPad), and at 0.9 a two-digit
    /// count truncated: `12d 3p` is ~35pt of 9pt glyphs, `12d 12p` ~40pt. 0.75 fits `12d 12p`.
    /// Every other family stacks the chips, each needing at most ~17pt, so it keeps 0.9 (T-7211 (a)).
    var calendarCountChipMinimumScaleFactor: Double { self == .small ? 0.75 : 0.9 }

    var habitLimit: Int {
        switch self {
        case .small: 2
        case .medium: 3
        case .large, .extraLarge: 8
        }
    }

    var habitColumns: Int { self == .small ? 2 : 3 }

    var calendarDayLimit: Int {
        switch self {
        case .small: 3
        case .medium: 6
        case .large, .extraLarge: 14
        }
    }

    var milestoneGoalLimit: Int {
        switch self {
        case .small: 1
        case .medium: 3
        case .large, .extraLarge: 5
        }
    }
}

nonisolated enum CadenceTodayWidgetSnapshotState: String, Hashable {
    case ready
    case empty
    case unavailable
}

nonisolated struct CadenceTodayWidgetTask: Identifiable, Hashable {
    let id: UUID
    let title: String
    let priorityRaw: String
    let dueDate: String
    let scheduledDate: String
    let containerName: String

    var deepLinkURL: URL {
        CadenceDeepLink.task(id).url
    }

    /// The row's place in today's work by the same comparisons `AppTask.todayStanding` makes.
    /// Only the gallery samples need it: a live row was already placed before it became one.
    func todayStanding(todayKey: String) -> CadenceTodayStanding? {
        CadenceTodayStanding.of(dueDate: dueDate, scheduledDate: scheduledDate, todayKey: todayKey)
    }
}

/// The Today widget's three badge counts, tallied by standing. **One tally for the live snapshot
/// and the gallery samples** ([[T-15442]]): the samples used to type `overdueCount: 1` beside
/// eight rows none of which was overdue, so the gallery's first picture of the widget drew
/// `1 overdue` above a due-today row.
nonisolated struct CadenceTodayWidgetStandingCounts: Hashable {
    private(set) var overdue = 0
    private(set) var dueToday = 0
    private(set) var planned = 0

    /// Exhaustive on purpose: the three counts must add up to the rows counted, and before T-353
    /// they did not -- a past-do task fell through all three branches, so a widget drawing one row
    /// could read "0 overdue, 0 due, 0 planned" beside it.
    mutating func add(_ standing: CadenceTodayStanding?) {
        switch standing {
        case .pastDue:
            overdue += 1
        case .dueToday:
            dueToday += 1
        case .pastDo, .doToday:
            // Yesterday's plan is still planned work; "Planned" is the badge it belongs under.
            planned += 1
        case nil:
            break // A row today has no claim on is not counted at all.
        }
    }
}

nonisolated struct CadenceTodayWidgetSnapshot: Hashable {
    let date: Date
    let dateKey: String
    let state: CadenceTodayWidgetSnapshotState
    let statusMessage: String?
    let totalCount: Int
    let overdueCount: Int
    let dueTodayCount: Int
    let scheduledTodayCount: Int
    let tasks: [CadenceTodayWidgetTask]
    var suppressionExpiresAt: Date? = nil
    /// How many tasks the app's Today lists under "Completed Today" for `dateKey`
    /// (`AppTask.isSettled(in:)`), plus any row this tile is still holding back as just ticked
    /// ([[T-18877]]). Additive and defaulted: the snapshot is built per timeline entry and never
    /// persisted, and a caller that does not supply it reads 0 -- the old "Nothing planned today".
    var completedTodayCount: Int = 0

    /// **The empty tile's title, by whether the day was finished or never started ([[T-18877]]).**
    /// The tile said "Nothing planned today" over a day whose every planned task had been ticked,
    /// while the app's Today listed them under "Completed Today" and its summary read "N done".
    /// Owner-rule decision (keeper `keeper2320`): a day with nothing open and something settled
    /// says `allDoneTitle`; an untouched day keeps `emptyTitle`.
    var emptyTitle: String {
        completedTodayCount > 0 ? CadenceTodayWidgetCopy.allDoneTitle : CadenceTodayWidgetCopy.emptyTitle
    }

    /// The extra-large widget's footer count -- `footerBar` is reached only from
    /// `extraLargeLayout`. **T-4980:** the view typed `"\(totalCount) tasks in view"` and so said
    /// "1 tasks in view" on a day with one task. **[[T-15441]]:** it also said "in view" of
    /// `totalCount`, the whole day, two cards below a `Visible` tile counting the drawn prefix
    /// (at most `todayTaskLimit`, 8), so a 12-task day read `Visible 8` and `12 tasks in view` on
    /// one tile. The label now names what it counts. Spelled with its own ternary rather than
    /// `CadencePluralization.phrase` because this file is compiled into the widget extension,
    /// which does not build that helper.
    var tasksTodayLabel: String {
        totalCount == 1 ? "1 task today" : "\(totalCount) tasks today"
    }

    var todayURL: URL {
        CadenceDeepLink.today.url
    }

    var isUnavailable: Bool {
        state == .unavailable
    }

    /// The bold figure beside "Today" in the widget header — **an em dash when the store could not
    /// be read**, never a number.
    ///
    /// **[[T-12332]].** `unavailableSnapshot()` zeroes every count, because there is nothing to
    /// count; the header printed `totalCount` flatly, so a freshly placed tile read "Today 0"
    /// directly above its own `unavailable` chip and "Widget needs Cadence". Zero is a fact about
    /// someone's day, and it was being asserted on the Home Screen at the one moment the extension
    /// has just said it cannot see their day — the same defect [[T-4980]] fixed in
    /// `tasksTodayLabel`, and fixed the same way: the string is the snapshot's, so one place
    /// decides it and a test can read it without a view.
    ///
    /// `tasksTodayLabel` needs no such guard — the extra-large widget draws its footer only in the
    /// `.ready` arm, while all four families draw this header before they branch.
    var headerCountLabel: String {
        isUnavailable ? "—" : "\(totalCount)"
    }
}

/// The words both widgets name their two task counts with, at every family ([[T-10002]]).
///
/// The Today and Calendar widgets used to spell the due-today count "due now", "due", "Due today"
/// and "Due", and the do-date count "planned", "scheduled" and "Scheduled". One word each now:
/// **due**, because "due now" claims a task due today is due this minute; **planned**, because
/// "scheduled" reads as a task's scheduled START TIME, which the app stores separately
/// (`scheduledStartMin`). The day strip's "d" and "p" chips are the same two words, abbreviated.
nonisolated enum CadenceWidgetCountWords {
    static let due = "due"
    static let planned = "planned"
    /// The capitalised forms, for a title above a number rather than a word after one.
    static let dueTitle = "Due"
    static let plannedTitle = "Planned"
    static let overdueTitle = "Overdue"

    static let overdue = "overdue"

    /// "3 due", "1 planned": the badge line's spelling of a count.
    static func badge(_ count: Int, _ word: String) -> String {
        "\(count) \(word)"
    }

    /// **Overdue is an alarm only when something is late ([[T-18040]]).** Both widgets drew a red
    /// `0 overdue` capsule, and red `Overdue 0` cards, on every medium and large tile of a
    /// caught-up user, while the Today tile's own small family already left the badge out at zero
    /// and the app's own empty board rail said a calm sentence instead. One rule for every family
    /// of both widgets: the badge is dropped at zero (as the small Today tile always did), and the
    /// fixed-slot metric card keeps its `0` but draws it in a quiet tint instead of red
    /// (`CadenceWidgetOverdueTint`).
    static func isOverdue(_ count: Int) -> Bool {
        count > 0
    }

    /// "2 overdue" when something is late, `nil` when nothing is -- the badge line leaves it out.
    static func overdueBadge(_ count: Int) -> String? {
        isOverdue(count) ? badge(count, overdue) : nil
    }
}

/// **The Today widget's sentences, in plain words ([[T-17785]]).**
///
/// The empty tile on a fresh install -- the first thing a home-screen Today widget says to anyone --
/// read "Your hot path is clear right now.", and the large tile's queue said "Keep the hot path
/// moving." "Hot path" is engineering slang for the code a program runs most; no screen in the
/// app says it, and a reader who is not a programmer has no way to know it means today's work.
/// Both lived as literals inside `TodayTasksWidgetView`, which the test target cannot compile, so
/// they sit here where a test can read the values.
nonisolated enum CadenceTodayWidgetCopy {
    static let emptyTitle = "Nothing planned today"
    /// The same empty tile once today's work is finished ([[T-18877]]): nothing open, and at least
    /// one task the app's Today lists under "Completed Today". "done" and "today" are the app's own
    /// words for that state -- its summary line's "N done" and its "Completed Today" heading.
    static let allDoneTitle = "All done today"
    /// Drawn at `systemSmall` only, under `emptyTitle` (the centred card on larger tiles drops it).
    static let emptyMessage = "Your day is clear right now."
    /// The large tile's second card, under the top task ([[T-17790]]: it read "Actionable queue").
    static let upNextTitle = "Up next"
    /// The top task's card at every size ([[T-18046]]: `systemSmall` headed it "Top task").
    static let priorityTitle = "Priority now"
    /// The extra-large tile's second queue column, beside `upNextTitle` ([[T-18046]]: the two
    /// columns read "On deck" / "Then" while the large tile called the same list "Up next").
    static let laterTitle = "Later"
    /// The extra-large focus strip's first tile, the top task's status.
    static let nowTitle = "Now"
    /// An empty column on the extra-large tile ([[T-17790]]: it read "No more tasks in this lane.").
    static let emptyColumnMessage = "Nothing else here."

    /// The subtitle of the large tile's queue card, by the most urgent state the rows under it hold.
    ///
    /// **[[T-18872]]:** the counts are the QUEUE's, not the snapshot's. The view passed the
    /// day's totals, which include the top task already drawn in the "Priority now" card above,
    /// so one overdue task over planned work read "Start with the overdue work, then clear what is
    /// due today." above a card holding neither, and one due task over a planned one read "Tasks
    /// are due today." above the planned one. The overdue sentence names due work only when the
    /// queue holds some, and one due task is spoken of in the singular.
    static func queueSubtitle(overdueCount: Int, dueTodayCount: Int) -> String {
        if overdueCount > 0 {
            return dueTodayCount > 0
                ? "Start with the overdue work, then clear what is due today."
                : "Start with the overdue work."
        }
        if dueTodayCount == 1 {
            return "A task is due today. Clear it first."
        }
        if dueTodayCount > 1 {
            return "Tasks are due today. Clear those first."
        }
        return "Planned work is lined up. Finish the top item, then keep momentum."
    }

    /// The queue card's subtitle tallied from the rows the card draws ([[T-18872]]).
    static func queueSubtitle(for queue: [CadenceTodayWidgetTask], todayKey: String) -> String {
        var counts = CadenceTodayWidgetStandingCounts()
        for task in queue {
            counts.add(task.todayStanding(todayKey: todayKey))
        }
        return queueSubtitle(overdueCount: counts.overdue, dueTodayCount: counts.dueToday)
    }

    /// **The extra-large tile's queue columns ([[T-18874]]).** The tile always drew two cards,
    /// "Up next" and "Later", each saying `emptyColumnMessage` when it had no rows -- so a day of
    /// one task drew the same sentence twice side by side, and a day of two drew "Later / Nothing
    /// else here." beside one populated column. A queue of at most one row is one column (empty
    /// or not); a longer one splits in two, the first column taking the odd row.
    static func queueColumns<Row>(_ queue: [Row]) -> [[Row]] {
        guard queue.count > 1 else { return [queue] }
        let midpoint = (queue.count + 1) / 2
        return [Array(queue.prefix(midpoint)), Array(queue.dropFirst(midpoint))]
    }
}

/// **A header badge before the view tints it ([[T-18871]]).** Both widgets printed `0 due`,
/// `0 planned` and `0 upcoming` on an empty tile, and the medium Today tile's only badge was a
/// fixed `N due` even on a day of planned work, so it read `0 due` over three planned rows. The
/// app's page headers already treat a zero as chrome (`CadencePageHeaderMetrics.drawsCountBadge`):
/// the absence of a badge is the zero state. [[T-18040]] applied that to the overdue badge
/// only; this applies it to every count badge of both widgets, in a type the test target compiles.
nonisolated struct CadenceWidgetCountBadge: Hashable {
    enum Kind: Hashable {
        case overdue, due, planned, upcoming

        var word: String {
            switch self {
            case .overdue: CadenceWidgetCountWords.overdue
            case .due: CadenceWidgetCountWords.due
            case .planned: CadenceWidgetCountWords.planned
            case .upcoming: "upcoming"
            }
        }
    }

    let kind: Kind
    let count: Int

    var text: String {
        CadenceWidgetCountWords.badge(count, kind.word)
    }

    /// The candidates that are not zero, in the order given, at most `limit` of them.
    static func nonZero(_ candidates: [CadenceWidgetCountBadge], limit: Int = .max) -> [CadenceWidgetCountBadge] {
        Array(candidates.filter { $0.count > 0 }.prefix(limit))
    }

    /// The Today tile's badge line: overdue, due, planned, each only when it is not zero, as many
    /// as the family has room for -- one at `systemSmall` (its rule since before [[T-18040]]),
    /// two at `systemMedium` (the two it always drew, so the inline line is no wider), all three
    /// above. So a planned-only day reads `3 planned` at medium, not `0 due`, and an empty tile
    /// draws no badge at all.
    static func today(overdue: Int, due: Int, planned: Int, limit: Int) -> [CadenceWidgetCountBadge] {
        nonZero(
            [
                CadenceWidgetCountBadge(kind: .overdue, count: overdue),
                CadenceWidgetCountBadge(kind: .due, count: due),
                CadenceWidgetCountBadge(kind: .planned, count: planned),
            ],
            limit: limit
        )
    }
}

nonisolated enum CadenceTodayWidgetSupport {
    nonisolated static func snapshot(
        modelContext: ModelContext,
        limit: Int = 3,
        probe: CadenceWidgetGenerationProbe? = nil
    ) throws -> CadenceTodayWidgetSnapshot {
        try snapshot(modelContext: modelContext, todayKey: currentTodayKey(), limit: limit, probe: probe)
    }

    /// The Today timeline's entries ([[T-18582]]): today's snapshot at `now` and the next day's at
    /// its start, both from ONE fetch, so the tile turns the day with no reload. The first entry is
    /// the one the reload policy and the probe read.
    nonisolated static func daySnapshots(
        modelContext: ModelContext,
        limit: Int = 3,
        now: Date = Date(),
        probe: CadenceWidgetGenerationProbe? = nil
    ) throws -> [(date: Date, snapshot: CadenceTodayWidgetSnapshot)] {
        let tasks = try modelContext.fetch(datedOpenTaskFetchDescriptor())
        let settledTasks = try settledTasks(modelContext: modelContext, sinceDayOf: CadenceWidgetDateSupport.dateKey(from: now))
        // `rows` stays the population Today ranks ([[T-1366]]); the settled candidates are a
        // day's handful and are not ranked.
        probe?.finished(.fetch, rows: tasks.count)
        let expirations = CadenceWidgetRefreshCenter.taskCompletionExpirations()
        let built = daySnapshots(
            from: tasks,
            settledTasks: settledTasks,
            limit: limit,
            now: now,
            suppressionExpirations: expirations
        )
        probe?.finished(.derive)
        return built
    }

    /// The pure half of `daySnapshots(modelContext:...)`: each entry's snapshot is built for the
    /// key of the day that entry draws, in `calendar`.
    nonisolated static func daySnapshots(
        from tasks: [AppTask],
        settledTasks: [AppTask] = [],
        limit: Int = 3,
        now: Date,
        calendar: Calendar = .current,
        suppressionExpirations: [UUID: Date] = [:]
    ) -> [(date: Date, snapshot: CadenceTodayWidgetSnapshot)] {
        CadenceWidgetDayTurnTimeline.entries(now: now, calendar: calendar) { day in
            snapshot(
                from: tasks,
                settledTasks: settledTasks,
                todayKey: CadenceWidgetDateSupport.dateKey(from: day, calendar: calendar),
                calendar: calendar,
                limit: limit,
                suppressedTaskIDs: Set(suppressionExpirations.keys),
                suppressionExpirations: suppressionExpirations
            )
        }
    }

    /// `probe` is [[T-1366]]'s instrument and nothing else: with it left `nil` — which is every
    /// caller outside the four timeline providers — this reads exactly as it did before, and with
    /// one supplied the store fetch and the in-memory derivation are timed apart and the row count
    /// the fetch materialised is recorded. The count is the population Today *ranks*, not the
    /// prefix it draws; `CadenceTodayWidgetSupport.datedOpenTaskFetchDescriptor()` is a deliberate
    /// superset and this is the first thing that says how big a superset it is.
    nonisolated static func snapshot(
        modelContext: ModelContext,
        todayKey: String,
        limit: Int = 3,
        probe: CadenceWidgetGenerationProbe? = nil
    ) throws -> CadenceTodayWidgetSnapshot {
        let tasks = try modelContext.fetch(datedOpenTaskFetchDescriptor())
        let settledTasks = try settledTasks(modelContext: modelContext, sinceDayOf: todayKey)
        // `rows` stays the population Today ranks ([[T-1366]]); the settled candidates are a
        // day's handful and are not ranked.
        probe?.finished(.fetch, rows: tasks.count)
        let expirations = CadenceWidgetRefreshCenter.taskCompletionExpirations()
        let built = snapshot(
            from: tasks,
            settledTasks: settledTasks,
            todayKey: todayKey,
            limit: limit,
            suppressedTaskIDs: Set(expirations.keys),
            suppressionExpirations: expirations
        )
        probe?.finished(.derive)
        return built
    }

    /// `settledTasks` are candidates for the day's "Completed Today" count -- any superset will do
    /// (`settledTaskFetchDescriptor(since:)`'s rows), since each is kept only by
    /// `AppTask.isSettled(in:)` for `todayKey`'s day, the predicate the app's Today lists by.
    nonisolated static func snapshot(
        from tasks: [AppTask],
        settledTasks: [AppTask] = [],
        todayKey: String,
        calendar: Calendar = .current,
        limit: Int = 3,
        suppressedTaskIDs: Set<UUID> = [],
        suppressionExpirations: [UUID: Date] = [:]
    ) -> CadenceTodayWidgetSnapshot {
        let visibleLimit = max(limit, 0)
        var totalCount = 0
        var counts = CadenceTodayWidgetStandingCounts()
        var visibleTasks: [CadenceTodayWidgetTask] = []
        visibleTasks.reserveCapacity(visibleLimit)
        var suppressionExpiresAt: Date?
        var completedTodayIDs = Set<UUID>()
        if let dayRange = AppTask.calendarDayRange(for: todayKey, calendar: calendar) {
            for task in settledTasks where task.isSettled(in: dayRange) {
                completedTodayIDs.insert(task.id)
            }
        }

        for task in todayTasks(from: tasks, todayKey: todayKey) {
            if suppressedTaskIDs.contains(task.id) {
                if let expiration = suppressionExpirations[task.id] {
                    suppressionExpiresAt = min(suppressionExpiresAt ?? expiration, expiration)
                }
                // A row the tile is hiding because it was just ticked here is today's finished
                // work whose save the store has not shown yet -- the tile must not call that day
                // untouched for the 90 seconds it hides it.
                completedTodayIDs.insert(task.id)
                continue
            }
            totalCount += 1
            // The badges read the shared standing rather than the dates a third time; `nil` is
            // unreachable here, since `todayTasks` drops anything with no standing.
            counts.add(task.todayStanding(todayKey: todayKey))

            if visibleTasks.count < visibleLimit {
                visibleTasks.append(widgetTask(task))
            }
        }

        let state: CadenceTodayWidgetSnapshotState = totalCount == 0 ? .empty : .ready

        return CadenceTodayWidgetSnapshot(
            date: Date(),
            dateKey: todayKey,
            state: state,
            statusMessage: nil,
            totalCount: totalCount,
            overdueCount: counts.overdue,
            dueTodayCount: counts.dueToday,
            scheduledTodayCount: counts.planned,
            tasks: visibleTasks,
            suppressionExpiresAt: suppressionExpiresAt,
            completedTodayCount: completedTodayIDs.count
        )
    }

    /// Sample rows in the order the live list would draw them: rows today has no claim on dropped,
    /// then by standing and priority as `todayTasks` ranks. The sort is stable, so equal rows keep
    /// the order they were written in -- the stand-in for `TaskOrdering`'s tie-break, which needs
    /// an `AppTask`.
    nonisolated static func sampleTodayRows(
        _ rows: [CadenceTodayWidgetTask],
        todayKey: String
    ) -> [CadenceTodayWidgetTask] {
        rows.enumerated()
            .compactMap { offset, row -> (row: CadenceTodayWidgetTask, rank: Int, priorityRank: Int, offset: Int)? in
                guard let standing = row.todayStanding(todayKey: todayKey) else { return nil }
                return (row, standing.rawValue, (TaskPriority(rawValue: row.priorityRaw) ?? .none).rank, offset)
            }
            .sorted { lhs, rhs in
                if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                if lhs.priorityRank != rhs.priorityRank { return lhs.priorityRank > rhs.priorityRank }
                return lhs.offset < rhs.offset
            }
            .map(\.row)
    }

    /// **A gallery or debug sample built from its rows, never beside them** ([[T-15442]]). The
    /// Today widget's gallery placeholder and the macOS debug renderer each typed
    /// `overdueCount: 1, dueTodayCount: 2, scheduledTodayCount: 5` over eight rows that were 0 / 2
    /// / 6, so the first picture of the widget showed overdue work it did not have. The total and
    /// the three badges here are tallied from the rows by `CadenceTodayWidgetStandingCounts`, the
    /// tally `snapshot(from:)` makes, and the drawn prefix is `limit` long as it is there.
    nonisolated static func sampleSnapshot(
        rows: [CadenceTodayWidgetTask],
        todayKey: String,
        limit: Int,
        date: Date = Date()
    ) -> CadenceTodayWidgetSnapshot {
        let todayRows = sampleTodayRows(rows, todayKey: todayKey)
        var counts = CadenceTodayWidgetStandingCounts()
        for row in todayRows {
            counts.add(row.todayStanding(todayKey: todayKey))
        }
        return CadenceTodayWidgetSnapshot(
            date: date,
            dateKey: todayKey,
            state: todayRows.isEmpty ? .empty : .ready,
            statusMessage: nil,
            totalCount: todayRows.count,
            overdueCount: counts.overdue,
            dueTodayCount: counts.dueToday,
            scheduledTodayCount: counts.planned,
            tasks: Array(todayRows.prefix(max(limit, 0)))
        )
    }

    nonisolated static let fullUnavailableMessage = "Open Cadence once to finish setting up your shared widget data."

    /// The `systemSmall` sentence. **[[T-12335]], seen on an 11" iPad home screen:** below the
    /// two-line `Widget needs Cadence` title and above the `Open Cadence` link, the small tile has
    /// one ~25-character line of 10pt text for the message, and the full sentence drew
    /// `Open Cadence once to fini...`. The link directly beneath already names the app, so the
    /// short form keeps the meaning (open it once, and that sets it up) in a line that fits.
    nonisolated static let compactUnavailableMessage = "Open once to set up."

    /// Which of the two sentences a family's unavailable tile says. `full` is the caller's own
    /// larger-family sentence: [[T-12381]] the Calendar widget draws the same
    /// `CadenceWidgetStateCard` and shares this choice, but keeps its own wording above `.small`.
    nonisolated static func unavailableMessage(
        for layout: CadenceWidgetFamilyLayout,
        full: String = fullUnavailableMessage
    ) -> String {
        switch layout {
        case .small: compactUnavailableMessage
        case .medium, .large, .extraLarge: full
        }
    }

    nonisolated static func unavailableSnapshot(
        todayKey: String = currentTodayKey(),
        message: String = fullUnavailableMessage
    ) -> CadenceTodayWidgetSnapshot {
        CadenceTodayWidgetSnapshot(
            date: Date(),
            dateKey: todayKey,
            state: .unavailable,
            statusMessage: message,
            totalCount: 0,
            overdueCount: 0,
            dueTodayCount: 0,
            scheduledTodayCount: 0,
            tasks: []
        )
    }

    nonisolated static func recommendedReloadDate(
        for snapshot: CadenceTodayWidgetSnapshot,
        referenceDate: Date = Date()
    ) -> Date {
        let regularReload = CadenceWidgetReloadPolicy.recommendedReloadDate(
            referenceDate: referenceDate,
            isUnavailable: snapshot.state == .unavailable,
            isEmpty: snapshot.state == .empty,
            readyInterval: 15 * 60,
            emptyInterval: 30 * 60
        )
        guard let expiration = snapshot.suppressionExpiresAt else { return regularReload }
        return min(regularReload, max(referenceDate, expiration))
    }

    /// The widget's Today list — **the app's Today scope, in the app's Today rank order**, with a
    /// priority tie-break of its own on top.
    ///
    /// Both of those used to be spelled here: a local `rank` with no past-do branch and a
    /// `rank < 3` membership test. So an unfinished task planned for an earlier day with no due
    /// date was on the app's Today page and missing from this list — and from the Calendar
    /// widget's "Next up", which is `.first` of this same call. That is T-353, and the reason it
    /// was two definitions rather than one missed case is that `Cadence/Shared/` is not compiled
    /// into `CadenceWidgets`. `AppTask.isTodayWork` / `todayStanding` are in `Models/`, which is,
    /// so this and `CadenceTaskQuerySupport.activeTodayTasks` now read the same rule.
    nonisolated static func todayTasks(
        from tasks: [AppTask],
        todayKey: String
    ) -> [AppTask] {
        tasks.compactMap { task -> (task: AppTask, rank: Int, priorityRank: Int)? in
            guard task.isTodayWork(todayKey: todayKey),
                  let standing = task.todayStanding(todayKey: todayKey) else { return nil }
            return (task, standing.rawValue, task.priority.rank)
        }
            .sorted { lhs, rhs in
                if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                if lhs.priorityRank != rhs.priorityRank {
                    return lhs.priorityRank > rhs.priorityRank
                }
                // The shared tie-break rather than a bare `order`. A widget renders the first
                // few rows of this list, so an unstable tail is the difference between "the
                // widget updated" and "the widget shuffled".
                return TaskOrdering.fallbackPrecedes(lhs.task, rhs.task)
            }
            .map(\.task)
    }

    private nonisolated static func widgetTask(_ task: AppTask) -> CadenceTodayWidgetTask {
        CadenceTodayWidgetTask(
            id: task.id,
            title: CadenceTitleNormalization.display(task.title, fallback: CadenceTitleNormalization.defaultCompactTitle),
            priorityRaw: task.priority.rawValue,
            dueDate: task.dueDate,
            scheduledDate: task.scheduledDate,
            containerName: listLabel(for: task)
        )
    }

    /// The list a widget row names ([[T-17067]]): a blank or whitespace-only area or project name
    /// reads "Untitled Area" / "Untitled Project", as Today's group heading, the row's list chip and
    /// the rollover banner name it ([[T-11892]], [[T-14001]], [[T-16283]]). The row read the raw
    /// `AppTask.containerName`, so a blank-named list drew no pill (and a whitespace one an empty
    /// capsule) beside a task the app's Today files under "Untitled Project". An Inbox task still
    /// answers "" and draws no pill, as before. `CadenceTitleNormalization` rather than
    /// `CadenceBoardCardMetadata.listTitle`: this file is compiled into the widget extension, which
    /// builds `Models/` and not `Shared/`.
    nonisolated static func listLabel(for task: AppTask) -> String {
        if let project = task.project {
            return CadenceTitleNormalization.display(project.name, fallback: CadenceTitleNormalization.defaultProjectName)
        }
        if let area = task.area {
            return CadenceTitleNormalization.display(area.name, fallback: CadenceTitleNormalization.defaultAreaName)
        }
        return ""
    }

    /// **Open work carrying at least one date** — the population every date-driven widget reads,
    /// and a deliberate superset of any one day's scope, deliberately ignorant of what day it is.
    ///
    /// A `#Predicate` is a macro compiled to a store query; it cannot call
    /// `AppTask.isTodayWork(todayKey:)`, so this is the one place a Today rule *could* only exist
    /// as a second copy. It used to be one: three date terms with no past-do branch, which is why
    /// fixing `todayTasks` alone would have left the shipping widget still missing the task —
    /// the row never reached it. So the date terms are gone rather than corrected. What is left
    /// says only "unfinished, and carrying at least one date", which every standing in
    /// `CadenceTodayStanding` implies and no future edit to that rule can outgrow.
    ///
    /// **The Calendar widget fetches through this too** ([[T-1366]]), which is why the name no
    /// longer says "today": all four of that widget's output terms — the day strip's due and
    /// scheduled counts, the overdue count and "Next up" — read a task only through a non-empty
    /// `dateKey` comparison or through `todayTasks`, and all four sit behind its own
    /// `!isDone && !isCancelled` filter. So a row this predicate drops could not have reached any
    /// of them, and dropping it in the store rather than in memory is the same snapshot for less.
    ///
    /// Internal rather than `private` so a test can drive the store query and the in-memory scope
    /// from one fixture set and require the same ids —
    /// `theWidgetsStoreQueryKeepsEveryTaskItsTodayScopeAdmits`.
    nonisolated static func datedOpenTaskFetchDescriptor() -> FetchDescriptor<AppTask> {
        let doneStatus = TaskStatus.done.rawValue
        let cancelledStatus = TaskStatus.cancelled.rawValue

        let predicate = #Predicate<AppTask> { task in
            task.statusRaw != doneStatus &&
            task.statusRaw != cancelledStatus &&
            (task.dueDate != "" || task.scheduledDate != "")
        }

        return FetchDescriptor<AppTask>(predicate: predicate)
    }

    /// **Work settled at or after the start of `dateKey`'s day** -- the candidates for the day's
    /// "Completed Today" count ([[T-18877]]), and only those, so the widget never materialises the
    /// user's whole logbook. A superset of the day by design: no upper bound, so one fetch serves
    /// both entries of `daySnapshots`, and `AppTask.isSettled(in:)` decides membership in memory
    /// (it also tests the archive wind-down, which a store query cannot).
    nonisolated static func settledTaskFetchDescriptor(since start: Date) -> FetchDescriptor<AppTask> {
        let doneStatus = TaskStatus.done.rawValue
        let cancelledStatus = TaskStatus.cancelled.rawValue

        let predicate = #Predicate<AppTask> { task in
            (task.statusRaw == doneStatus || task.statusRaw == cancelledStatus) &&
            (task.completedAt.flatMap { $0 >= start } ?? false)
        }

        return FetchDescriptor<AppTask>(predicate: predicate)
    }

    private nonisolated static func settledTasks(modelContext: ModelContext, sinceDayOf dateKey: String) throws -> [AppTask] {
        guard let dayRange = AppTask.calendarDayRange(for: dateKey) else { return [] }
        return try modelContext.fetch(settledTaskFetchDescriptor(since: dayRange.lowerBound))
    }

    private nonisolated static func currentTodayKey() -> String {
        CadenceWidgetDateSupport.dateKey(from: Date())
    }
}

/// The reload-timing rule every widget's `recommendedReloadDate` shares (T-851).
///
/// Three of the four `Cadence*WidgetSupport` types already computed the same shape by hand: a
/// fallback interval keyed by state, clamped to no later than the next midnight so a widget that
/// goes stale right before a day turns over asks to reload once it does. **Asks, not gets**
/// ([[T-18582]]): WidgetKit treats the date as a request it may defer under a daily budget, so the
/// day itself turns on the second timeline entry `CadenceWidgetDayTurnTimeline` adds, and this
/// reload only refreshes the rows behind it. Milestone
/// Momentum's own copy never adopted the clamp — it returned `referenceDate.addingTimeInterval(_:)`
/// unbounded, so an empty pool at 23:50 reloaded around 00:50 the next day instead of 00:01. Widgets
/// ship inside the submitted binary, so that is not a hypothetical: it is a stale home screen a real
/// user can see for the better part of an hour after midnight, on the one widget that duplicated the
/// rule instead of sharing it.
///
/// Takes the two intervals a caller actually varies — `readyInterval` and `emptyInterval` — rather
/// than a whole state enum, because each support type declares its own `SnapshotState` and none of
/// the four needs another to agree with. `unavailableInterval` defaults to the one value every
/// existing caller already used.
nonisolated enum CadenceWidgetReloadPolicy {
    nonisolated static func recommendedReloadDate(
        referenceDate: Date = Date(),
        isUnavailable: Bool,
        isEmpty: Bool,
        readyInterval: TimeInterval,
        emptyInterval: TimeInterval,
        unavailableInterval: TimeInterval = 5 * 60
    ) -> Date {
        let calendar = Calendar.current
        let nextStartOfDay = calendar.startOfDay(
            for: calendar.date(byAdding: .day, value: 1, to: referenceDate) ?? referenceDate
        ).addingTimeInterval(60)

        let fallbackInterval: TimeInterval = isUnavailable ? unavailableInterval : (isEmpty ? emptyInterval : readyInterval)
        return min(referenceDate.addingTimeInterval(fallbackInterval), nextStartOfDay)
    }
}

/// **The day a widget draws turns on a timeline entry, not on a reload** ([[T-18582]]).
///
/// The Today and Calendar providers handed WidgetKit one entry built for `Date()` and asked for a
/// reload by next midnight + 60s. A reload date is a request WidgetKit may defer under its daily
/// budget, and the ready cadence (every 15 / 20 minutes) spends a lot of that budget, so a tile
/// could keep yesterday's list, its "Due today" counts and a strip highlighting yesterday into the
/// next morning. Entries already in a timeline are shown at their dates and cost no reload, so each
/// timeline now carries a second entry, dated at the next start of day and built from the same
/// fetched rows for that day. The reload policy is unchanged and still refreshes the rows.
nonisolated enum CadenceWidgetDayTurnTimeline {
    /// The start of the day after the one `now` falls in, in `calendar`. Built from the start of
    /// today rather than `now + 1 day`, so a DST day of 23 or 25 hours still lands on midnight.
    nonisolated static func nextStartOfDay(after now: Date, calendar: Calendar = .current) -> Date? {
        let today = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }
        return calendar.startOfDay(for: tomorrow)
    }

    /// The entries a day-keyed timeline carries: one at `now` drawing today, and one at the next
    /// start of day drawing that day. `day` is the start of the day an entry draws.
    nonisolated static func entryDays(
        now: Date,
        calendar: Calendar = .current
    ) -> [(date: Date, day: Date)] {
        let today = calendar.startOfDay(for: now)
        guard let next = nextStartOfDay(after: now, calendar: calendar), next > now else {
            return [(now, today)]
        }
        return [(now, today), (next, next)]
    }

    /// `entryDays`, each built into a snapshot by `build`, which is handed the start of the day
    /// the entry draws.
    nonisolated static func entries<Snapshot>(
        now: Date,
        calendar: Calendar = .current,
        build: (Date) -> Snapshot
    ) -> [(date: Date, snapshot: Snapshot)] {
        entryDays(now: now, calendar: calendar).map { (date: $0.date, snapshot: build($0.day)) }
    }
}

/// The widget target's date vocabulary.
///
/// **Everything here now forwards to `DateFormatters`.** This enum was originally a hand-rolled
/// copy because `DateFormatters` was main-actor isolated and widget timeline providers run off the
/// main actor — but the T-87 sweep marked that enum `nonisolated`, and `Cadence/Shared/`
/// `DateFormatters.swift` is compiled into `CadenceWidgets` alongside this file. So the workaround
/// outlived its reason, and what was left of it was a second set of date formats that drifted:
/// the labels below were built with `date.formatted(...)`, which follows `Locale.current`, so a
/// widget on a French phone rendered `SAM.` and `15 août` beside the app's English chrome on the
/// same home screen. The pinned formatters are the whole point of that file.
nonisolated enum CadenceWidgetDateSupport {
    /// Calendar-injectable core. The `Calendar.current` convenience below is what the widget
    /// actually calls, but a test host is always Gregorian, so without a seam no assertion here
    /// can tell a correct implementation from one that reads `Calendar.current`'s components.
    ///
    /// The Gregorian forcing that keeps these keys matching the store lives in
    /// `DateFormatters.storageCalendar(inheritingTimeZoneFrom:)`, which documents the Buddhist /
    /// Japanese / Islamic keys a `Calendar.current` read produced. This enum used to re-expose
    /// that as a forwarding member of its own; the collapse in `0e78c5b` left it with no callers,
    /// and T-453 removed it. Reach for `DateFormatters` directly if a widget ever needs it again.
    nonisolated static func dateKey(from date: Date, calendar: Calendar) -> String {
        DateFormatters.dateKey(from: date, calendar: calendar)
    }

    nonisolated static func dateKey(from date: Date) -> String {
        dateKey(from: date, calendar: .current)
    }

    /// `"SAT"`. Pinned to `en_US_POSIX` via `DateFormatters.dayOfWeek`, so it reads the same on
    /// every host — see the note on this enum for what following the host looked like.
    nonisolated static func weekdayLabel(from date: Date) -> String {
        weekdayLabel(from: date, calendar: .current)
    }

    /// `"15"`. Pinned too, and the numerals are the reason: `DateFormatters.dayNumber` documents
    /// that an unpinned `"d"` renders Arabic-Indic digits under an `ar` host; `String(Int)` is
    /// ASCII on every host.
    nonisolated static func dayNumberLabel(from date: Date) -> String {
        dayNumberLabel(from: date, calendar: .current)
    }

    /// Calendar-injectable cores of the two labels above, read in `calendar`'s zone so a
    /// Calendar-widget cell's labels name the same day as its key ([[T-18617]]). Gregorian through
    /// `storageCalendar` like the key, and the weekday spelled from `DateFormatters.dayOfWeek`'s own
    /// `en_US_POSIX` symbols, so both read as the pinned formatters do -- the formatters themselves
    /// read the host's zone, which a stated calendar must not.
    nonisolated static func weekdayLabel(from date: Date, calendar: Calendar) -> String {
        let weekday = DateFormatters.storageCalendar(inheritingTimeZoneFrom: calendar)
            .component(.weekday, from: date)
        return DateFormatters.dayOfWeek.shortWeekdaySymbols[weekday - 1].uppercased()
    }

    nonisolated static func dayNumberLabel(from date: Date, calendar: Calendar) -> String {
        String(DateFormatters.storageCalendar(inheritingTimeZoneFrom: calendar).component(.day, from: date))
    }

    /// Cadence's single due-date vocabulary: `nil` (no due date at all), "Due today",
    /// "Due tomorrow", "Overdue Aug 2", "Due Aug 14".
    ///
    /// This is the one implementation — `CadenceFocusSupport.dueLabel(forDueDateKey:todayKey:)`
    /// forwards here. It lives in this enum rather than beside the focus helper because that is
    /// where the widget target's callers already look for it; the `nonisolated` marks are kept
    /// explicit for the same reason, since widget timeline providers run off the main actor.
    ///
    /// Returns `nil` — never a generic stand-in string — when the task has no due date, so a task
    /// due later can never render identically to one with no deadline at all. An overdue task
    /// names its date instead of saying a bare "Overdue"; the date is the part the reader needs.
    ///
    /// The widget copy used to name near dates by weekday ("Due Fri") and guard that with a
    /// six-day cutoff, because weekday names repeat at seven days. Both are gone with the weekday
    /// names: the only relative word left is "tomorrow", which is an exact one-day offset and so
    /// needs no window.
    ///
    /// [[T-15522]]: `isSettled` is the caller's "this item is done" — a completed task, a
    /// completed board column. A settled item whose date has passed reads "Due Nov 9", the date
    /// with no lateness claim, because every surface's overdue predicate (`AppTask.isOverdue`, the
    /// column plan's `isOverdue`) already says a finished item is not late and tints it neutral;
    /// "Overdue Nov 9" in that neutral tint contradicted it. Open items are unchanged, and the
    /// default keeps every caller that has no settled state (widgets, sidebar, reminders) as it was.
    ///
    /// [[T-17766]]: "tomorrow" is `DateFormatters.dayOffset(from:relativeTo:calendar:)` == 1, the
    /// day counter [[T-17441]] fixed, and no longer a `dateComponents([.day])` between two parsed
    /// day starts. On a day whose midnight is skipped (Santiago, 2026-09-06) that day starts at
    /// 01:00 and the next at 00:00, 23 hours apart -- zero days -- so tomorrow read "Due Sep 7".
    /// `calendar` is injectable for that test and defaults to the one every caller already used.
    nonisolated static func dueLabel(
        for dueDate: String,
        todayKey: String,
        isSettled: Bool = false,
        calendar: Calendar = .current
    ) -> String? {
        let key = dueDate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        if key == todayKey { return "Due today" }

        let day = dayLabel(fromKey: key, relativeTo: parsedDate(fromKey: todayKey) ?? Date())
        if key < todayKey { return isSettled ? "Due \(day)" : "Overdue \(day)" }

        if let today = DateFormatters.date(from: todayKey, in: calendar),
           DateFormatters.dayOffset(from: key, relativeTo: today, calendar: calendar) == 1 {
            return "Due tomorrow"
        }
        return "Due \(day)"
    }

    /// "Aug 14" for a `yyyy-MM-dd` key ("Aug 14, 2027" in another year than `referenceDate`'s),
    /// falling back to the raw key when it cannot be parsed. Literally
    /// `DateFormatters.shortDateString(from:relativeTo:)` — the app and the widget say the date the
    /// same way because they now say it with the same formatter.
    nonisolated static func dayLabel(fromKey key: String, relativeTo referenceDate: Date = Date()) -> String {
        DateFormatters.shortDateString(from: key, relativeTo: referenceDate)
    }

    /// Resolves a `yyyy-MM-dd` key to midnight in the current calendar's time zone.
    nonisolated static func parsedDate(fromKey key: String) -> Date? {
        DateFormatters.date(from: key, in: .current)
    }
}

// MARK: - T-1366: what one widget generation cost, and whether it finished

/// The parts of a widget generation this instrument times separately.
///
/// **A stage is absent from a record when the path that produced it does not separate that stage,
/// and absent is not zero.** That is the same distinction `NoteMigrationReport.noteTableScanned`
/// exists to make one file over: a `0` in an `Int` field reads identically whether the number was
/// measured or never computed, and a reader that prints it without asking first is reporting a
/// number nobody took.
///
/// **All four widget kinds now separate all three stages** ([[T-1403]]): each support type's
/// store-facing `snapshot` takes `probe:` and closes `fetch` and `derive` around its own fetch, and
/// each provider closes `containerOpen`. Habit and Milestone were the two that did not, because
/// their support types were outside [[T-1366]]'s file ownership. **The absent-is-not-zero rule is
/// unchanged and is what makes the widening visible**: `probe:` defaults to `nil`, so a caller that
/// passes none still produces a record with no `fetch` and no `derive` in `measuredStages` and a
/// `nil` `rowsFetched` — not a record claiming a fetch that cost nothing and materialised no rows.
nonisolated enum CadenceWidgetStage: String, Hashable, CaseIterable {
    case containerOpen
    case fetch
    case derive
}

/// How a generation ended. **`empty` and `refused` are different answers and are stored apart.**
///
/// Before this, they were not: all four providers catch an open or fetch failure and return their
/// `unavailableSnapshot()`, which renders the same "open Cadence once" chrome whether the store
/// held no work or could not be read at all — and nothing outlived the process to say which. The
/// audit's silent case is exactly this pair: a widget that looks successfully stale and a refresh
/// that arrived late are indistinguishable from outside.
nonisolated enum CadenceWidgetGenerationOutcome: String, Hashable {
    /// The provider built an entry with rows in it.
    case ready
    /// The provider ran to completion and there was nothing to draw. A **result**, not a failure.
    case empty
    /// The provider could not run. A **failure**, never a result.
    case refused
}

/// One generation's measured cost, small enough to live in the app group and carry no user text.
///
/// **Content-free by construction, not by review.** Every field here is a duration, a count, a
/// timestamp, or a refusal reason built by `CadenceWidgetGenerationLedger.refusalReason(for:)` out
/// of an error's type name and `NSError` domain/code. No title, note body, tag or identifier
/// reaches it, which is why it is safe for the widget process to leave behind in shared storage.
nonisolated struct CadenceWidgetGenerationRecord: Hashable {
    let kind: String
    let outcome: CadenceWidgetGenerationOutcome
    /// Non-`nil` exactly when `outcome` is `refused`.
    let refusalReason: String?
    /// Seconds per stage this path actually separated. Never carries a stage it did not measure.
    let stageDurations: [CadenceWidgetStage: TimeInterval]
    /// Seconds from the first instruction of the provider's body to the record being built.
    let totalDuration: TimeInterval
    /// Rows the store materialised, or `nil` where the path has no row instrument at all.
    let rowsFetched: Int?
    /// Rows the entry draws, which is the visible prefix and not the population it was ranked from.
    let renderedCount: Int
    /// Physical footprint in bytes at the end of the generation, or `nil` when the kernel refused
    /// to answer. Never `0`: see `CadenceProcessFootprint.currentBytes()`.
    let footprintBytes: Int?
    /// When this generation ran.
    let generatedAt: Date
    /// The instant the snapshot says its data came from — **the thing a next-reload date cannot
    /// tell you.** `nil` for a refusal, whose snapshot has no source.
    let sourceSnapshotAt: Date?

    /// **An instrument with nothing in it refuses to be a record.**
    ///
    /// A successful generation that measured no stage is a reader that returned nothing, and
    /// reporting it as a clean sweep of zeroes is the failure this whole ticket is against. A
    /// refusal is allowed to have measured no stage — the container open can throw before any
    /// stage finishes — but it must then say why it refused.
    init?(
        kind: String,
        outcome: CadenceWidgetGenerationOutcome,
        refusalReason: String?,
        stageDurations: [CadenceWidgetStage: TimeInterval],
        totalDuration: TimeInterval,
        rowsFetched: Int?,
        renderedCount: Int,
        footprintBytes: Int?,
        generatedAt: Date,
        sourceSnapshotAt: Date?
    ) {
        guard !kind.isEmpty, totalDuration.isFinite, totalDuration >= 0, renderedCount >= 0 else { return nil }
        guard stageDurations.values.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        switch outcome {
        case .refused:
            guard let refusalReason, !refusalReason.isEmpty else { return nil }
            self.refusalReason = refusalReason
        case .ready, .empty:
            guard !stageDurations.isEmpty, refusalReason == nil else { return nil }
            self.refusalReason = nil
        }
        self.kind = kind
        self.outcome = outcome
        self.stageDurations = stageDurations
        self.totalDuration = totalDuration
        self.rowsFetched = rowsFetched
        self.renderedCount = renderedCount
        self.footprintBytes = footprintBytes
        self.generatedAt = generatedAt
        self.sourceSnapshotAt = sourceSnapshotAt
    }

    /// The stages this record is entitled to speak about. Anything outside it was not measured.
    var measuredStages: Set<CadenceWidgetStage> {
        Set(stageDurations.keys)
    }

    /// Seconds the measured stages account for. Never more than `totalDuration`.
    var accountedDuration: TimeInterval {
        stageDurations.values.reduce(0, +)
    }
}

/// Why the ledger has no number, said out loud instead of returned as zeroes.
nonisolated enum CadenceWidgetLedgerSilence: String, Hashable {
    /// Nobody opted the instrument in, so nothing was ever written.
    case instrumentDisabled
    /// The instrument is on and this kind has not generated since the state was cleared.
    case nothingRecorded
    /// Something is stored under the key and it is not a record this reader can believe.
    case recordUnreadable
}

/// A reading, or a refusal to give one. There is no third answer and no empty report.
nonisolated enum CadenceWidgetLedgerReading: Hashable {
    case recorded(CadenceWidgetGenerationRecord)
    case silent(CadenceWidgetLedgerSilence)

    var record: CadenceWidgetGenerationRecord? {
        switch self {
        case let .recorded(record): return record
        case .silent: return nil
        }
    }

    var silence: CadenceWidgetLedgerSilence? {
        switch self {
        case .recorded: return nil
        case let .silent(silence): return silence
        }
    }
}

/// The durable half of the widget instrument: three slots per widget kind in the app group.
///
/// **Three and not one, because the last generation is the wrong question.** The audit's silent
/// pair needs the last *successful* generation kept beside the last *refusal*: a widget whose last
/// success is hours old and whose last refusal is seconds old is failing to refresh, and a widget
/// whose last success is hours old with no refusal behind it was never asked. One slot holding
/// whichever happened most recently cannot separate those, and `.after(date)` — the only thing the
/// providers record today — is a *request* for a timeline opportunity, not evidence one arrived.
///
/// Opt-in: with `enabledDefaultsKey` unset, `CadenceWidgetGenerationProbe` still times its stages
/// in memory (three integer subtractions) but takes no footprint reading and writes nothing at all,
/// and every reader below answers `.silent(.instrumentDisabled)`.
nonisolated enum CadenceWidgetGenerationLedger {
    static let enabledDefaultsKey = "cadence.instrument.widgetCost.enabled"
    static let lastGenerationKeyPrefix = "cadence.instrument.widgetCost.lastGeneration."
    static let lastSuccessKeyPrefix = "cadence.instrument.widgetCost.lastSuccess."
    static let lastRefusalKeyPrefix = "cadence.instrument.widgetCost.lastRefusal."

    /// Every widget kind that writes here, so a reader can sweep without a second hand-list.
    static let instrumentedKinds = [
        CadenceWidgetRefreshCenter.todayWidgetKind,
        CadenceWidgetRefreshCenter.calendarWidgetKind,
        CadenceWidgetRefreshCenter.habitWidgetKind,
        CadenceWidgetRefreshCenter.milestoneWidgetKind,
    ]

    static func isEnabled(userDefaults: UserDefaults? = nil) -> Bool {
        sharedDefaults(userDefaults).bool(forKey: enabledDefaultsKey)
    }

    static func setEnabled(_ enabled: Bool, userDefaults: UserDefaults? = nil) {
        let defaults = sharedDefaults(userDefaults)
        if enabled {
            defaults.set(true, forKey: enabledDefaultsKey)
        } else {
            defaults.removeObject(forKey: enabledDefaultsKey)
        }
    }

    /// The most recent generation of `kind`, whatever it ended as.
    static func lastGeneration(kind: String, userDefaults: UserDefaults? = nil) -> CadenceWidgetLedgerReading {
        read(prefix: lastGenerationKeyPrefix, kind: kind, userDefaults: userDefaults)
    }

    /// The most recent generation of `kind` that produced an entry — `ready` or `empty`.
    static func lastSuccess(kind: String, userDefaults: UserDefaults? = nil) -> CadenceWidgetLedgerReading {
        read(prefix: lastSuccessKeyPrefix, kind: kind, userDefaults: userDefaults)
    }

    /// The most recent generation of `kind` that could not run.
    static func lastRefusal(kind: String, userDefaults: UserDefaults? = nil) -> CadenceWidgetLedgerReading {
        read(prefix: lastRefusalKeyPrefix, kind: kind, userDefaults: userDefaults)
    }

    static func record(_ record: CadenceWidgetGenerationRecord, userDefaults: UserDefaults? = nil) {
        let defaults = sharedDefaults(userDefaults)
        guard defaults.bool(forKey: enabledDefaultsKey) else { return }
        let payload = record.storagePayload
        defaults.set(payload, forKey: lastGenerationKeyPrefix + record.kind)
        switch record.outcome {
        case .ready, .empty:
            defaults.set(payload, forKey: lastSuccessKeyPrefix + record.kind)
        case .refused:
            defaults.set(payload, forKey: lastRefusalKeyPrefix + record.kind)
        }
    }

    static func clearStoredState(userDefaults: UserDefaults? = nil) {
        let defaults = sharedDefaults(userDefaults)
        for kind in instrumentedKinds {
            defaults.removeObject(forKey: lastGenerationKeyPrefix + kind)
            defaults.removeObject(forKey: lastSuccessKeyPrefix + kind)
            defaults.removeObject(forKey: lastRefusalKeyPrefix + kind)
        }
    }

    /// A refusal reason that **cannot** carry user text, because it is built only from an error's
    /// type name and its `NSError` domain and code. `localizedDescription` is not used: SwiftData's
    /// own sentence is one fixed string for every cause, and the Cocoa errors underneath it name
    /// file paths.
    static func refusalReason(for error: Error) -> String {
        let bridged = error as NSError
        return "\(type(of: error))/\(bridged.domain)/\(bridged.code)"
    }

    private static func read(
        prefix: String,
        kind: String,
        userDefaults: UserDefaults?
    ) -> CadenceWidgetLedgerReading {
        let defaults = sharedDefaults(userDefaults)
        guard defaults.bool(forKey: enabledDefaultsKey) else { return .silent(.instrumentDisabled) }
        guard let payload = defaults.dictionary(forKey: prefix + kind) else { return .silent(.nothingRecorded) }
        guard let record = CadenceWidgetGenerationRecord(storagePayload: payload) else {
            return .silent(.recordUnreadable)
        }
        return .recorded(record)
    }

    private static func sharedDefaults(_ defaults: UserDefaults?) -> UserDefaults {
        if let defaults {
            return defaults
        }
        if let sharedDefaults = UserDefaults(suiteName: CadenceStoreSupport.appGroupIdentifier) {
            return sharedDefaults
        }
        return .standard
    }
}

extension CadenceWidgetGenerationRecord {
    nonisolated fileprivate var storagePayload: [String: Any] {
        var payload: [String: Any] = [
            "kind": kind,
            "outcome": outcome.rawValue,
            "stages": Dictionary(uniqueKeysWithValues: stageDurations.map { ($0.key.rawValue, $0.value) }),
            "total": totalDuration,
            "rendered": renderedCount,
            "generatedAt": generatedAt.timeIntervalSince1970,
        ]
        if let refusalReason { payload["refusalReason"] = refusalReason }
        if let rowsFetched { payload["rows"] = rowsFetched }
        if let footprintBytes { payload["footprint"] = footprintBytes }
        if let sourceSnapshotAt { payload["sourceSnapshotAt"] = sourceSnapshotAt.timeIntervalSince1970 }
        return payload
    }

    /// Decodes, or refuses. Every guard here is the storage-side half of the initializer's rule:
    /// a payload that has lost its stages, its outcome or its timestamp is not a quiet zero.
    nonisolated fileprivate init?(storagePayload payload: [String: Any]) {
        guard let kind = payload["kind"] as? String,
              let rawOutcome = payload["outcome"] as? String,
              let outcome = CadenceWidgetGenerationOutcome(rawValue: rawOutcome),
              let total = (payload["total"] as? NSNumber)?.doubleValue,
              let rendered = (payload["rendered"] as? NSNumber)?.intValue,
              let generatedAt = (payload["generatedAt"] as? NSNumber)?.doubleValue,
              generatedAt > 0
        else { return nil }

        var stages: [CadenceWidgetStage: TimeInterval] = [:]
        for (rawStage, rawValue) in (payload["stages"] as? [String: Any] ?? [:]) {
            guard let stage = CadenceWidgetStage(rawValue: rawStage),
                  let seconds = (rawValue as? NSNumber)?.doubleValue
            else { return nil }
            stages[stage] = seconds
        }

        let sourceSnapshotAt = (payload["sourceSnapshotAt"] as? NSNumber)?.doubleValue
        self.init(
            kind: kind,
            outcome: outcome,
            refusalReason: payload["refusalReason"] as? String,
            stageDurations: stages,
            totalDuration: total,
            rowsFetched: (payload["rows"] as? NSNumber)?.intValue,
            renderedCount: rendered,
            footprintBytes: (payload["footprint"] as? NSNumber)?.intValue,
            generatedAt: Date(timeIntervalSince1970: generatedAt),
            sourceSnapshotAt: sourceSnapshotAt.map(Date.init(timeIntervalSince1970:))
        )
    }
}

/// The live half: one of these per generation, driven by the provider that owns the catch.
///
/// A reference type so the support types can take it as `probe: CadenceWidgetGenerationProbe? = nil`
/// and stay source-compatible with every existing caller — an `inout` parameter cannot be defaulted,
/// and `WidgetSupportTests` calls all four `snapshot` entry points.
nonisolated final class CadenceWidgetGenerationProbe {
    let kind: String
    private let userDefaults: UserDefaults?
    private let isEnabled: Bool
    private let nanoseconds: () -> UInt64
    private let wallClock: () -> Date
    private let footprint: () -> Int?
    private let started: UInt64
    private var lastMark: UInt64
    private var stageDurations: [CadenceWidgetStage: TimeInterval] = [:]
    private var rowsFetched: Int?

    init(
        kind: String,
        userDefaults: UserDefaults? = nil,
        nanoseconds: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
        wallClock: @escaping () -> Date = Date.init,
        footprint: @escaping () -> Int? = CadenceProcessFootprint.currentBytes
    ) {
        self.kind = kind
        self.userDefaults = userDefaults
        self.isEnabled = CadenceWidgetGenerationLedger.isEnabled(userDefaults: userDefaults)
        self.nanoseconds = nanoseconds
        self.wallClock = wallClock
        self.footprint = footprint
        let now = nanoseconds()
        self.started = now
        self.lastMark = now
    }

    /// Closes `stage` at whatever the clock says now, and opens the next one.
    func finished(_ stage: CadenceWidgetStage, rows: Int? = nil) {
        let now = nanoseconds()
        stageDurations[stage] = Self.seconds(from: lastMark, to: now)
        lastMark = now
        if let rows {
            rowsFetched = (rowsFetched ?? 0) + rows
        }
    }

    /// Records a generation that produced an entry. Returns the record it wrote, or `nil` when the
    /// instrument is off or the reading would have been empty.
    @discardableResult
    func recordGeneration(
        outcome: CadenceWidgetGenerationOutcome,
        renderedCount: Int,
        sourceSnapshotAt: Date?
    ) -> CadenceWidgetGenerationRecord? {
        guard outcome != .refused else { return nil }
        return commit(
            outcome: outcome,
            refusalReason: nil,
            renderedCount: renderedCount,
            sourceSnapshotAt: sourceSnapshotAt
        )
    }

    /// Records a generation that could not run. **Stored apart from an empty result**, and the
    /// reason goes through `CadenceWidgetGenerationLedger.refusalReason(for:)` so it cannot carry
    /// note or task text.
    @discardableResult
    func recordRefusal(_ error: Error) -> CadenceWidgetGenerationRecord? {
        commit(
            outcome: .refused,
            refusalReason: CadenceWidgetGenerationLedger.refusalReason(for: error),
            renderedCount: 0,
            sourceSnapshotAt: nil
        )
    }

    private func commit(
        outcome: CadenceWidgetGenerationOutcome,
        refusalReason: String?,
        renderedCount: Int,
        sourceSnapshotAt: Date?
    ) -> CadenceWidgetGenerationRecord? {
        guard isEnabled else { return nil }
        let record = CadenceWidgetGenerationRecord(
            kind: kind,
            outcome: outcome,
            refusalReason: refusalReason,
            stageDurations: stageDurations,
            totalDuration: Self.seconds(from: started, to: nanoseconds()),
            rowsFetched: rowsFetched,
            renderedCount: renderedCount,
            footprintBytes: footprint(),
            generatedAt: wallClock(),
            sourceSnapshotAt: sourceSnapshotAt
        )
        guard let record else { return nil }
        CadenceWidgetGenerationLedger.record(record, userDefaults: userDefaults)
        return record
    }

    private static func seconds(from start: UInt64, to end: UInt64) -> TimeInterval {
        guard end > start else { return 0 }
        return TimeInterval(end - start) / 1_000_000_000
    }
}

/// This process's physical memory footprint, or nothing.
///
/// **Never `0`.** A zero footprint is not a measurement any live process can produce, so returning
/// one would be the instrument reporting a clean sweep where it had failed to read — the shape
/// every guard in this repository is written against. A kernel that will not answer gets `nil`, and
/// `CadenceWidgetGenerationRecord.footprintBytes` carries the `nil` through to the reader.
nonisolated enum CadenceProcessFootprint {
    nonisolated static func currentBytes() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPointer in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), reboundPointer, &count)
            }
        }
        guard status == KERN_SUCCESS, info.phys_footprint > 0 else { return nil }
        return Int(info.phys_footprint)
    }
}
