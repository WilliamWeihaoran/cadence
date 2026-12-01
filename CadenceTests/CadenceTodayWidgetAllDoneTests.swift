import Foundation
import SwiftData
import Testing
@testable import Cadence

/// **[[T-18877]]: the Today widget tells a finished day from an untouched one.** Its empty tile said
/// "Nothing planned today" after every task planned today was ticked, while the app's Today listed
/// them under "Completed Today". The tile now counts the day's settled work by the app's own
/// membership test, `AppTask.isSettled(in:)`, which `CadenceTaskQuerySupport.completedTodayTasks`
/// also reads -- so these tests drive both and require the same answer.
@MainActor
struct CadenceTodayWidgetAllDoneTests {
    private let todayKey = "2026-08-11"

    private var todayRange: Range<Date> {
        get throws { try #require(AppTask.calendarDayRange(for: todayKey)) }
    }

    private func task(
        _ title: String,
        scheduled: String = "",
        status: TaskStatus = .todo,
        completedAt: Date? = nil
    ) -> AppTask {
        let task = AppTask(title: title)
        task.scheduledDate = scheduled
        task.status = status
        task.completedAt = completedAt
        return task
    }

    @Test func aDayWhosePlannedWorkIsAllTickedSaysAllDone() throws {
        let midday = try todayRange.lowerBound.addingTimeInterval(12 * 3600)
        let finished = task("Planned and ticked", scheduled: todayKey, status: .done, completedAt: midday)

        let snapshot = CadenceTodayWidgetSupport.snapshot(
            from: [],
            settledTasks: [finished],
            todayKey: todayKey
        )

        #expect(snapshot.state == .empty)
        #expect(snapshot.completedTodayCount == 1)
        #expect(snapshot.emptyTitle == CadenceTodayWidgetCopy.allDoneTitle)
        #expect(snapshot.emptyTitle == "All done today")
    }

    @Test func anUntouchedDayKeepsNothingPlanned() throws {
        let yesterday = try todayRange.lowerBound.addingTimeInterval(-3600)
        // Settled, but the hour before today began: not today's work, on the app's Today or here.
        let finishedYesterday = task("Ticked yesterday", scheduled: todayKey, status: .done, completedAt: yesterday)

        let snapshot = CadenceTodayWidgetSupport.snapshot(
            from: [],
            settledTasks: [finishedYesterday],
            todayKey: todayKey
        )

        #expect(snapshot.state == .empty)
        #expect(snapshot.completedTodayCount == 0)
        #expect(snapshot.emptyTitle == CadenceTodayWidgetCopy.emptyTitle)
        #expect(CadenceTaskQuerySupport.completedTodayTasks(from: [finishedYesterday], todayKey: todayKey).isEmpty)
    }

    /// A row the tile is hiding because it was just ticked on the tile itself is the day's
    /// finished work, even before the store read shows it settled.
    @Test func theLastRowTickedOnTheTileSaysAllDone() throws {
        let planned = task("Planned", scheduled: todayKey)

        let snapshot = CadenceTodayWidgetSupport.snapshot(
            from: [planned],
            todayKey: todayKey,
            suppressedTaskIDs: [planned.id]
        )

        #expect(snapshot.state == .empty)
        #expect(snapshot.emptyTitle == CadenceTodayWidgetCopy.allDoneTitle)
    }

    /// Open work still wins: the count is carried, but the tile is not empty, so no empty title is
    /// drawn at all -- and the untouched-day snapshot with open rows is unchanged.
    @Test func openWorkKeepsTheTileReady() throws {
        let midday = try todayRange.lowerBound.addingTimeInterval(12 * 3600)
        let snapshot = CadenceTodayWidgetSupport.snapshot(
            from: [task("Still open", scheduled: todayKey)],
            settledTasks: [task("Done", scheduled: todayKey, status: .done, completedAt: midday)],
            todayKey: todayKey
        )

        #expect(snapshot.state == .ready)
        #expect(snapshot.totalCount == 1)
        #expect(snapshot.completedTodayCount == 1)
    }

    /// **Widget and app agree, through the store.** The same fixtures go once through the widget's
    /// store query and snapshot, and once through every row into the app's Completed Today; the
    /// ids must match. The fixtures include each clause of the rule: done today, cancelled today,
    /// an archive's wind-down cancellation today (excluded, [[T-18610]]), done yesterday, and open.
    @Test func theWidgetCountsExactlyWhatTheAppsTodayListsAsCompleted() throws {
        let container = try CadenceModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let midday = try todayRange.lowerBound.addingTimeInterval(12 * 3600)
        let yesterday = try todayRange.lowerBound.addingTimeInterval(-3600)

        let doneToday = task("Done today", scheduled: todayKey, status: .done, completedAt: midday)
        let cancelledToday = task("Cancelled today", status: .cancelled, completedAt: midday)
        let doneYesterday = task("Done yesterday", status: .done, completedAt: yesterday)
        let open = task("Open", scheduled: "2026-08-20")
        let wound = task("Wound down", status: .cancelled, completedAt: midday)
        let archived = Project(name: "Archived")
        for row in [doneToday, cancelledToday, doneYesterday, open, wound] { context.insert(row) }
        context.insert(archived)
        wound.project = archived
        archived.status = .archived
        try context.save()

        let everyRow = try context.fetch(FetchDescriptor<AppTask>())
        let app = Set(CadenceTaskQuerySupport.completedTodayTasks(from: everyRow, todayKey: todayKey).map(\.id))

        let queried = try context.fetch(
            CadenceTodayWidgetSupport.settledTaskFetchDescriptor(since: todayRange.lowerBound)
        )
        let widget = try CadenceTodayWidgetSupport.snapshot(modelContext: context, todayKey: todayKey)

        // Non-vacuity: the store really holds every kind, and the query dropped the two it must.
        #expect(everyRow.count == 5)
        #expect(app == [doneToday.id, cancelledToday.id])
        #expect(Set(queried.map(\.id)) == [doneToday.id, cancelledToday.id, wound.id])
        #expect(widget.completedTodayCount == app.count)
        #expect(widget.state == .empty)
        #expect(widget.emptyTitle == CadenceTodayWidgetCopy.allDoneTitle)
    }
}
