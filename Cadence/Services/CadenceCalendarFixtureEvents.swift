import CoreGraphics
import EventKit
import Foundation

/// **[[T-3186]] — the committed way to put calendar events on screen without EventKit.**
///
/// Agents may not request EventKit permission and may not open the owner's real calendar, which is
/// the right rule and has one consequence nobody wrote down: **the calendar surfaces cannot be
/// looked at at all.** `CalendarEventDayCache` asks `CalendarManager.isAuthorized` first, an
/// agent or UI-test launch is disarmed by `CadenceEventKitLaunchGate`, and so every day answers
/// `[]`. Three agents in two days hand-built the same five patches in a scratch tree to get round
/// it (`calvisual`, `calsee`, `monthallday`); a restart cleared `/var/folders` and took all three.
/// Visual verification is the one thing tests cannot do for the calendar — [[T-3160]] shipped a
/// whole treatment swap unseen, and [[T-3163]]/[[T-3164]]/[[T-3165]] were found only by looking —
/// so the harness is committed rather than re-derived.
///
/// **Why this file and not `CadenceUITestScenarioSeed`.** That file is the seam for the *task*
/// half and stays it: it takes a `ModelContext` and writes SwiftData rows once, at launch. This
/// half writes nothing and owns no store. It answers a *read*, at fetch time, with objects that
/// are never saved — a different mechanism with a different lifetime, and folding it in would have
/// put `import EventKit` into the file whose whole job is the SwiftData store. It lives beside it
/// in `Cadence/Services/` rather than under `Cadence/macOS/`, with the rest of the launch-gate
/// vocabulary (`CadenceUITestSupport`, `CadenceEventKitLaunchGate`), because nothing in it is
/// desktop-only and the iOS calendar board will want it next — this repository has moved four
/// files out of an accidental `#if os(macOS)` already, each time after the accident had cost iOS a
/// feature. The *scenario name* still lives in `CadenceUITestScenarioSeed.Scenario`, because that
/// enum is the one place a launch's vocabulary is spelled and the task half and the event half of
/// one scenario must not be selectable separately.
///
/// **The safety constraint is the whole design.** The gate is `CADENCE_UI_TEST_MODE=1` **and** a
/// recognised `CADENCE_UI_TEST_SCENARIO` — the identical two-part shape
/// `CalendarBoardUITestEventSupport` has carried since [[T-1843]], and no new variable is
/// introduced. Either half alone answers `nil`, and `nil` means "ask EventKit", so a shipping
/// launch reaches exactly the code it reached before this file existed. The first half is also one
/// of `CadenceEventKitLaunchGate`'s three disarm signals, which makes the safety property
/// structural rather than a promise: **a launch that can see these fixtures is a launch that
/// cannot reach a real `EKEventStore`**, and `CadenceCalendarFixtureEventsTests` pins that
/// implication in both directions.
///
/// **Nothing here is saved and nothing is fetched.** `EKEvent(eventStore:)` and
/// `EKCalendar(for:eventStore:)` on objects that are never written need no TCC prompt and touch no
/// store — a reading, not an assumption: `CalendarBoardUITestEventSupport` has been doing it on
/// this surface since T-1843 and `CadenceTests` since T-693.
enum CadenceCalendarFixtureEvents {

    /// One fixture calendar's colour, as components rather than as a hex literal.
    ///
    /// `hex` is **derived** from the components, so a test can state the hue the ticket named
    /// (`#3D0000`) against the colour the screen is actually given, and the two cannot drift. It is
    /// also why no hex is hand-typed here: these are stand-ins for an external calendar's colour,
    /// which arrives out of EventKit and is not an app-defined colour at all, but spelling one as a
    /// literal would still read as the thing `AGENTS.md` forbids.
    /// Deliberately **not** `Equatable`: this enum's members are main-actor isolated, so a
    /// synthesised conformance is a main-actor-isolated one and using it from a `nonisolated`
    /// context is an error under the Swift 6 language mode. Identity between two hues is asked for
    /// by `hex`, which is the spelling a reader and a failure message both want anyway.
    struct Hue {
        let red: Int
        let green: Int
        let blue: Int

        var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }

        var cgColor: CGColor {
            CGColor(
                srgbRed: CGFloat(red) / 255,
                green: CGFloat(green) / 255,
                blue: CGFloat(blue) / 255,
                alpha: 1
            )
        }
    }

    /// One fixture event: a hue, a title, and a window in minutes of the day.
    struct Spec {
        let title: String
        let calendarTitle: String
        let hue: Hue
        /// Minutes from midnight. `nil` on the all-day entry, which has no time of day.
        let startMinute: Int?
        let durationMinutes: Int
        /// **[[T-8161]].** The event's `EKEvent.notes` — text that exists in Apple Calendar and
        /// in no Cadence note. Defaulted to `nil`, so every fixture written before this reads
        /// exactly as it did; the one spec that sets it is the only way to *look at* the merged
        /// Notes field doing the two things that cannot be faked from inside the app: showing an
        /// event's existing Apple Calendar text (rule 4), and appending it under a divider beside
        /// a Cadence note that says something else (rule 6).
        var nativeNotes: String? = nil
        /// **[[T-10103]].** When set, the event carries one `EKRecurrenceRule` of this frequency
        /// (interval 1, no end), so it is a series member to `CadenceEventNoteSupport
        /// .isRecurringSeriesMember` and both event editors draw [[T-8573]]'s "Repeats" strip.
        /// Defaulted to `nil`, so every other fixture stays a one-off; the rule is a value on an
        /// event that is never saved, so it needs no `EKEventStore` and expands no occurrences.
        var repeatFrequency: EKRecurrenceFrequency? = nil
        /// **[[T-12942]].** When true the event's calendar is a `ReadOnlyCalendar`, which answers
        /// `allowsContentModifications` false the way Holidays, Birthdays and subscribed feeds do.
        /// Defaulted to `false`, so every other fixture keeps the writable calendar it had.
        var isReadOnly: Bool = false
    }

    /// **[[T-12942]] — an unsaved calendar that EventKit's own question calls read-only.**
    ///
    /// `EKCalendar.allowsContentModifications` is get-only, and an unsaved `EKCalendar` answers
    /// `true` (`CalendarManagerScenarioTests` leans on that for its scratch calendar), so no
    /// property can be *set* to make a fixture calendar read-only. Overriding the getter does it
    /// with no seam in the app: `canModify`, `CalendarEventEditPopover.isEditable`,
    /// `CadenceEventNoteSupport.canMirrorNotes` and `writableCalendars`' filter all ask the
    /// calendar itself, so every surface reads the fixture exactly as it would read a real
    /// Holidays calendar.
    ///
    /// **Made by re-classing, not by `init`.** `EKCalendar(for:eventStore:)` is an Objective-C
    /// factory method, which Swift does not inherit into a subclass (measured: the subclass call
    /// does not compile), and the bare `init()` would be a calendar with no store at all. So the
    /// fixture makes an ordinary calendar the ordinary way and then sets its class to this one —
    /// legal because this subclass adds no storage, and done only when the object really is a
    /// plain `EKCalendar`, so a framework that ever returns a private subclass leaves the calendar
    /// writable (and `CadenceCalendarFixtureEventsTests` red) rather than stripping its methods.
    /// The tests measure the class, the answer, and the round trip through `EKEvent.calendar`.
    nonisolated final class ReadOnlyCalendar: EKCalendar {
        override var allowsContentModifications: Bool { false }

        static func adopt(_ calendar: EKCalendar) {
            guard object_getClass(calendar) == EKCalendar.self else { return }
            object_setClass(calendar, ReadOnlyCalendar.self)
        }
    }

    /// **The `calendar-hues` fixture: the two pathological hues [[T-3168]] is about, a pale
    /// control, and an all-day entry so the second cache door is exercised too.**
    ///
    /// `#3D0000` and `#0000FF` are the two hues named in T-3168 — a deep red and a primary blue,
    /// the pair whose event plates measured *louder* than a task plate before the chroma ceiling.
    /// The pale calendar is the control: it was already quiet, so a change that quietened
    /// everything equally would show up here as the pale block going dark.
    ///
    /// **The times are fixed, not derived from the clock.** A fixture whose band moves with the
    /// hour is a screenshot that cannot be retaken, and the scenario must mean the same thing on
    /// any day it runs — the rule `CadenceUITestScenarioSeed` already states for its dates.
    ///
    /// **The deep red overlaps the seeded task, and starts `cascadeOffsetMinutes` LATER than it.**
    /// The overlap is what puts an event plate and a task plate side by side in one frame, which
    /// is the only way [[T-3168]]'s claim — that an event now reads quieter *than a task* — can be
    /// checked at all. The offset is the half agent `compactcascade` found missing: two blocks
    /// that start on the same minute can only ever be a plain split.
    ///
    /// **Fifteen minutes does NOT make them cascade: the scenario photographs a SPLIT**
    /// ([[T-3220]]). `CadenceCalendarOverlapLayout.canStack` needs a start gap of at least
    /// `cascadeGapMinutes`, which is the block header's height in minutes: about 47 on iOS at
    /// rest, far above 15. And the Mac never cascades a task at all, because it passes
    /// `mayCascade` for events alone. So on both platforms the two plates sit in equal columns,
    /// side by side, which is all [[T-3168]]'s colour comparison needs. A fixture that must show
    /// a cascade has to derive its offset from `cascadeGapMinutes` at the zoom being photographed,
    /// as the layout tests do. The constant keeps its historical name.
    enum Fixture {
        static let deepRed = Hue(red: 0x3D, green: 0x00, blue: 0x00)
        static let pureBlue = Hue(red: 0x00, green: 0x00, blue: 0xFF)
        /// A pale cream, well above the band the ceiling binds on, so it is untouched by it.
        static let pale = Hue(red: 0xED, green: 0xE7, blue: 0xD3)

        /// 9:00. The seeded task starts here; the deep red event starts
        /// `cascadeOffsetMinutes` after it. See the note above.
        static let bandStartMinute = 9 * 60

        /// How far the deep red event starts after the task it overlaps: too little to cascade on
        /// either platform (see the note above; the name predates that finding). Named rather than
        /// folded into the spec below because the seed reads it too: "the task starts first, by
        /// this much" is one fact and must not be spelled in two places.
        static let cascadeOffsetMinutes = 15

        static let timed: [Spec] = [
            Spec(
                title: "Deep red event",
                calendarTitle: "Deep Red Calendar",
                hue: deepRed,
                startMinute: bandStartMinute + cascadeOffsetMinutes,
                durationMinutes: 60
            ),
            Spec(
                title: "Pure blue event",
                calendarTitle: "Pure Blue Calendar",
                hue: pureBlue,
                startMinute: bandStartMinute + 75,
                durationMinutes: 60
            ),
            // [[T-10103]]: the one REPEATING fixture, so [[T-8573]]'s strip has a positive case
            // to sight. The pale control carries it because a rule adds no block and moves none —
            // the timed count the Mac all-day band UI test pins and the colour comparison this
            // scenario photographs are both unchanged. The all-day entry stays a one-off: it is
            // the negative case, a sheet with no strip at all.
            Spec(
                title: "Pale event",
                calendarTitle: "Pale Calendar",
                hue: pale,
                startMinute: bandStartMinute + 150,
                durationMinutes: 60,
                repeatFrequency: .weekly
            ),
        ]

        static let allDay: [Spec] = [
            Spec(
                title: "Deep red all-day",
                calendarTitle: "Deep Red Calendar",
                hue: deepRed,
                startMinute: nil,
                durationMinutes: 24 * 60
            )
        ]

        /// **[[T-1474]] — the multi-day TIMED event, and the span rule it exists to pin.** Monday
        /// 07:30 to Thursday 16:15: four calendar days, and `isAllDay` is false. The owner's rule
        /// is that it draws as a block in the grid on all four days — its real start on the first,
        /// full height on the two between, its real end on the last — and touches the all-day
        /// strip on NONE of them. A long duration is not an all-day flag.
        ///
        /// It is a fixture so that a later reader who sees a four-day block and believes it a bug
        /// has a pinned example to read first (`CalendarAllDayAndDoneTaskParityTests`). It is
        /// deliberately NOT served by the `calendar-hues` doors below: that scenario answers today
        /// alone, and its 09:00 task-and-event overlap is the thing it photographs, which a 07:30
        /// block over the whole column would change.
        static let multiDay = MultiDaySpec(
            title: "Four-day timed event",
            startMinute: 7 * 60 + 30,
            endDayOffset: 3,
            endMinute: 16 * 60 + 15
        )
    }

    /// **[[T-3194]] — the `calendar-cascade` fixture: a real cascade and a populated day-header
    /// strip, on the surface `calendar-hues` cannot show either on.**
    ///
    /// `calendar-hues` seeds one 9:00 task 15 minutes ahead of an event, which is a SPLIT at every
    /// zoom, and no unscheduled task, so it can show neither the cascade [[T-3184]] ruled on nor
    /// the strip's task-beside-all-day-event question ([[T-3185]]). Agent `compactcascade` built
    /// this scene by hand in a scratch tree twice; it is committed so the third time is a launch.
    ///
    /// **The task's start gap is NOT the recipe's 40 minutes.** The recipe put the task at 13:10,
    /// 40 minutes into the lunch, which cascaded under the one-title-line threshold of the day
    /// (34 minutes). Since [[T-3193]] the iOS threshold at the resting 58pt hour is 47 minutes, so
    /// a 40-minute gap would photograph a split. The task starts `cascadeTaskGapMinutes` (50)
    /// into the lunch instead, which clears 47 at rest and every pinch above it (a taller hour is
    /// a smaller threshold); `CadenceCalendarFixtureEventsTests` measures that against the live
    /// layout rather than trusting this sentence. At regular width only events cascade, so an iPad
    /// draws the same pair as a split, which is the other half of T-3184's ruling.
    ///
    /// The seeded task half (the timed `Prep slides for review` and the unscheduled `Buy milk`)
    /// lives in `CadenceUITestScenarioSeed.Fixture`, which reads its start from here.
    enum CascadeFixture {
        static let lunchHue = Hue(red: 0x3B, green: 0x82, blue: 0xC4)
        static let offsiteHue = Hue(red: 0x5E, green: 0x9E, blue: 0x6E)

        /// 12:30 to 14:00, the event the task cascades over.
        static let lunchStartMinute = 12 * 60 + 30
        static let lunchDurationMinutes = 90

        /// How far into the lunch the seeded task starts. See the note above for why it is 50.
        static let cascadeTaskGapMinutes = 50

        /// The Apple Calendar text on `Lunch with Sam`, and the sentence [[T-8161]]'s rule (6) is
        /// about: it must survive beside a Cadence note that says something else, under a divider.
        /// Read back by `CadenceCalendarFixtureEventsTests` rather than typed twice.
        static let lunchNativeNotes = "Moved to the room on the fourth floor."

        static let timed: [Spec] = [
            Spec(
                title: "Lunch with Sam",
                calendarTitle: "Personal",
                hue: lunchHue,
                startMinute: lunchStartMinute,
                durationMinutes: lunchDurationMinutes,
                nativeNotes: lunchNativeNotes
            )
        ]

        static let allDay: [Spec] = [
            Spec(
                title: "Company offsite",
                calendarTitle: "Work",
                hue: offsiteHue,
                startMinute: nil,
                durationMinutes: 24 * 60
            )
        ]
    }

    /// **[[T-17622]] — the `calendar-sleep` fixture: a daily overnight series and a daily all-day
    /// series, on every day of whatever range is on screen.**
    ///
    /// Every other scenario answers today alone, so no fixture could draw the shapes [[T-16694]]
    /// and [[T-16696]] fixed: a daily 11 PM - 7 AM event puts LAST night's tail at the top of each
    /// day column and TONIGHT's head at the bottom, two occurrences of one series in one column,
    /// and a daily all-day event puts one chip on every Month cell. This scenario serves both for
    /// any day it is asked about, so Week and Month are a still frame (`simctl io screenshot` over
    /// a `cadence://calendar/<date>` link) rather than a gesture.
    ///
    /// **One held `EKEvent` per OCCURRENCE, not per title.** The overnight occurrence that starts
    /// on day D is the same object whether day D (its head) or day D+1 (its tail) asks, as one
    /// EventKit occurrence would be, and the occurrences of different nights are different objects.
    /// Note what this cannot reproduce: unsaved fixture events never share a
    /// `calendarItemIdentifier`, as real occurrences of one series do, so the frame shows the
    /// layout of two occurrences per column but not the shared-identifier input [[T-16694]]'s
    /// keying fix answers; `iOSCalendarTimelineBlockLayout.uniqueEventKeys` is unit-tested for that.
    ///
    /// The seeded task half (a timed `Morning run` at 6:00 on today, inside last night's tail)
    /// lives in `CadenceUITestScenarioSeed.Fixture`.
    enum SleepFixture {
        static let sleepHue = Hue(red: 0x5B, green: 0x5F, blue: 0xC7)
        static let routineHue = Hue(red: 0xC2, green: 0x7C, blue: 0x0E)

        /// 23:00 for eight hours: it ends at 07:00 the next morning.
        static let sleepStartMinute = 23 * 60
        static let sleepDurationMinutes = 8 * 60

        static let sleep = Spec(
            title: "Sleep",
            calendarTitle: "Health",
            hue: sleepHue,
            startMinute: sleepStartMinute,
            durationMinutes: sleepDurationMinutes,
            repeatFrequency: .daily
        )

        static let allDay = Spec(
            title: "Daily review",
            calendarTitle: "Routine",
            hue: routineHue,
            startMinute: nil,
            durationMinutes: 24 * 60,
            repeatFrequency: .daily
        )
    }

    /// **[[T-12942]] — the `calendar-read-only` fixture: one event on a calendar EventKit would
    /// refuse to write, and one on a calendar it would not, both on today.**
    ///
    /// Every launch an agent may make is EventKit-disarmed (`CadenceEventKitLaunchGate`), so no
    /// agent had ever seen a read-only event: the read-only Calendar row "Holidays (Read-only)"
    /// ([[T-12753]], [[T-12762]]), the inert event editor and the read-only notice were landed from
    /// tests alone. `Bank holiday` is on `Holidays`, a `ReadOnlyCalendar`; `Design review` is on
    /// `Work`, writable, so the same frame shows the contrast — an editable event's calendar menu
    /// offers `Work` and never `Holidays`. Both calendars are offered to the event editors through
    /// `servedCalendars`, which is what lets the Calendar row name them at all: the managers'
    /// `availableCalendars` is empty on a disarmed launch, and an event whose calendar is in no
    /// list reads as a missing calendar.
    enum ReadOnlyFixture {
        static let holidaysCalendarTitle = "Holidays"
        static let holidaysHue = Hue(red: 0x2E, green: 0x9E, blue: 0x5B)
        static let workHue = Hue(red: 0x3B, green: 0x6E, blue: 0xC4)

        static let timed: [Spec] = [
            Spec(
                title: "Design review",
                calendarTitle: "Work",
                hue: workHue,
                startMinute: 10 * 60,
                durationMinutes: 60
            )
        ]

        static let allDay: [Spec] = [
            Spec(
                title: "Bank holiday",
                calendarTitle: holidaysCalendarTitle,
                hue: holidaysHue,
                startMinute: nil,
                durationMinutes: 24 * 60,
                isReadOnly: true
            )
        ]
    }

    /// A timed event that starts on one day and ends `endDayOffset` days later. See
    /// `Fixture.multiDay`.
    struct MultiDaySpec {
        let title: String
        /// Minutes from midnight on the first day.
        let startMinute: Int
        /// How many days after the first one it ends on.
        let endDayOffset: Int
        /// Minutes from midnight on the last day.
        let endMinute: Int

        /// The span, anchored on `firstDay`. Dates only, so the rule is checked without an
        /// `EKEventStore` of any kind.
        func interval(anchoredOn firstDay: Date, calendar: Calendar = .current) -> DateInterval {
            let dayStart = calendar.startOfDay(for: firstDay)
            // Minutes of day are SET on the wall clock, never added to midnight ([[T-4220]]): on a
            // 23- or 25-hour day an added 450 minutes is 08:30 or 06:30, not 07:30.
            let start = CadenceCalendarEventTiming.startDate(
                day: dayStart, startMin: startMinute, calendar: calendar
            ) ?? dayStart
            let lastDay = calendar.date(byAdding: .day, value: endDayOffset, to: dayStart) ?? dayStart
            let end = CadenceCalendarEventTiming.startDate(
                day: lastDay, startMin: endMinute, calendar: calendar
            ) ?? lastDay
            return DateInterval(start: start, end: max(start, end))
        }
    }

    /// `true` only for a launch that asked for the fixture scenario by name **and** carries the
    /// test-mode flag. Pure over its input, so it is driven with literal dictionaries rather than
    /// by launching — the shape `CadenceEventKitLaunchGate.isDisarmed(in:)` already has.
    static func isActive(in environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        activeScenario(in: environment) != nil
    }

    /// The calendar scenario this launch asked for, or `nil`. The two-part gate lives here once,
    /// so `isActive` and the spec choice below cannot disagree about which launches are inside it.
    static func activeScenario(
        in environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> CadenceUITestScenarioSeed.Scenario? {
        guard environment[CadenceEventKitLaunchGate.uiTestModeVariable] == "1" else { return nil }
        switch CadenceUITestScenarioSeed.scenario(in: environment) {
        case .calendarHues: return .calendarHues
        case .calendarCascade: return .calendarCascade
        case .calendarChipStates: return .calendarChipStates
        case .calendarSleep: return .calendarSleep
        case .calendarReadOnly: return .calendarReadOnly
        case .todayGeometry, .todayRowCrush, .popoverAnchors, .searchTallSection, nil: return nil
        }
    }

    /// The day's timed fixtures, or `nil` for "ask EventKit" — which is every shipping launch.
    ///
    /// When it *is* asking it owns the whole answer, including the empty one for every day that is
    /// not today. Falling through to EventKit for the other columns would give the timeline under
    /// inspection two sources, and a block appearing in the wrong column would read as a layout
    /// defect rather than as a second source. Same reasoning as
    /// `CalendarBoardUITestEventSupport.injectedItems`.
    static func timedEvents(
        for date: Date,
        calendar: Calendar = .current,
        in environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [EKEvent]? {
        if activeScenario(in: environment) == .calendarSleep {
            // Last night's occurrence (its tail) and tonight's (its head): both overlap this day,
            // which is what an EventKit day fetch over a daily overnight series answers.
            let day = calendar.startOfDay(for: date)
            let previous = calendar.date(byAdding: .day, value: -1, to: day) ?? day
            return [previous, day].map { occurrence(of: SleepFixture.sleep, on: $0, calendar: calendar) }
        }
        return events(
            for: date,
            specs: { timedSpecs(for: $0) },
            calendar: calendar,
            in: environment
        )
    }

    /// The day's all-day fixtures, or `nil` for "ask EventKit". Same contract as above.
    static func allDayEvents(
        for date: Date,
        calendar: Calendar = .current,
        in environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [EKEvent]? {
        if activeScenario(in: environment) == .calendarSleep {
            return [occurrence(of: SleepFixture.allDay, on: calendar.startOfDay(for: date), calendar: calendar)]
        }
        return events(
            for: date,
            specs: { allDaySpecs(for: $0) },
            calendar: calendar,
            in: environment
        )
    }

    /// Which timed specs a today-only scenario serves. `calendar-chip-states` serves the cascade's
    /// events (its band overflow is tasks); `calendar-sleep` never reaches here.
    private static func timedSpecs(for scenario: CadenceUITestScenarioSeed.Scenario) -> [Spec] {
        switch scenario {
        case .calendarHues: Fixture.timed
        case .calendarReadOnly: ReadOnlyFixture.timed
        default: CascadeFixture.timed
        }
    }

    private static func allDaySpecs(for scenario: CadenceUITestScenarioSeed.Scenario) -> [Spec] {
        switch scenario {
        case .calendarHues: Fixture.allDay
        case .calendarReadOnly: ReadOnlyFixture.allDay
        default: CascadeFixture.allDay
        }
    }

    /// **[[T-12942]].** The calendars of every fixture event this launch has served, for the event
    /// editors' Calendar row, or `[]` outside the gate — which is every shipping launch, so the
    /// editors' list is exactly the managers' there.
    ///
    /// The managers' `availableCalendars` is empty on every fixture launch (the gate's first half
    /// disarms EventKit), so without this an opened fixture event's calendar is in no list and its
    /// row reads as a missing calendar. Answered from the held events rather than rebuilt, because
    /// the row matches by `calendarIdentifier` and an unsaved `EKCalendar` mints a fresh one each
    /// time it is made.
    static func servedCalendars(
        in environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [EKCalendar] {
        guard let scenario = activeScenario(in: environment) else { return [] }
        // This scenario's specs alone: the held events outlive a scenario in a process that asks
        // about several (the test host does), and another scenario's calendar in the menu would
        // be a calendar no event on screen is on.
        let titles: Set<String> = scenario == .calendarSleep
            ? [SleepFixture.sleep.title, SleepFixture.allDay.title]
            : Set((timedSpecs(for: scenario) + allDaySpecs(for: scenario)).map(\.title))
        var seen = Set<String>()
        return heldEvents
            .sorted { $0.key < $1.key }
            .map(\.value)
            .filter { titles.contains($0.title ?? "") }
            .compactMap(\.calendar)
            .filter { seen.insert($0.calendarIdentifier).inserted }
    }

    private static func events(
        for date: Date,
        specs: (CadenceUITestScenarioSeed.Scenario) -> [Spec],
        calendar: Calendar,
        in environment: [String: String]
    ) -> [EKEvent]? {
        guard let scenario = activeScenario(in: environment) else { return nil }
        guard DateFormatters.dateKey(from: date) == DateFormatters.todayKey() else { return [] }
        return specs(scenario).map { built(spec: $0, on: date, calendar: calendar) }
    }

    /// **Held once per spec title, and that is not an optimisation.** Titles are unique across both
    /// scenarios, so one launch's held events are never another scenario's. Every surface here
    /// re-renders on each store change, and a fresh `EKEvent` per render carries a fresh
    /// `calendarItemIdentifier` — a new `ForEach` identity, and therefore a block whose selection
    /// and popover `@State` reset underneath the pointer. The board seam learned this the same way.
    private static var heldEvents: [String: EKEvent] = [:]

    /// One occurrence of a `SleepFixture` series, held by title AND day, so each night is its
    /// own object and the same night is the same object from both days it touches.
    private static func occurrence(of spec: Spec, on day: Date, calendar: Calendar) -> EKEvent {
        built(
            spec: spec,
            on: day,
            calendar: calendar,
            holdKey: spec.title + "@" + DateFormatters.dateKey(from: day, calendar: calendar)
        )
    }

    private static func built(spec: Spec, on date: Date, calendar: Calendar, holdKey: String? = nil) -> EKEvent {
        let holdKey = holdKey ?? spec.title
        if let held = heldEvents[holdKey] { return held }
        let store = EKEventStore()
        let event = EKEvent(eventStore: store)
        // The unsaved `EKCalendar` is **measured, not decoration** ([[T-2047]]):
        // `CalendarEventEditPopover.init` reads `ekEvent.calendar` through an implicitly-unwrapped
        // optional, so a fixture event without one kills the app the moment its block is clicked.
        // It also carries the colour, which is the entire point of this fixture.
        let eventCalendar = EKCalendar(for: .event, eventStore: store)
        // [[T-12942]]: a read-only spec's calendar answers `allowsContentModifications` false.
        if spec.isReadOnly { ReadOnlyCalendar.adopt(eventCalendar) }
        eventCalendar.title = spec.calendarTitle
        eventCalendar.cgColor = spec.hue.cgColor
        event.calendar = eventCalendar
        event.title = spec.title
        event.notes = spec.nativeNotes
        if let frequency = spec.repeatFrequency {
            event.recurrenceRules = [EKRecurrenceRule(recurrenceWith: frequency, interval: 1, end: nil)]
        }
        let dayStart = calendar.startOfDay(for: date)
        if let startMinute = spec.startMinute {
            // Set on the wall clock, not added to midnight ([[T-4220]]); the end stays a duration.
            let start = CadenceCalendarEventTiming.startDate(
                day: dayStart, startMin: startMinute, calendar: calendar
            ) ?? dayStart
            event.startDate = start
            event.endDate = start.addingTimeInterval(TimeInterval(spec.durationMinutes * 60))
            event.isAllDay = false
        } else {
            event.startDate = dayStart
            event.endDate = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
            event.isAllDay = true
        }
        heldEvents[holdKey] = event
        return event
    }
}
