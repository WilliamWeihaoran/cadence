// T-3244: compiled for macOS only. `CadenceTests` now also builds for an iOS destination, and
// this suite reaches macOS-only app types (or AppKit) that do not exist there. The gate preserves
// exactly the coverage this file had before; narrowing it so any cross-platform half runs on iOS
// too is follow-up, not part of making the target iOS-capable.
#if os(macOS)
import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Cadence

/// T-147: a cancelled task was unreachable. The decision was **show them in Completed**, struck
/// through rather than in the green done treatment.
///
/// The bug was a *pair* of filters that did not partition the set. The active lists asked
/// `!isDone && !isCancelled` and the Completed lists asked `isDone && !isCancelled` — and a
/// cancelled task satisfies neither, so it fell out of every list in the app. On iOS, where the
/// inspector's Cancel button, the swipe tray and the row's context menu can all produce that
/// status, cancelling was deleting without saying so.
///
/// **Two kinds of test here, and the second kind is the point.** Pinning `isFinishedTask` proves
/// the predicate is right and proves nothing about anybody using it: T-161 is the standing example
/// of a committed fix reverted with the whole suite green because the tests pinned a helper while
/// nothing observed the call sites. So the behavioural tests below run the real queries, and the
/// source-scanning tests read the real files with exact per-file counts. The iOS half has no other
/// option — `Cadence/iOS/` is entirely inside `#if os(iOS)` and this target builds for macOS —
/// which is why `iOSTaskRow`'s share is asserted as source text and `theSourceScanIsNotVacuousInCancelledTaskReachability`
/// exists to stop a broken reader making the absence assertions pass silently.
@MainActor
struct CadenceCancelledTaskReachabilityTests {

    private let todayKey = "2026-08-20"

    private func task(
        _ title: String,
        status: TaskStatus = .todo,
        doDate: String = "",
        dueDate: String = "",
        area: Area? = nil,
        completedAt: Date? = nil
    ) -> AppTask {
        let task = AppTask(title: title)
        task.status = status
        task.scheduledDate = doDate
        task.dueDate = dueDate
        task.area = area
        task.completedAt = completedAt
        return task
    }

    // MARK: - The predicate

    /// "Over, however it ended." Both settled statuses, neither open one.
    @Test func finishedMeansDoneOrCancelled() {
        #expect(CadenceTaskQuerySupport.isFinishedTask(task("d", status: .done)))
        #expect(CadenceTaskQuerySupport.isFinishedTask(task("c", status: .cancelled)))
        #expect(!CadenceTaskQuerySupport.isFinishedTask(task("t", status: .todo)))
        #expect(!CadenceTaskQuerySupport.isFinishedTask(task("p", status: .inProgress)))
    }

    /// The whole bug, stated as a property: open and finished must **partition** every status, so
    /// no task can be in neither list. `.inProgress` is the reminder that the status set has grown
    /// before and can grow again.
    @Test func openAndFinishedPartitionEveryStatus() {
        for status in TaskStatus.allCases {
            let subject = task("t", status: status)
            let isOpen = CadenceTaskQuerySupport.openTasks(from: [subject]).count == 1
            let isFinished = CadenceTaskQuerySupport.isFinishedTask(subject)
            #expect(isOpen != isFinished, "\(status.rawValue) is in \(isOpen && isFinished ? "both" : "neither") half")
        }
    }

    // MARK: - The three completed queries

    @Test func aCancelledTaskIsReturnedByTheCompletedListQueryAndNotTheActiveOne() {
        let cancelled = task("cancelled", status: .cancelled)
        let open = task("open")
        let done = task("done", status: .done)
        let all = [cancelled, open, done]

        #expect(
            CadenceTaskQuerySupport.completedTasks(from: all).map(\.title).sorted()
                == ["cancelled", "done"]
        )
        #expect(
            CadenceTaskQuerySupport.activeTasks(from: all, sortMode: .listOrder).map(\.title)
                == ["open"]
        )
    }

    @Test func aCancelledInboxTaskIsReturnedByTheCompletedInboxQuery() {
        let area = Area(name: "Filed")
        let cancelledInbox = task("cancelled-inbox", status: .cancelled)
        let cancelledFiled = task("cancelled-filed", status: .cancelled, area: area)
        let all = [cancelledInbox, cancelledFiled, task("open")]

        #expect(
            CadenceTaskQuerySupport.completedInboxTasks(from: all).map(\.title) == ["cancelled-inbox"]
        )
        #expect(
            CadenceTaskQuerySupport.activeInboxTasks(from: all, sortMode: .listOrder).map(\.title)
                == ["open"]
        )
    }

    /// Today's Completed section admits a cancelled task on exactly the ground a done one gets in:
    /// **settled inside today**, whatever its dates say. It used to be three grounds — planned
    /// today and due today were tested first, and admitted work finished on any other day at all;
    /// see the T-229 section below for why they are gone.
    ///
    /// All three subjects here carry today's timestamp, because that is what `markCancelled`
    /// records; the dates vary so that the *dates* cannot be what is carrying them in.
    @Test func aCancelledTaskReachesTodaysCompletedSection() throws {
        let planned = task("planned", status: .cancelled, doDate: todayKey, completedAt: try instant(todayKey))
        let due = task("due", status: .cancelled, dueDate: todayKey, completedAt: try instant(todayKey))
        let dateless = task("dateless", status: .cancelled, completedAt: try instant(todayKey))
        let elsewhere = task("elsewhere", status: .cancelled, doDate: "2026-08-01", completedAt: try instant("2026-08-01"))
        let all = [planned, due, dateless, elsewhere]

        #expect(
            CadenceTaskQuerySupport.completedTodayTasks(from: all, todayKey: todayKey)
                .map(\.title).sorted() == ["dateless", "due", "planned"]
        )
        #expect(
            CadenceTaskQuerySupport.activeTodayTasks(from: all, todayKey: todayKey, sortMode: .listOrder)
                .isEmpty
        )
    }

    /// The upstream filter that was defeating the downstream one. `inboxTasks` is the whole Inbox
    /// universe `TasksListView` then splits in two; while it dropped cancelled work, macOS's Inbox
    /// hid it and macOS's All Tasks — which scopes with `isInActiveContainer` instead — showed it.
    @Test func theInboxUniverseCarriesCancelledWorkThroughToItsCompletedHalf() {
        let all = [task("cancelled", status: .cancelled), task("open"), task("done", status: .done)]
        let universe = CadenceTaskQuerySupport.inboxTasks(from: all)

        #expect(universe.count == 3)
        #expect(universe.filter { CadenceTaskQuerySupport.isFinishedTask($0) }.map(\.title).sorted()
            == ["cancelled", "done"])
    }

    /// …and no badge moved. Both `inboxTasks` callers re-filter to open work, so widening the
    /// universe must not change a count.
    @Test func wideningTheInboxUniverseDidNotChangeAnyOpenCount() {
        let all = [task("cancelled", status: .cancelled), task("open"), task("done", status: .done)]

        #expect(CadenceTaskQuerySupport.openTaskCount(from: CadenceTaskQuerySupport.inboxTasks(from: all)) == 1)
        #expect(CadenceTaskQuerySupport.openInboxTaskCount(from: all) == 1)
    }

    // MARK: - Deliberately unchanged

    /// `completedTaskCount` backs the "N done" summary and the Settings Completed tile. That is a
    /// count of work *finished*, and a cancellation is not an accomplishment — reachability is what
    /// a Completed section owes you, not credit.
    @Test func theDoneCountStillCountsOnlyDoneWork() {
        let all = [task("cancelled", status: .cancelled), task("done", status: .done), task("open")]

        #expect(CadenceTaskQuerySupport.completedTaskCount(from: all) == 1)
    }

    /// Every active list keeps excluding cancelled work — that half was never the bug.
    @Test func theActiveFiltersStillExcludeCancelledWork() {
        let all = [task("cancelled", status: .cancelled, doDate: todayKey, dueDate: todayKey)]

        #expect(CadenceTaskQuerySupport.openTasks(from: all).isEmpty)
        #expect(CadenceTaskQuerySupport.activeTasks(from: all, sortMode: .listOrder).isEmpty)
        #expect(CadenceTaskQuerySupport.activeInboxTasks(from: all, sortMode: .listOrder).isEmpty)
        #expect(CadenceTaskQuerySupport.activeTodayTasks(from: all, todayKey: todayKey, sortMode: .listOrder).isEmpty)
    }

    /// A cancelled task holds no timeline slot and is on no rail, and is not work you are late on.
    /// Three judgements this ticket deliberately left alone, pinned so the next sweep past
    /// `isCancelled` does not take them with it.
    ///
    /// The rail/day-column half is `CalendarBoardPlannerSupport`, declared in a file called
    /// `CadenceCalendarPlanningSupport.swift` — the name mismatch `Cadence/Shared/AGENTS.md` warns
    /// about, and the reason this test failed to compile the first time.
    @Test func aCancelledTaskIsStillOffTheScheduleTheRailsAndTheOverdueCount() {
        let scheduled = task("cancelled", status: .cancelled, doDate: todayKey, dueDate: "2026-08-01")
        scheduled.scheduledStartMin = 540

        #expect(
            CadenceScheduleSupport.scheduledTasks(
                on: todayKey,
                from: [scheduled],
                includeCompleted: true
            ).isEmpty
        )
        #expect(CalendarBoardPlannerSupport.railTasks(from: [scheduled], todayKey: todayKey).isEmpty)
        #expect(CalendarBoardPlannerSupport.tasksByBoardDateFoldingDueDates(from: [scheduled]).isEmpty)
        #expect(CadenceSidebarLayout.overdueTaskCount(from: [scheduled], todayKey: todayKey) == 0)
    }

    // MARK: - T-202: cancelling records the time it happened

    /// Midnight of `key` — inside that calendar day for the same formatter `todayKey` came from,
    /// which is exactly what both Today filters ask about.
    private func instant(_ key: String) throws -> Date {
        try #require(DateFormatters.date(from: key))
    }

    private func cancelling(_ subject: AppTask, at moment: Date) throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        context.insert(subject)
        CadenceTaskRecurrenceWorkflowSupport.markCancelled(subject, in: context, now: moment)
    }

    /// T-202, the premise run rather than argued. `completedTodayTasks` admits finished work on
    /// three grounds — planned today, due today, or settled today — and `markCancelled` used to
    /// clear `completedAt`, which is the only one of the three a **dateless** task has left. So
    /// abandoning an unscheduled task reached All Tasks → Completed, its list's Completed and Inbox
    /// Completed, and no Today section at all.
    @Test func cancellingADatelessTaskPutsItInTodaysCompletedSection() throws {
        let subject = task("abandoned")
        try cancelling(subject, at: instant(todayKey))

        #expect(subject.isCancelled)
        #expect(subject.completedAt != nil)
        #expect(
            CadenceTaskQuerySupport.completedTodayTasks(from: [subject], todayKey: todayKey)
                .map(\.title) == ["abandoned"]
        )
    }

    /// The ticket's own case: an **overdue** task, exactly the kind you give up on. Both of its
    /// dates point at the past, so neither of the other two grounds can carry it either.
    @Test func cancellingAnOverdueTaskPutsItInTodaysCompletedSection() throws {
        let subject = task("overdue", doDate: "2026-08-01", dueDate: "2026-08-02")
        try cancelling(subject, at: instant(todayKey))

        #expect(
            CadenceTaskQuerySupport.completedTodayTasks(from: [subject], todayKey: todayKey)
                .map(\.title) == ["overdue"]
        )
    }

    /// The other half of the same predicate, and the reason this is not satisfied by recording
    /// *any* timestamp: yesterday's abandonment is not today's Completed section.
    @Test func aTaskCancelledYesterdayStaysOutOfTodaysCompletedSection() throws {
        let subject = task("abandoned yesterday")
        try cancelling(subject, at: instant("2026-08-19"))

        #expect(subject.completedAt != nil)
        #expect(
            CadenceTaskQuerySupport.completedTodayTasks(from: [subject], todayKey: todayKey).isEmpty
        )
    }

    /// macOS's Today Completed section is a **different** filter in a different file, and a
    /// stricter one: in `.todayOverview` it asks only about `completedAt`, with no do-date or
    /// due-date ground to fall back on. So on macOS *no* cancelled task reached Today's Completed,
    /// dateless or not. Pinned here because a fix verified only through
    /// `CadenceTaskQuerySupport` would be a fix for one platform.
    @Test func macOSTodayCompletedAlsoAdmitsTheCancelledTask() throws {
        let subject = task("abandoned", doDate: todayKey)
        try cancelling(subject, at: instant(todayKey))

        let state = TasksPanelDerivedState(
            allTasks: [subject],
            todayKey: todayKey
        )
        #expect(state.doneTasks.map(\.title) == ["abandoned"])
    }

    /// `TaskOrdering.completionPrecedes` sorts `completedAt ?? createdAt`, newest first. A
    /// cancelled task fell through to `createdAt`, so the logbook ordered it by when it was
    /// *made* rather than when it was settled: an old task abandoned this morning sorted below
    /// work finished days ago. Both settled statuses now sort on the same measurement.
    @Test func theLogbookOrdersACancelledTaskByWhenItWasCancelled() throws {
        let old = task("old, abandoned today")
        old.createdAt = try instant("2026-01-01")
        let recent = task("new, done last week", status: .done)
        recent.createdAt = try instant("2026-08-13")
        recent.completedAt = try instant("2026-08-13")

        try cancelling(old, at: instant(todayKey))

        #expect([recent, old].taskCompletionSorted().map(\.title) == ["old, abandoned today", "new, done last week"])
    }

    /// The timestamp is reachability, not credit. `completedTaskCount` backs the "N done" summary
    /// line and the Settings Completed tile and counts `isDone` alone, and this pins that through
    /// the real `markCancelled` rather than through a hand-set status.
    @Test func recordingTheCancellationTimeGrantedNoDoneCredit() throws {
        let done = task("finished", status: .done, completedAt: try instant(todayKey))
        let cancelled = task("abandoned")
        try cancelling(cancelled, at: instant(todayKey))

        #expect(cancelled.completedAt != nil)
        #expect(CadenceTaskQuerySupport.completedTaskCount(from: [cancelled, done]) == 1)
    }

    /// The other "N done" a user reads is a goal's **Momentum** tile, and that one is
    /// `recentCompletedCount` — every contributing task whose `completedAt` falls in the last seven
    /// days (`GoalRecentWindow`: today and the six before it), with no `isDone` test of its own. So
    /// it looks like exactly the count this change should have leaked into, and adding an `isDone` guard there is an edit that compiles, reads
    /// plausibly and cannot be killed by any test: `GoalContributionResolver.contributingTasks`
    /// already ends in `.filter { !$0.isCancelled }`, so an abandoned task is not in the universe
    /// the momentum window is measured over in the first place. This test is what says so — mutate
    /// that upstream filter away and it fails, which an `isDone` guard downstream would then hide.
    @Test func aGoalsMomentumTileNeverSeesTheCancelledTaskAtAll() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let goal = Goal(title: "Ship it")
        context.insert(goal)
        let cancelled = task("abandoned")
        let done = task("finished", status: .done, completedAt: try instant(todayKey))
        for subject in [cancelled, done] {
            context.insert(subject)
            subject.goal = goal
        }
        CadenceTaskRecurrenceWorkflowSupport.markCancelled(cancelled, in: context, now: try instant(todayKey))

        let summary = GoalContributionResolver.summary(for: goal, now: try instant(todayKey))
        #expect(summary.totalTasks == 1)
        #expect(summary.completedTasks == 1)
        #expect(summary.recentCompletedCount == 1)
    }

    /// The iOS task sheet saves through `normalizeCompletionState`, whose job is to reconcile
    /// `completedAt` with `status`. Its `else` branch cleared the timestamp for every status that is
    /// not `.done` — and `.cancelled` is one of them, so cancelling from the sheet stamped the time
    /// and *leaving* the sheet wiped it again. That is every route out of that sheet, which made the
    /// fix invisible on the exact surface T-202 was reported from: the task appeared in Inbox →
    /// Completed, which has no date test, and not in Today's Completed, which has one.
    ///
    /// The three open/settled cases are all pinned, because "clear it unless done" is the shape the
    /// bug had and any future spelling of it must fail here.
    @Test func savingTheTaskSheetDoesNotWipeTheCancellationTimestamp() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let subject = task("abandoned")
        context.insert(subject)
        CadenceTaskRecurrenceWorkflowSupport.markCancelled(subject, in: context, now: try instant(todayKey))
        let stamp = try #require(subject.completedAt)

        CadenceTaskMutationSupport.normalizeCompletionState(for: subject, modelContext: context)

        #expect(subject.status == .cancelled)
        #expect(subject.completedAt == stamp)
        #expect(
            CadenceTaskQuerySupport.completedTodayTasks(from: [subject], todayKey: todayKey)
                .map(\.title) == ["abandoned"]
        )

        // …and it still clears the timestamp for the two statuses that contradict one.
        for open in [TaskStatus.todo, .inProgress] {
            let reopened = task("reopened", status: open, completedAt: try instant(todayKey))
            context.insert(reopened)
            CadenceTaskMutationSupport.normalizeCompletionState(for: reopened, modelContext: context)
            #expect(reopened.completedAt == nil, "\(open.rawValue) kept a completion timestamp")
        }
    }

    // MARK: - T-213: the normalizer must not re-stamp a task finished last week

    /// The `.done` branch was the `.cancelled` bug pointing the other way. It called `markDone`,
    /// which is a **transition** — it sets `completedAt = now` unconditionally — and the sheet
    /// re-saves on every change to title, priority, status, recurrence, estimate, actual minutes and
    /// section. So renaming a task finished last week rewrote its timestamp to today and dragged it
    /// into Today's Completed section, which is the one place a week-old task must not appear.
    ///
    /// The stamp is compared as a stored `Date`, deliberately. A re-stamp is invisible through a
    /// default `ISO8601DateFormatter` (second precision) and would be invisible through
    /// `DateFormatters.ymd` too if the re-stamp happened on the same day, so a formatted comparison
    /// here can pass while the bug is live.
    @Test func savingTheSheetDoesNotRestampATaskFinishedLastWeek() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let lastWeek = try instant("2026-08-13")
        let subject = task("finished last week", status: .done, completedAt: lastWeek)
        context.insert(subject)

        CadenceTaskMutationSupport.normalizeCompletionState(for: subject, modelContext: context)

        #expect(subject.status == .done)
        #expect(subject.completedAt == lastWeek)
        #expect(
            CadenceTaskQuerySupport.completedTodayTasks(from: [subject], todayKey: todayKey).isEmpty,
            "a task finished last week was pulled into Today's Completed section"
        )
    }

    /// The other polarity, so the fix cannot be satisfied by *clearing* the timestamp instead —
    /// which would break Today's Completed on both platforms rather than only for old rows. A task
    /// genuinely finished today keeps its stamp and stays in the section.
    @Test func savingTheSheetKeepsATaskFinishedTodayInTodaysCompletedSection() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let today = try instant(todayKey)
        let subject = task("finished today", status: .done, completedAt: today)
        context.insert(subject)

        CadenceTaskMutationSupport.normalizeCompletionState(for: subject, modelContext: context)

        #expect(subject.completedAt == today)
        #expect(
            CadenceTaskQuerySupport.completedTodayTasks(from: [subject], todayKey: todayKey)
                .map(\.title) == ["finished today"]
        )
    }

    /// `markDone`'s *second* side effect, and the reason routing a normalizer through a transition
    /// is wrong in principle and not just in its timestamp: it spawns the next occurrence. A done
    /// recurring task whose successor pointer is nil — an unfinished series, or one whose successor
    /// was deleted and the pointer repaired — grew a brand new task every time the sheet saved.
    /// Same hazard `docs/TODO.md` T-214 records against `applyStatusCompletion`: a bulk or
    /// incidental path must not mint work.
    @Test func theNormalizerDoesNotMintARecurrenceOccurrence() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let subject = task("water the plants", status: .done, completedAt: try instant("2026-08-13"))
        subject.recurrenceRule = .daily
        context.insert(subject)
        try context.save()
        #expect(subject.recurrenceSpawnedTaskID == nil)
        #expect(subject.shouldSpawnNextOccurrence(nextDateKey: "2026-08-14"))

        CadenceTaskMutationSupport.normalizeCompletionState(for: subject, modelContext: context)

        #expect(subject.recurrenceSpawnedTaskID == nil)
        #expect(
            try context.fetch(FetchDescriptor<AppTask>()).count == 1,
            "the normalizer spawned a recurrence occurrence"
        )
    }

    /// `markTodo` is the same line pointing the other way, and it was already right: restoring a
    /// task to `todo` clears the timestamp, so a reopened task cannot linger in Today's Completed.
    /// Pinned because it is now load-bearing in a way it was not while `markCancelled` also
    /// cleared it.
    @Test func restoringATaskClearsTheTimestampAgain() throws {
        let subject = task("abandoned")
        try cancelling(subject, at: instant(todayKey))
        #expect(subject.completedAt != nil)

        CadenceTaskRecurrenceWorkflowSupport.markTodo(subject)

        #expect(subject.completedAt == nil)
        #expect(CadenceTaskQuerySupport.completedTodayTasks(from: [subject], todayKey: todayKey).isEmpty)
    }

    // MARK: - T-229: "Completed Today" means settled today, on both platforms

    /// What macOS's Today draws under `CadenceTodayPresentationSupport.completedSectionTitle`.
    /// The parameters that do not vary here — `.todayOverview`, no lists, `.date` ascending —
    /// are the mode the section only exists in and a sort the assertions re-sort past anyway.
    private func macOSTodayCompletedTitles(_ tasks: [AppTask]) -> [String] {
        TasksPanelDerivedState(
            allTasks: tasks,
            todayKey: todayKey
        )
        .doneTasks
        .map(\.title)
        .sorted()
    }

    /// The bug, stated the way a user meets it: a task finished weeks ago, do-dated today, listed
    /// under a heading that says "Completed Today".
    ///
    /// `completedTodayTasks` tested `scheduledDate == todayKey || dueDate == todayKey` **before**
    /// it consulted `completedAt` and returned `true` on either, so the timestamp never got a
    /// vote. macOS's Today has never had those grounds, so this row appeared on the phone and not
    /// on the Mac — under one shared title, over what a shared doc comment already described as
    /// one predicate.
    @Test func aTaskFinishedInJanuaryIsNotInTodaysCompletedSectionForBeingDoDatedToday() throws {
        let subject = task(
            "finished in January",
            status: .done,
            doDate: todayKey,
            completedAt: try instant("2026-01-14")
        )

        #expect(CadenceTaskQuerySupport.completedTodayTasks(from: [subject], todayKey: todayKey).isEmpty)
        #expect(macOSTodayCompletedTitles([subject]).isEmpty)
    }

    /// The due-date half of the same clause, and the more ordinary way to meet it: finishing
    /// something early. Before this it read as done *today* on its due date, three days late.
    @Test func aTaskFinishedEarlyIsNotInTodaysCompletedSectionOnItsDueDate() throws {
        let subject = task(
            "finished on Monday",
            status: .done,
            dueDate: todayKey,
            completedAt: try instant("2026-08-17")
        )

        #expect(CadenceTaskQuerySupport.completedTodayTasks(from: [subject], todayKey: todayKey).isEmpty)
        #expect(macOSTodayCompletedTitles([subject]).isEmpty)
    }

    /// The other half of the ticket. `markCancelled` records the time now (`f15db8b`), but rows
    /// cancelled by an earlier build carry no timestamp at all, and the date clause let those in
    /// whenever their dates happened to land on today — so a task abandoned months ago could
    /// appear in a section listing what was settled today.
    ///
    /// It stays reachable everywhere a date is not being asked about, which is the T-147
    /// guarantee and the only one it ever had.
    @Test func aLegacyCancellationWithNoTimestampStaysOutOfTodaysCompletedSection() {
        let subject = task("abandoned by an earlier build", status: .cancelled, dueDate: todayKey)

        #expect(subject.completedAt == nil)
        #expect(CadenceTaskQuerySupport.completedTodayTasks(from: [subject], todayKey: todayKey).isEmpty)
        #expect(macOSTodayCompletedTitles([subject]).isEmpty)
        #expect(CadenceTaskQuerySupport.completedTasks(from: [subject]).map(\.title) == ["abandoned by an earlier build"])
        #expect(CadenceTaskQuerySupport.completedInboxTasks(from: [subject]).map(\.title) == ["abandoned by an earlier build"])
    }

    /// The two platforms over one universe, rather than two assertions that happen to agree.
    /// macOS calls the shared query now, so this is what says so — fork either spelling and the
    /// sets diverge.
    ///
    /// Both halves are non-vacuous on purpose: three rows belong in the section and five do not,
    /// so a predicate that admitted everything and one that admitted nothing both fail.
    @Test func macOSAndTheSharedQueryAgreeAboutEveryTodayCompletedCandidate() throws {
        let universe = [
            task("settled today", status: .done, completedAt: try instant(todayKey)),
            task("abandoned today", status: .cancelled, completedAt: try instant(todayKey)),
            task("settled today, dated elsewhere", status: .done, doDate: "2026-01-02", dueDate: "2026-01-03", completedAt: try instant(todayKey)),
            task("settled yesterday", status: .done, completedAt: try instant("2026-08-19")),
            task("settled in January, do-dated today", status: .done, doDate: todayKey, completedAt: try instant("2026-01-14")),
            task("settled in January, due today", status: .cancelled, dueDate: todayKey, completedAt: try instant("2026-01-14")),
            task("legacy cancellation, due today", status: .cancelled, dueDate: todayKey),
            task("still open, planned today", doDate: todayKey)
        ]

        let expected = ["abandoned today", "settled today", "settled today, dated elsewhere"]
        #expect(
            CadenceTaskQuerySupport.completedTodayTasks(from: universe, todayKey: todayKey)
                .map(\.title).sorted() == expected
        )
        #expect(macOSTodayCompletedTitles(universe) == expected)
    }

    /// The calendar day is half-open at both ends, and the ends are where a range test differs
    /// from the per-task `dateKey(from:)` comparison it replaced. One second before midnight is
    /// today; midnight itself is tomorrow.
    @Test func todaysCompletedSectionEndsAtMidnight() throws {
        let lastMoment = task("11:59:59 tonight", status: .done, completedAt: try instant("2026-08-21").addingTimeInterval(-1))
        let firstMoment = task("midnight tomorrow", status: .done, completedAt: try instant("2026-08-21"))
        let all = [lastMoment, firstMoment]

        #expect(
            CadenceTaskQuerySupport.completedTodayTasks(from: all, todayKey: todayKey)
                .map(\.title) == ["11:59:59 tonight"]
        )
        #expect(macOSTodayCompletedTitles(all) == ["11:59:59 tonight"])
    }

    /// The user-visible consequence, one level up from the section: `CadenceTodaySummary.line` is
    /// the "· 1 done" beside the date in Today's column header on both platforms, and it counts
    /// the array the section lists. A day on which nothing was finished said `1 done` because a
    /// task finished in January was do-dated into it.
    @Test func theDaysDoneSummaryNoLongerCountsWorkFinishedOnAnotherDay() throws {
        let january = task("finished in January", status: .done, doDate: todayKey, completedAt: try instant("2026-01-14"))
        let quiet = CadenceTodayPresentationSupport.summary(
            activeTasks: [],
            timedTasks: [],
            completedTasks: CadenceTaskQuerySupport.completedTodayTasks(from: [january], todayKey: todayKey)
        )

        #expect(quiet.completedCount == 0)
        #expect(quiet.line == nil)

        // …and a day on which something genuinely was finished still says so.
        let busy = CadenceTodayPresentationSupport.summary(
            activeTasks: [],
            timedTasks: [],
            completedTasks: CadenceTaskQuerySupport.completedTodayTasks(
                from: [task("finished today", status: .done, completedAt: try instant(todayKey))],
                todayKey: todayKey
            )
        )
        #expect(busy.line == "1 done")
    }

    /// **Retargeted, not deleted (T-487).** This built a `.byDoDate` `TasksPanelDerivedState` and
    /// asserted its `doneTasks` was the logbook — everything ever settled, no date test. That mode
    /// was unreachable and is gone, and with it the branch that chose between the two rules.
    ///
    /// The *rule* it was really pinning is not gone: `CadenceTaskQuerySupport.completedTasks` is
    /// the shared "everything ever settled" answer and is still read by the surfaces that want a
    /// logbook. Deleting the test with the mode would have dropped the one assertion that it
    /// admits a **cancelled** task with no `completedAt` — the reachability this whole file is
    /// about — so it asks the shared function instead of the dead panel.
    @Test func theLogbookQueryStillListsEverythingEverSettled() throws {
        let universe = [
            task("settled today", status: .done, completedAt: try instant(todayKey)),
            task("settled in January", status: .done, completedAt: try instant("2026-01-14")),
            task("legacy cancellation", status: .cancelled),
            task("still open", doDate: todayKey)
        ]

        #expect(
            CadenceTaskQuerySupport.completedTasks(from: universe).map(\.title).sorted()
                == ["legacy cancellation", "settled in January", "settled today"]
        )
    }

    /// macOS's half of this is a **refactor**, not a change of behaviour — its `doneTasks` was
    /// already `completedAt`-inside-today on Today, so all that moved is where the expression
    /// lives. This recomputes it with the code that used to be inline in
    /// `TasksPanelDerivedState.init`, verbatim, and asserts the new array is identical — order
    /// included, because the section renders this array directly. Same shape as
    /// `CadenceTodayRolloverSurfaceTests.theMacDerivedStateOffersTheOverdueRowsTheOldExclusionDropped`,
    /// which was this exact test for the over-do bucket until T-1432 made that one a *difference*
    /// against the old inline expression rather than an equality with it.
    ///
    /// It ran over both modes until T-487, and over a one-case `TasksPanelMode` until T-564(a)
    /// collapsed the enum. `legacyDoneTasks` used to keep a `mode` parameter and a
    /// `guard mode == .todayOverview else { return true }`, because that guard was the line being
    /// checked against; with one mode left that clause was never taken, and the arm behind it was
    /// the `.byDoDate` logbook, which has not existed since T-487. What remains is the whole of the
    /// expression Today ever ran.
    @Test func theMacDoneTasksStillDeriveExactlyWhatTheyUsedTo() throws {
        let tasks = [
            task("settled today", status: .done, completedAt: try instant(todayKey)),
            task("abandoned today", status: .cancelled, doDate: "2026-08-01", completedAt: try instant(todayKey)),
            task("settled yesterday", status: .done, doDate: todayKey, completedAt: try instant("2026-08-19")),
            task("legacy cancellation", status: .cancelled, dueDate: todayKey),
            task("still open", doDate: todayKey)
        ]

        let calendar = CadenceTestTimeZones.pinnedCalendar()
        let todayRange: Range<Date>? = {
            guard let parsedToday = DateFormatters.date(from: todayKey) else { return nil }
            let dayStart = calendar.startOfDay(for: parsedToday)
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return nil }
            return dayStart..<calendar.startOfDay(for: nextDay)
        }()
        func legacyDoneTasks() -> [AppTask] {
            tasks
                .filter { subject in
                    guard subject.isDone || subject.isCancelled else { return false }
                    guard let completedAt = subject.completedAt else { return false }
                    guard let todayRange else {
                        return DateFormatters.dateKey(from: completedAt) == todayKey
                    }
                    return todayRange.contains(completedAt)
                }
                .taskCompletionSorted()
        }

        let derived = TasksPanelDerivedState(
            allTasks: tasks,
            todayKey: todayKey
        )
        let legacy = legacyDoneTasks()
        #expect(!legacy.isEmpty, "the fixture no longer exercises the derivation")
        #expect(derived.doneTasks.map(\.id) == legacy.map(\.id))
    }

    // MARK: - T-212: winding a container down settles its work, and advances no series

    /// An area holding `tasks`, inserted so `TaskContainerLifecycleService` can walk it.
    private func containerArea(
        _ name: String,
        holding tasks: [AppTask],
        in context: ModelContext
    ) -> Area {
        let area = Area(name: name)
        context.insert(area)
        for task in tasks {
            context.insert(task)
        }
        area.tasks = tasks
        return area
    }

    /// The T-212 bug. `finishRemainingActiveTasks` hand-wrote the cancel transition and set
    /// `completedAt = nil`, so completing or archiving a list produced untimestamped cancellations
    /// after T-202 had made every other cancellation in the app a timestamped event. Both of these
    /// tasks are the kind that has nothing else to stand on: one overdue, one dateless.
    @Test func archivingAListTimestampsTheCancellationsItProduces() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let overdue = task("overdue", doDate: "2026-08-01", dueDate: "2026-08-02")
        let dateless = task("dateless")
        let area = containerArea("wound down", holding: [overdue, dateless], in: context)

        TaskContainerLifecycleService.cancelRemainingActiveTasks(
            in: area,
            includingChildProjects: true,
            in: context
        )

        #expect(overdue.isCancelled)
        #expect(dateless.isCancelled)
        #expect(overdue.completedAt != nil)
        #expect(dateless.completedAt != nil)

        let today = DateFormatters.todayKey()
        #expect(
            CadenceTaskQuerySupport.completedTodayTasks(from: [overdue, dateless], todayKey: today)
                .map(\.title).sorted() == ["dateless", "overdue"]
        )
    }

    /// macOS's Today Completed section is the stricter filter — in `.todayOverview` it asks about
    /// `completedAt` and has no do-date or due-date ground to fall back on — so it is the surface
    /// where an untimestamped bulk cancellation disappeared completely. Pinned separately for the
    /// same reason `macOSTodayCompletedAlsoAdmitsTheCancelledTask` is. [[T-18610]]: this pins the
    /// settle's TIMESTAMP alone -- the column here is never stored archived; once it is, its
    /// cancellations leave Today (`archivingAKanbanColumnKeepsItsCancellationsOutOfTodaysCompletedSection`).
    @Test func macOSTodayCompletedAdmitsTheTasksAKanbanColumnArchiveCancelled() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let subject = task("in the archived column")
        subject.sectionName = "Doing"
        let area = containerArea("board", holding: [subject], in: context)
        let section = TaskSectionConfig(name: "Doing")

        TaskContainerLifecycleService.cancelRemainingActiveTasks(
            in: section,
            area: area,
            project: nil,
            in: context
        )

        #expect(subject.isCancelled)
        let state = TasksPanelDerivedState(
            allTasks: [subject],
            todayKey: DateFormatters.todayKey()
        )
        #expect(state.doneTasks.map(\.title) == ["in the archived column"])
    }

    /// One click settling twelve tasks settled them at one moment, so they carry one timestamp
    /// rather than a scatter of them — which is also what keeps their order in the logbook stable
    /// under `completionPrecedes`.
    @Test func oneContainerActionSettlesEveryTaskAtTheSameInstant() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let first = task("first")
        let second = task("second")
        let area = containerArea("wound down", holding: [first, second], in: context)

        TaskContainerLifecycleService.cancelRemainingActiveTasks(
            in: area,
            includingChildProjects: true,
            in: context
        )

        #expect(first.completedAt != nil)
        #expect(first.completedAt == second.completedAt)
    }

    // MARK: - An archive's cancellations are not the day's work (T-18610)

    /// The real wind-downs, end to end: the container is archived the way every archive call site
    /// archives it (status first, then the settle), and Today is asked afterwards. Six tasks dated
    /// next week were drawn as "Completed Today 6" and counted as "6 done".
    @Test func archivingAListKeepsItsCancellationsOutOfTodaysCompletedSection() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let today = DateFormatters.todayKey()
        let nextWeek = task("next week", doDate: "2999-01-08")
        let dateless = task("dateless")
        let area = containerArea("filed away", holding: [nextWeek, dateless], in: context)
        let child = Project(name: "child", area: area)
        context.insert(child)
        let inChild = task("in a child project")
        context.insert(inChild)
        inChild.project = child
        let archivedProject = Project(name: "archived project")
        context.insert(archivedProject)
        let inProject = task("in an archived project")
        context.insert(inProject)
        inProject.project = archivedProject

        area.status = .archived
        TaskContainerLifecycleService.cancelRemainingActiveTasks(in: area, includingChildProjects: true, in: context)
        archivedProject.status = .archived
        TaskContainerLifecycleService.cancelRemainingActiveTasks(in: archivedProject, in: context)

        let settled = [nextWeek, dateless, inChild, inProject]
        #expect(settled.allSatisfy { $0.isCancelled && $0.completedAt != nil }, "precondition: the archive stamped them")
        #expect(settled.allSatisfy(CadenceTaskQuerySupport.isWindDownCancellation))
        #expect(CadenceTaskQuerySupport.completedTodayTasks(from: settled, todayKey: today).isEmpty)
        #expect(TasksPanelDerivedState(allTasks: settled, todayKey: today).doneTasks.isEmpty)
        let summary = CadenceTodayPresentationSupport.summary(
            activeTasks: [],
            timedTasks: [],
            completedTasks: CadenceTaskQuerySupport.completedTodayTasks(from: settled, todayKey: today)
        )
        #expect(summary.completedCount == 0)

        // Unarchiving puts the list back, and its rows with it: nothing was rewritten.
        area.status = .active
        #expect(
            CadenceTaskQuerySupport.completedTodayTasks(from: [nextWeek, dateless], todayKey: today)
                .map(\.title).sorted() == ["dateless", "next week"]
        )
    }

    /// The board's Archive Column: the column is archived in the container's `sectionConfigs`, on
    /// an area board and on a project board, and the cards it cancelled leave Today with it.
    @Test func archivingAKanbanColumnKeepsItsCancellationsOutOfTodaysCompletedSection() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let today = DateFormatters.todayKey()
        let areaCard = task("area card")
        areaCard.sectionName = "Doing"
        let bystander = task("other column")
        bystander.sectionName = "Later"
        let area = containerArea("board", holding: [areaCard, bystander], in: context)
        let project = Project(name: "project board")
        context.insert(project)
        let projectCard = task("project card")
        projectCard.sectionName = "doing"
        context.insert(projectCard)
        projectCard.project = project

        var archivedColumn = TaskSectionConfig(name: "Doing")
        archivedColumn.isArchived = true
        area.sectionConfigs = area.sectionConfigs + [archivedColumn, TaskSectionConfig(name: "Later")]
        project.sectionConfigs = project.sectionConfigs + [archivedColumn, TaskSectionConfig(name: "Later")]
        let doing = try #require(area.sectionConfigs.first { $0.name == "Doing" })
        #expect(doing.isArchived, "precondition: the column is stored archived")
        TaskContainerLifecycleService.cancelRemainingActiveTasks(in: doing, area: area, project: nil, in: context)
        TaskContainerLifecycleService.cancelRemainingActiveTasks(in: doing, area: nil, project: project, in: context)
        bystander.status = .cancelled
        bystander.completedAt = Date()

        #expect(areaCard.isCancelled && projectCard.isCancelled)
        #expect(
            CadenceTaskQuerySupport.completedTodayTasks(from: [areaCard, projectCard, bystander], todayKey: today)
                .map(\.title) == ["other column"],
            "a cancellation in a live column is still today's"
        )
    }

    /// What stays: a single cancellation in a live list, and a DONE task in an archived one (Complete
    /// List is the owner's to decide, not this predicate's), are still today's.
    @Test func aWindDownCancellationIsOnlyACancelledTaskInAnArchivedContainer() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let live = task("cancelled in a live list", status: .cancelled, completedAt: Date())
        let done = task("done, list archived later", status: .done, completedAt: Date())
        let completedList = task("cancelled, list completed", status: .cancelled, completedAt: Date())
        let liveArea = containerArea("live", holding: [live], in: context)
        let archivedArea = containerArea("archived", holding: [done], in: context)
        archivedArea.status = .archived
        let doneArea = containerArea("completed", holding: [completedList], in: context)
        doneArea.status = .done
        _ = liveArea

        #expect(!CadenceTaskQuerySupport.isWindDownCancellation(live))
        #expect(!CadenceTaskQuerySupport.isWindDownCancellation(done))
        #expect(!CadenceTaskQuerySupport.isWindDownCancellation(completedList))
        #expect(
            CadenceTaskQuerySupport.completedTodayTasks(from: [live, done, completedList], todayKey: DateFormatters.todayKey())
                .count == 3
        )
    }

    /// The other half of the ticket, and the half the ticket got backwards: it asked for this path
    /// to be routed through `markCancelled` so it *would* spawn a successor. It must not. The
    /// successor `spawnNextOccurrenceIfNeeded` builds inherits `area`, `project` and `sectionName`,
    /// so archiving a list containing a daily task would immediately refill the list it just
    /// closed — the same hazard T-213 fixed in the normalizer and T-214 records against
    /// `applyStatusCompletion`. The `shouldSpawnNextOccurrence` expectation is the non-vacuity
    /// check: without it this passes on a task that could never have spawned anything.
    @Test func archivingAListDoesNotMintTheNextRecurrenceOccurrence() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let subject = task("water the plants", doDate: DateFormatters.todayKey())
        subject.recurrenceRule = .daily
        let area = containerArea("wound down", holding: [subject], in: context)
        try context.save()
        #expect(subject.shouldSpawnNextOccurrence(nextDateKey: "2026-12-31"))

        TaskContainerLifecycleService.cancelRemainingActiveTasks(
            in: area,
            includingChildProjects: true,
            in: context
        )

        #expect(subject.isCancelled)
        #expect(subject.recurrenceSpawnedTaskID == nil)
        #expect(
            try context.fetch(FetchDescriptor<AppTask>()).count == 1,
            "archiving a list spawned a recurrence occurrence into the list it just closed"
        )
    }

    /// Completing a project is the same shape pointing the other way, and it was already right —
    /// pinned so a later "make the two branches symmetric" pass cannot make it wrong by routing
    /// both through the single-task transitions.
    @Test func completingAProjectDoesNotMintTheNextRecurrenceOccurrence() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let subject = task("weekly review", doDate: DateFormatters.todayKey())
        subject.recurrenceRule = .weekly
        let project = Project(name: "wound down")
        context.insert(project)
        context.insert(subject)
        project.tasks = [subject]
        try context.save()
        #expect(subject.shouldSpawnNextOccurrence(nextDateKey: "2026-12-31"))

        TaskContainerLifecycleService.completeRemainingActiveTasks(in: project, in: context)

        #expect(subject.isDone)
        #expect(subject.completedAt != nil)
        #expect(subject.recurrenceSpawnedTaskID == nil)
        #expect(try context.fetch(FetchDescriptor<AppTask>()).count == 1)
    }

    /// Work already settled is left exactly as it was. The guard reads **status alone**
    /// (`!isDone && !isCancelled`), which is the spelling that stayed correct once a cancelled task
    /// began carrying a `completedAt`; a guard that also asked `completedAt == nil` would have
    /// re-stamped last week's cancellation to today and dragged it into Today's Completed section.
    @Test func windingDownAContainerLeavesAlreadySettledWorkUntouched() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let lastWeek = try instant("2026-08-13")
        let doneEarlier = task("done last week", status: .done, completedAt: lastWeek)
        let cancelledEarlier = task("cancelled last week", status: .cancelled, completedAt: lastWeek)
        let area = containerArea(
            "wound down",
            holding: [doneEarlier, cancelledEarlier],
            in: context
        )

        TaskContainerLifecycleService.cancelRemainingActiveTasks(
            in: area,
            includingChildProjects: true,
            in: context
        )

        #expect(doneEarlier.status == .done)
        #expect(doneEarlier.completedAt == lastWeek)
        #expect(cancelledEarlier.status == .cancelled)
        #expect(cancelledEarlier.completedAt == lastWeek)
    }

    // MARK: - The row must not read as done

    /// Strikethrough, dim, a cross — and never `Theme.doneFill`. Both platforms resolve the row's
    /// circle through this one decision, so the ring and the title cannot disagree.
    @Test func aCancelledRowIsSettledWithoutBeingGreen() {
        let cancelled = CadenceTaskCompletionGlyph.resolve(status: .cancelled, priority: .high)
        let done = CadenceTaskCompletionGlyph.resolve(status: .done, priority: .high)

        #expect(CadenceTaskCompletionState.resolve(status: .cancelled).isSettled)
        #expect(CadenceTaskCompletionState.resolve(status: .done).isSettled)
        #expect(!CadenceTaskCompletionState.resolve(status: .todo).isSettled)

        #expect(cancelled.mark == .cross)
        #expect(cancelled.isFilled)
        #expect(cancelled.tint == Theme.dim)
        #expect(cancelled.tint != Theme.doneFill)
        #expect(done.tint == Theme.doneFill)
        #expect(cancelled.symbolName != done.symbolName)
    }

    // MARK: - Call sites

    /// The predicate is only worth one place if the three completed queries actually read it, and
    /// only the filters that still spell their own settled guard may mention `isCancelled` — the
    /// active ones that have not yet been routed through a shared predicate.
    @Test func theCompletedQueriesAllReadTheOnePredicate() throws {
        try expectOccurrences(
            of: "isFinishedTask(",
            at: [
                "Cadence/Shared/CadenceTaskQuerySupport.swift": 3,
                "Cadence/Shared/CadenceTaskQuerySharedSupport.swift": 2
            ]
        )
        try expectOccurrences(
            of: "isCancelled",
            at: [
                // activeInboxTasks, activeTasks — and nothing else. `activeTodayTasks` was the
                // third until T-353: its whole membership test, settled guard included, is
                // `AppTask.isTodayWork(todayKey:)` now, which lives in `Models/` because
                // `CadenceWidgets` compiles that folder and not `Shared/`. The count going *down*
                // here is the shared rule arriving, not a filter losing its guard —
                // `TodayScopeParityTests` pins that finished and cancelled work stays off Today.
                // `isWindDownCancellation`'s guard ([[T-18610]]) was the third until [[T-18877]]:
                // it moved to `AppTask.isWindDownCancellation` in `Models/` with the rest of
                // Completed Today's membership, so the Today widget reads the same rule, and this
                // file's spelling forwards there.
                "Cadence/Shared/CadenceTaskQuerySupport.swift": 2,
                // openTasks, isFinishedTask, isOpenTask. `inboxTasks` is no longer one of them.
                "Cadence/Shared/CadenceTaskQuerySharedSupport.swift": 3
            ]
        )
        // The three retired spellings, each chosen so it cannot also match the *active* filter it
        // sits beside — `"$0.isDone && !$0.isCancelled }"` is a substring of
        // `"!$0.isDone && !$0.isCancelled }"`, which is how a first draft of this test failed
        // against correct code.
        for retired in ["guard task.isDone", ".filter { $0.isDone", "&& $0.isDone && !"] {
            try expectOccurrences(
                of: retired,
                at: ["Cadence/Shared/CadenceTaskQuerySupport.swift": 0]
            )
        }
    }

    /// `iOSTaskRow` struck through on `task.isDone` alone, so a cancelled row drew a dim cross in
    /// its circle beside a full-contrast, un-struck title. It reads the shared settled state now —
    /// which is also what resolved that circle — and mentions `isCancelled` nowhere itself.
    ///
    /// The two surviving `task.isDone` mentions are the over-do test and the due-urgency call, each
    /// of which correctly asks about *done* specifically. The accessibility label used to be a third
    /// — T-344 moved it onto the shared finished predicate, because the label describes a gesture
    /// that now restores a cancelled task as well as a done one, and a label that disagrees with the
    /// gesture it names was the concrete complaint T-344 was filed about.
    ///
    /// **The inspector title moved, not its rule ([[T-3171]]).** The title is the shared schedule
    /// panel's now, which strikes it through on `titleStatus.isSettled`; the sheet hands that in
    /// from the same shared resolve, once, and the panel draws nothing settled of its own.
    @Test func theIOSRowAndTheInspectorTitleBothReadTheSharedSettledState() throws {
        try expectOccurrences(
            of: "isSettled",
            at: [
                // Six since [[T-16463]]: the row's own settled dim is the sixth read.
                "Cadence/iOS/iOSTaskViews.swift": 6,
                // Three since [[T-16893]]: the status mirror writes the draft's `isSettled`.
                "Cadence/iOS/iOSTaskDetailSheet.swift": 3
            ]
        )
        try expectOccurrences(
            of: "CadenceTaskCompletionState.resolve(task: task).isSettled",
            at: [
                "Cadence/iOS/iOSTaskViews.swift": 1,
                "Cadence/iOS/iOSTaskDetailSheet.swift": 1
            ]
        )
        try expectOccurrences(
            of: "private var isTitleSettled: Bool { titleStatus?.isSettled ?? false }",
            at: ["Cadence/Shared/Components/CadenceSchedulePanel.swift": 1]
        )
        try expectOccurrences(
            of: ".strikethrough(isTitleSettled, color: Theme.dim)",
            at: ["Cadence/Shared/Components/CadenceSchedulePanel.swift": 1]
        )
        try expectOccurrences(
            of: "strikethrough(task.isDone",
            at: ["Cadence/iOS/iOSTaskViews.swift": 0]
        )
        try expectOccurrences(
            of: "task.isDone || task.isCancelled",
            at: ["Cadence/iOS/iOSTaskDetailComponents.swift": 0, "Cadence/iOS/iOSTaskDetailSheet.swift": 0]
        )
        // One, not two, since [[T-12642]]: the do-date chip's own `isOverdo` (whose `!task.isDone`
        // guard was the second) became the shared row emphasis, which keeps that guard itself.
        // None since [[T-16891]]: the last, the due tint's `CadenceDueUrgency` guard, reads
        // `CadenceTaskQuerySupport.isFinishedTask(task)` so a cancelled deadline is settled too.
        try expectOccurrences(
            of: "task.isDone",
            at: ["Cadence/iOS/iOSTaskViews.swift": 0]
        )
    }

    /// macOS's row has spelled the settled test `isDone || isCancelled` all along, in three places
    /// in one file. It is left as it is on purpose — but if it ever loses that spelling, the two
    /// platforms are disagreeing about a cancelled row again.
    @Test func theMacRowStillTreatsCancelledAsSettled() throws {
        try expectOccurrences(
            of: "isDone || task.isCancelled",
            at: ["Cadence/macOS/Views/TasksPanelComponents.swift": 3]
        )
    }

    /// T-203: both Calendar Board day columns split their cards on `isDone`, and a cancelled task
    /// is not `isDone` — so it would have landed in the **active** half, the work you still intend
    /// to do. It never arrived, only because `CalendarBoardPlannerSupport`'s day bucketing drops
    /// cancelled work upstream as a matter of policy. The split reads `isFinishedTask` now, so the
    /// classification is right by construction rather than by what happens to reach it.
    ///
    /// This is a **no-op today by design** — `aCancelledTaskIsStillOffTheScheduleTheRailsAndTheOverdueCount`
    /// above pins that nothing moved — so no behavioural test can tell the fix from its absence.
    /// A source scan is the only thing that can.
    ///
    /// **T-227 rewrote the negative half of this scan, and shrank it.** It used to ban three
    /// substrings from two whole view files — `"tasks.filter { !$0.isDone }"`,
    /// `"tasks.filter { $0.isDone }"`, and the bare `"$0.isDone"` — and each was a trap of a
    /// different size. The bare one failed any innocent mention: a done count, a done card styled
    /// unlike a cancelled one. The positive-form literal failed a done count spelled on the same
    /// receiver, `tasks.filter { $0.isDone }.count`. What is left is:
    ///
    /// - **one regex, one polarity.** `filter { !$0.isDone }` as a whole predicate can only mean
    ///   "the work you still intend to do", which *is* the misclassification. It is receiver-
    ///   agnostic, so `dayTasks.filter { !$0.isDone }` is caught too, which the old exact literal
    ///   missed. A positive `$0.isDone` cannot be judged out of context, so it is not judged.
    /// - **the positive count, which already covered the settled half.** Two
    ///   `isFinishedTask($0)` calls per file is one per half, so a regression in *either* half
    ///   drops the count and fails — that is what the retired positive-form literal was for, said
    ///   without a needle that can hit correct code.
    @Test func neitherCalendarBoardDayColumnStillSplitsOnDoneAlone() throws {
        let columns = [
            "Cadence/macOS/Views/CalendarBoardDayColumnSupportViews.swift",
            "Cadence/iOS/iOSCalendarBoardView.swift"
        ]
        let zeroInBoth = Dictionary(uniqueKeysWithValues: columns.map { ($0, 0) })

        try expectPatternOccurrences(of: activeHalfSplitOnDoneAlone, at: zeroInBoth)
        try expectOccurrences(
            of: "CadenceTaskQuerySupport.isFinishedTask($0)",
            at: Dictionary(uniqueKeysWithValues: columns.map { ($0, 2) })
        )

        // The needle is not vacuous, and it does not reach the spellings that are fine.
        #expect("tasks.filter { !$0.isDone }".matchCount(ofPattern: activeHalfSplitOnDoneAlone) == 1)
        #expect("dayTasks.filter{!$0.isDone}".matchCount(ofPattern: activeHalfSplitOnDoneAlone) == 1)
        #expect("tasks.filter { $0.isDone }.count".matchCount(ofPattern: activeHalfSplitOnDoneAlone) == 0)
        #expect("$0.isDone ? Theme.doneFill : Theme.dim".matchCount(ofPattern: activeHalfSplitOnDoneAlone) == 0)

        // And the upstream filter stays exactly where it was: the fix was the accident, not the
        // policy. Cancelled work is still off the Board.
        try expectOccurrences(
            of: "guard !task.isCancelled, let key = dateKey(task)",
            at: ["Cadence/Shared/CadenceCalendarPlanningSupport.swift": 1]
        )
    }

    // MARK: - T-381 / T-399: the kanban section column owns both halves

    /// The kanban section column is the fourth arrival of the T-147 shape, and the first where the
    /// view owns **both** halves rather than being handed `openTasks`. It split on
    /// `!$0.isDone` / `$0.isDone`.
    ///
    /// **That pair partitions**, which is why the partition property alone does not catch it —
    /// `theKanbanColumnHalvesPartitionEveryStatus` passes against the old split. What it gets wrong
    /// is *which* half: a cancelled card is not `isDone`, so it sat among the work you still intend
    /// to do and never reached the completed half. Both tickets describe it as vanishing from both
    /// halves; that is the T-147 spelling — `!isDone && !isCancelled` against `isDone &&
    /// !isCancelled` — and not this one. Measured, not reasoned: against the old split the cancelled
    /// card came back in `active`.
    ///
    /// **Which ticket was right.** T-381 said it cannot happen today because the caller pre-filters
    /// — verified, and true: `ListSectionsKanbanView.columnCards` (T-3020; formerly `sortedTasksForSection`) drops `isCancelled`
    /// before any column sees it. T-399 said it *can* happen because the column open-codes both
    /// halves — a claim about shape, not reachability, and its supporting claim that
    /// `KanbanListColumnView` "splits the same way" is wrong: `TaskListKanbanColumn` does not split
    /// at all. So this is a hardening, like T-203 before it, not a live bug.
    ///
    /// Asserting only that a cancelled card is **absent from the active half** would pass against a
    /// version that drops it from both halves, so both halves are named below.
    @Test func aCancelledKanbanCardIsInExactlyOneHalfOfItsColumn() {
        let open = task("open")
        let started = task("started", status: .inProgress)
        let done = task("done", status: .done)
        let cancelled = task("cancelled", status: .cancelled)

        let halves = KanbanBoardSupport.columnHalves(from: [open, started, done, cancelled])

        #expect(halves.active.map(\.title) == ["open", "started"])
        #expect(halves.completed.map(\.title) == ["done", "cancelled"])
        #expect(halves.completed.contains { $0.id == cancelled.id })
        #expect(!halves.active.contains { $0.id == cancelled.id })
    }

    /// The two halves must cover the input exactly once each — no status in both, none in neither,
    /// nothing invented. `.inProgress` is here for the same reason as in
    /// `openAndFinishedPartitionEveryStatus`: the status set has grown before.
    @Test func theKanbanColumnHalvesPartitionEveryStatus() {
        let cards = TaskStatus.allCases.map { task($0.rawValue, status: $0) }
        let halves = KanbanBoardSupport.columnHalves(from: cards)

        #expect(halves.active.count + halves.completed.count == cards.count)
        for card in cards {
            let inActive = halves.active.contains { $0.id == card.id }
            let inCompleted = halves.completed.contains { $0.id == card.id }
            #expect(
                inActive != inCompleted,
                "\(card.status.rawValue) is in \(inActive && inCompleted ? "both" : "neither") half of the column"
            )
        }
        #expect(Set((halves.active + halves.completed).map(\.id)) == Set(cards.map(\.id)))
    }

    /// A column's halves read the shared predicate rather than being a second spelling of it.
    @Test func theKanbanColumnHalvesAgreeWithTheSharedFinishedPredicate() {
        let cards = TaskStatus.allCases.map { task($0.rawValue, status: $0) }
        let halves = KanbanBoardSupport.columnHalves(from: cards)

        #expect(halves.completed.map(\.id) == CadenceTaskQuerySupport.finishedTasks(from: cards).map(\.id))
        #expect(halves.active.map(\.id) == CadenceTaskQuerySupport.openTasks(from: cards).map(\.id))
    }

    /// The behavioural pins above run against the helper; this is what stops a *column* growing its
    /// own copy of the split again, which is how T-342 turned out to be four places.
    @Test func neitherKanbanColumnStillSplitsOnDoneAlone() throws {
        let columns = [
            "Cadence/macOS/Views/KanbanSectionColumnView.swift",
            "Cadence/macOS/Views/KanbanListColumnView.swift"
        ]
        try expectPatternOccurrences(
            of: activeHalfSplitOnDoneAlone,
            at: Dictionary(uniqueKeysWithValues: columns.map { ($0, 0) })
        )
        // Neither column classifies a card by `isDone` at all now: the section column defers to the
        // shared helper, and the list column does not split.
        try expectOccurrences(
            of: "$0.isDone",
            at: Dictionary(uniqueKeysWithValues: columns.map { ($0, 0) })
        )
        // One `columnHalves` call, read twice, so the two halves cannot drift apart.
        try expectOccurrences(
            of: "KanbanBoardSupport.columnHalves(from: tasks)",
            at: ["Cadence/macOS/Views/KanbanSectionColumnView.swift": 1]
        )
        // Two `isFinishedTask($0)` in the helper is one per half: lose either and the count drops.
        try expectOccurrences(
            of: "CadenceTaskQuerySupport.isFinishedTask($0)",
            at: ["Cadence/macOS/Views/KanbanBoardSupport.swift": 2]
        )
    }

    /// T-381's reading, pinned, and [[T-11222]] (a)'s change to it said. The section board used to
    /// drop cancelled work upstream, so the column's split above moved nothing on screen; it no
    /// longer does, and a cancelled card now reaches its column's Completed half as on iOS
    /// ([[T-147]]). The All Tasks board is still fed `openTasks` — one undivided open stack, with
    /// no Completed half to hold a cancelled card — and whoever changes that should have to say so.
    @Test func theSectionBoardBucketsCancelledWorkAndTheAllTasksBoardStillKeepsItOff() throws {
        // T-3020's one grouping pass no longer filters on status at all;
        // `aCancelledCardIsInItsColumnsCompletedHalfAsOnIOS` in
        // `ListSectionBoardColumnCardsParityTests` is the behavioural half.
        try expectOccurrences(
            of: "for task in tasks where !task.isCancelled",
            at: ["Cadence/macOS/Views/KanbanListSectionSupportViews.swift": 0]
        )
        try expectOccurrences(
            of: "for task in tasks {",
            at: ["Cadence/macOS/Views/KanbanListSectionSupportViews.swift": 1]
        )
        try expectOccurrences(
            of: "CadenceTaskQuerySupport.openTasks(from: tasksInActiveContainers)",
            at: ["Cadence/macOS/Views/KanbanBoardSupport.swift": 1]
        )
    }

    /// Without this, every zero above could be a scan reading an empty string — the exact failure
    /// mode a `/tmp` against `/private/tmp` path mismatch produces on an isolated build tree.
    @Test func theSourceScanIsNotVacuousInCancelledTaskReachability() throws {
        let files = try swiftFiles(under: "Cadence")

        #expect(files.count > 300, "the source scan found \(files.count) files and cannot be doing its job")
        #expect(files.contains("Cadence/Shared/CadenceTaskQuerySupport.swift"))
        #expect(files.contains("Cadence/Shared/CadenceTaskQuerySharedSupport.swift"))
        #expect(files.contains("Cadence/iOS/iOSTaskViews.swift"))
        #expect(files.contains("Cadence/iOS/iOSTaskDetailComponents.swift"))
        #expect(files.contains("Cadence/macOS/Views/TasksPanelComponents.swift"))
        #expect(files.contains("Cadence/macOS/Views/CalendarBoardDayColumnSupportViews.swift"))
        #expect(files.contains("Cadence/iOS/iOSCalendarBoardView.swift"))

        let queries = try strippingComments(sourceFile("Cadence/Shared/CadenceTaskQuerySharedSupport.swift"))
        #expect(queries.contains("static func isFinishedTask"))

        let row = try strippingComments(sourceFile("Cadence/iOS/iOSTaskViews.swift"))
        #expect(row.contains("struct iOSTaskRow: View"))

        let macColumn = try strippingComments(sourceFile("Cadence/macOS/Views/CalendarBoardDayColumnSupportViews.swift"))
        #expect(macColumn.contains("struct CalendarBoardDayColumn: View"))

        let iosColumn = try strippingComments(sourceFile("Cadence/iOS/iOSCalendarBoardView.swift"))
        #expect(iosColumn.contains("struct iOSCalendarBoardDayColumn: View"))

        #expect(files.contains("Cadence/macOS/Views/KanbanSectionColumnView.swift"))
        #expect(files.contains("Cadence/macOS/Views/KanbanListColumnView.swift"))
        #expect(files.contains("Cadence/macOS/Views/KanbanBoardSupport.swift"))
        #expect(files.contains("Cadence/macOS/Views/KanbanListSectionSupportViews.swift"))

        let sectionColumn = try strippingComments(sourceFile("Cadence/macOS/Views/KanbanSectionColumnView.swift"))
        #expect(sectionColumn.contains("struct ListSectionKanbanColumn: View"))
        let listColumn = try strippingComments(sourceFile("Cadence/macOS/Views/KanbanListColumnView.swift"))
        #expect(listColumn.contains("struct TaskListKanbanColumn: View"))
        let boardSupport = try strippingComments(sourceFile("Cadence/macOS/Views/KanbanBoardSupport.swift"))
        #expect(boardSupport.contains("static func columnHalves(from tasks: [AppTask])"))
        let boardCaller = try strippingComments(sourceFile("Cadence/macOS/Views/KanbanListSectionSupportViews.swift"))
        #expect(boardCaller.contains("struct ListSectionsKanbanView: View"))
    }
}

// MARK: - Source-reading helpers

/// The retired active-half split, receiver-agnostic and whitespace-tolerant: any `filter` whose
/// entire predicate is `!$0.isDone`.
private let activeHalfSplitOnDoneAlone = "\\.filter\\s*\\{\\s*!\\s*\\$0\\.isDone\\s*\\}"

private extension String {
    /// Regex match count, for scans where a bare substring over-matches or under-matches.
    func matchCount(ofPattern pattern: String) -> Int {
        var count = 0
        var searchRange = startIndex..<endIndex
        while let found = range(of: pattern, options: .regularExpression, range: searchRange) {
            count += 1
            searchRange = found.upperBound..<endIndex
        }
        return count
    }
}

/// `expectOccurrences`, but the needle is a regular expression. Prefer this whenever a substring
/// would also match code that is perfectly fine — see T-227.
private func expectPatternOccurrences(
    of pattern: String,
    at files: [String: Int],
    sourceLocation: SourceLocation = #_sourceLocation
) throws {
    for (path, expected) in files {
        let code = try strippingComments(sourceFile(path))
        let actual = code.matchCount(ofPattern: pattern)
        #expect(
            actual == expected,
            "\(path) matches /\(pattern)/ \(actual) times, expected \(expected)",
            sourceLocation: sourceLocation
        )
    }
}

/// Fails unless `text` occurs exactly `count` times as live code in each listed file.
///
/// Exact counts, not "contains": a mutation run against `CadenceSharedBoardChromeTests` caught a
/// version asserting only that each file mentioned the shared decision somewhere, and reverting one
/// of four call sites left it green.
private func expectOccurrences(
    of text: String,
    at files: [String: Int],
    sourceLocation: SourceLocation = #_sourceLocation
) throws {
    for (path, expected) in files {
        let code = try strippingComments(sourceFile(path))
        let actual = code.components(separatedBy: text).count - 1
        #expect(
            actual == expected,
            "\(path) contains \(text) \(actual) times, expected \(expected)",
            sourceLocation: sourceLocation
        )
    }
}

private func repositoryRoot() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

/// `enumerator(atPath:)` rather than `enumerator(at:)`: the URL variant yields absolute paths, and
/// `#filePath` can name the repo through a symlinked prefix (`/tmp` against `/private/tmp` on an
/// isolated build tree) that `FileManager` resolves and the literal does not.
private func swiftFiles(under relativeDirectory: String) throws -> [String] {
    let directory = repositoryRoot().appendingPathComponent(relativeDirectory)
    guard let enumerator = FileManager.default.enumerator(atPath: directory.path) else {
        return []
    }
    return enumerator.compactMap { element in
        guard let relativePath = element as? String, relativePath.hasSuffix(".swift") else { return nil }
        return "\(relativeDirectory)/\(relativePath)"
    }
}

private func sourceFile(_ relativePath: String) throws -> String {
    try String(contentsOf: repositoryRoot().appendingPathComponent(relativePath), encoding: .utf8)
}

/// Blanks `//` line comments and `/* */` block comments so the assertions read code rather than
/// prose. Crude on purpose: a `//` inside a string literal is blanked too, which can only make
/// these checks stricter about what counts as a comment, never looser about live code.
private func strippingComments(_ source: String) throws -> String {
    // T-1269/T-1270: one pass per pattern, in CadenceSourceScan, on the guarded
    // `(?<!:)//` that the slashes in a URL cannot trigger.
    return CadenceSourceScan.strippingComments(source)
}

#endif
