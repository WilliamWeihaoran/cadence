import SwiftUI
import SwiftData

/// A foreground reconcile must not reuse models registered before an extension's write.
@MainActor
struct CadenceForegroundNotificationSnapshot {
    let context: ModelContext
    let tasks: [AppTask]
    /// [[T-15486]]: set only for the default, unfiltered fetch -- the one read that is every task in
    /// the store. An injected `fetch` may filter, so it proves nothing.
    let completeStore: NotificationCompleteStoreRead?

    init(
        container: ModelContainer,
        fetch: ((ModelContext) throws -> [AppTask])? = nil
    ) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let tasks = try fetch?(context) ?? context.fetch(FetchDescriptor<AppTask>())
        self.tasks = tasks
        self.context = context
        self.completeStore = fetch == nil
            ? NotificationCompleteStoreRead(storeIdentity: ObjectIdentifier(container), taskIDs: Set(tasks.map(\.id)))
            : nil
    }
}

/// The leaving-active reconcile's read, on both platforms ([[T-15461]], [[T-15462]]).
///
/// The scene's own context can hold models registered before another process wrote — a widget
/// completion on iOS, an MCP write on macOS, or (after `refreshAppData()`'s swap) the window's
/// retired original context — and a reconcile over those re-arms a reminder the foreground pass
/// just withdrew. So this reads a fresh `CadenceForegroundNotificationSnapshot` whenever the
/// scene's context has nothing unsaved: the store then holds everything this process wrote.
/// Only when edits are still pending (a failed commit) does it read the scene's context, so
/// those edits are never dropped from the diff. A failed read throws; it never yields `[]`.
@MainActor
struct CadenceLeavingActiveNotificationInput {
    /// Whichever context `tasks` is registered in. Keep it alive until the reconcile has read them.
    let context: ModelContext
    let tasks: [AppTask]
    /// [[T-15486]]: the fresh read's proof of completeness; `nil` on the unsaved-edits path, whose
    /// pending deletes may yet be rolled back.
    let completeStore: NotificationCompleteStoreRead?

    init(
        sceneContext: ModelContext,
        fetch: ((ModelContext) throws -> [AppTask])? = nil
    ) throws {
        if sceneContext.hasChanges {
            self.tasks = try fetch?(sceneContext) ?? sceneContext.fetch(FetchDescriptor<AppTask>())
            self.context = sceneContext
            self.completeStore = nil
            return
        }
        let snapshot = try CadenceForegroundNotificationSnapshot(
            container: sceneContext.container,
            fetch: fetch
        )
        self.tasks = snapshot.tasks
        self.context = snapshot.context
        self.completeStore = snapshot.completeStore
    }
}

/// The identifier the app's one `WindowGroup` carries, so macOS's "New Window" item has a scene
/// to open ([[T-5953]]).
///
/// Declared here rather than beside that menu because the `Scene` is cross-platform and
/// `SceneBuilder` has no `#if` to hide an argument behind; the menu itself is macOS-only.
nonisolated enum CadenceWindowGroupID {
    static let main = "cadence-main"
}

@main
struct CadenceApp: App {
    // Optional since T-817: `PersistenceController.shared.container` is `nil` when the CloudKit
    // store, an on-disk recovery store, and a fully in-memory container have all failed to open.
    // `body` below reads this rather than force-unwrapping it, and falls back to
    // `CadenceTerminalRecoveryView` instead of a window group built around a store that does not
    // exist.
    let sharedModelContainer: ModelContainer?
#if os(macOS)
    @NSApplicationDelegateAdaptor(CadenceAppDelegate.self) private var appDelegate
#else
    // T-626. There was no adaptor on this side at all, so `CadenceIOSAppDelegate`'s only job —
    // subscribing to CloudKit's silent pushes — never ran on an iPhone and the device only learned
    // of a remote change when something else happened to poke the store.
    @UIApplicationDelegateAdaptor(CadenceIOSAppDelegate.self) private var appDelegate
#endif

    init() {
#if DEBUG
        // [[T-15751]]: the first statement of the launch, and in a Release build not a statement at
        // all. Returns immediately unless `CADENCE_INITIALIZE_CLOUDKIT_SCHEMA=1`; when that is set
        // it publishes the schema from a throwaway store under `tmp` and exits before any window,
        // any `PersistenceController` touch and any of the preference migrations below. It must
        // stay above them: the whole claim is that this path never opens the app-group store, and
        // a line that opened it first would be true of the line and false of the launch.
        CadenceCloudKitSchemaInitializer.runIfRequestedAndExit()
#endif
        // Silent-push registration is **not** here. `CadenceAppDelegate.applicationDidFinishLaunching`
        // is the one production caller of `CadenceRemoteNotificationRegistrar.registerIfNeeded()`,
        // and this initializer used to call it too — two launch callers for one registrar, while
        // every doc and commit message described the delegate as *the* registration site (T-468).
        // The two adaptors above guarantee a delegate exists on each platform, so nothing is lost
        // by leaving it to the one owner per platform. Pinned by
        // `CadenceLaunchWiringTests.exactlyOneLaunchCallerPerPlatformRegistersForSilentPush`, which
        // since T-626 requires exactly one launch caller **per platform** rather than one in total.
        //
        // Touch the singleton now so its init runs and registers the UNUserNotificationCenterDelegate
        // early. Deliberately does NOT call requestAuthorization() here — that stays gated behind an
        // explicit Settings button so there's no jarring cold-launch permission prompt.
        _ = NotificationManager.shared
        // The notes editor's Live/Edit/Preview picker is gone and live is the only mode, so the
        // stored selection is a key nobody reads. Clearing it is idempotent and touches no model
        // state — see `CadenceNotesEditorPreferences`.
        CadenceNotesEditorPreferences.purgeRetiredKeys()
        // [[T-8731]]: the Inbox and All Tasks read one Sort / Order / Group preference on both
        // platforms now, so a phone's retired one-chip `ios.*.sortMode` is projected onto the
        // shared keys once, at launch, before any page reads them. Idempotent, non-destructive
        // and a no-op on a device that has never stored the old value — see
        // `CadenceTaskPresentationPreferences`.
        CadenceTaskPresentationPreferences.migrateLegacyIOSSortModes()
        // [[T-8737]]: the same door for the Calendar page's view, style and zoom, which both
        // platforms read from one set of keys now. Seeds each from the phone's `ios.calendar.*`
        // or the Mac's `calendarZoomLevel` only while it is unset — see
        // `CadenceCalendarPreferences`.
        CadenceCalendarPreferences.migrateLegacyKeys()
        // [[T-18183]]: the Mac's pre-[[T-1274]] device-local sidebar layout keys, which made it
        // draw a different layout from iOS whenever no synced row existed. Purged, not migrated
        // into a row: this runs before CloudKit's first import, so a row seeded here would be the
        // newest and overwrite the one every other device already agreed on. Idempotent; see
        // `CadenceSidebarLayoutPreferenceStore.purgeRetiredDeviceLocalKeys`.
        CadenceSidebarLayoutPreferenceStore.purgeRetiredDeviceLocalKeys()
        // The same shape as the line above, one layer further out: a retired feature's leftovers
        // cleared on every cold launch, idempotently. The difference is where they live — these
        // are not this app's `UserDefaults` but the *operating system's* pending-notification
        // queue, which is why deleting the code that scheduled them did not remove them and why
        // this cannot wait for a reconcile pass that only runs on a scene-phase change. See
        // `CadenceRetiredHabitReminderPurge` for the full argument.
        Task { await CadenceRetiredHabitReminderPurge.run() }
        sharedModelContainer = PersistenceController.shared.container
    }

    var body: some Scene {
        // T-817. `SceneBuilder` cannot branch on this the way `body` used to try to: its only
        // `if`-support is `#available`, so there is no Scene-level "show a different window group
        // when there's no container". The `if let`/`else` therefore lives one level down, inside
        // `WindowGroup`'s plain `@ViewBuilder` content, and `.modelContainer(_:)` moves from the
        // `Scene` to each branch's own `View` — the same call `QuickTaskPanelController` and
        // `TaskNotesPanelController` already make on a floating panel's content, not the window
        // group around it. No container at all is not "run the normal app anyway": every view
        // under `macOSRootView`/`iOSRootView` assumes a working `ModelContext` exists, and forcing
        // one into existence around a store that failed three separate ways would be the
        // "wrong-but-running app" this launch already refused to be.
        // `CadenceTerminalRecoveryView` asks for no `.modelContainer` at all — it opens its own,
        // read-only, only if the user asks it to try.
        WindowGroup(id: CadenceWindowGroupID.main) {
            if let sharedModelContainer {
#if os(macOS)
                macOSRootView()
                    .environment(CadenceDeepLinkManager.shared)
                    .environment(CalendarManager.shared)
                    .environment(RemindersManager.shared)
                    .environment(NotificationManager.shared)
                    .environment(AISettingsManager.shared)
                    .environment(AppleAccountManager.shared)
                    .environment(FocusManager.shared)
                    .environment(DeleteConfirmationManager.shared)
                    .environment(HoveredTaskManager.shared)
                    .environment(HoveredEditableManager.shared)
                    .environment(HoveredKanbanColumnManager.shared)
                    .environment(HoveredSectionManager.shared)
                    .environment(HoveredTaskDatePickerManager.shared)
                    .environment(TaskCompletionAnimationManager.shared)
                    .environment(SectionCompletionAnimationManager.shared)
                    .environment(TaskCreationManager.shared)
                    .environment(TaskInspectorPresentationManager.shared)
                    .environment(TodayTimelineFocusManager.shared)
                    .environment(GlobalSearchManager.shared)
                    .environment(ListNavigationManager.shared)
                    .environment(NotesNavigationManager.shared)
                    .environment(CalendarNavigationManager.shared)
                    .environment(TaskSubtaskEntryManager.shared)
                    // The densest bar in the app is the list-detail Kanban tab bar: 220pt of
                    // minimum sidebar, ~350pt of tab cluster, ~310pt of Sort/Order/Show Archived
                    // controls, plus gaps and page padding — roughly 950pt before anything has to
                    // compress or truncate. Below that the window was reachable but visibly broken,
                    // so the floor is set just past it rather than left to the user to discover.
                    .frame(minWidth: 960, minHeight: 600)
                    // Inside the container, not outside it: the host holds a `@Query`.
                    // T-1307 — the accent, the sidebar tints and every task surface's sort
                    // setting follow the owner between their three devices from here.
                    .cadenceSyncedLook()
                    // T-1346 — and the templates the owner wrote follow them from here. A second
                    // hidden host rather than a widening of the one above: the look is mirrored
                    // into the app-group suite for the widget and is a bundle of small enum-ish
                    // values, the templates are one markdown-bearing string the widget never
                    // reads, and the two have different conflict rules.
                    .cadenceSyncedNoteTemplates()
                    .modelContainer(sharedModelContainer)
#else
                iOSRootView()
                    .environment(CadenceDeepLinkManager.shared)
                    // Injected beside the deep-link manager because it is the same kind of thing: a
                    // one-slot inbox a distant surface drops a navigation request into. iOS only —
                    // macOS says this with `FocusManager.startFocus(…)`, which it already has.
                    .environment(CadenceFocusHandoffCenter.shared)
                    // [[T-15548]]: the session itself, so leaving the Focus screen does not end it.
                    .environment(CadenceFocusSessionOwner.shared)
                    .environment(AISettingsManager.shared)
                    // [[T-8736]]: Settings → Account and the shared data reset read it on iOS too.
                    .environment(AppleAccountManager.shared)
                    .environment(iOSCalendarManager.shared)
                    .environment(NotificationManager.shared)
                    .environment(RemindersManager.shared)
                    // Inside the container, not outside it: the host holds a `@Query`.
                    // T-1307 — the accent, the sidebar tints and every task surface's sort
                    // setting follow the owner between their three devices from here.
                    .cadenceSyncedLook()
                    // T-1346 — and the templates the owner wrote follow them from here. A second
                    // hidden host rather than a widening of the one above: the look is mirrored
                    // into the app-group suite for the widget and is a bundle of small enum-ish
                    // values, the templates are one markdown-bearing string the widget never
                    // reads, and the two have different conflict rules.
                    .cadenceSyncedNoteTemplates()
                    .modelContainer(sharedModelContainer)
#endif
            } else {
                CadenceTerminalRecoveryView(failure: PersistenceController.terminalFailure)
#if os(macOS)
                    .frame(minWidth: 520, minHeight: 560)
#endif
            }
        }
        // **T-735.** Every `@AppStorage` in the app resolves against this rather than against
        // `UserDefaults.standard` directly. With no `-CadenceSuiteName` launch argument the two are
        // the same object, so this is inert in the product; under `scripts/simulator-claim.sh` it
        // is what stops one agent's remembered position from reading as another's date bug.
        .defaultAppStorage(CadenceDefaults.store)
#if os(macOS)
        .windowStyle(.hiddenTitleBar)
        // T-5953. The app's only `.commands`, and the reason it exists: with none, an unclaimed
        // Cmd+N reached SwiftUI's File ▸ New Window, and every overlay above is driven by a
        // `.shared` manager injected once, so a second window drew the New Task panel, Cmd+K and
        // the delete confirmation twice — over one SwiftData store with two writers on it.
        .commands { macOSRootMenuCommands() }
#else
        // [[T-18278]]: the iPad's hardware keys, listed in the iPadOS menu bar. The keys stay bound
        // by the surfaces that own their state; this names them. See `iOSMenuBarCommands`.
        .commands { iOSMenuBarCommands() }
#endif
    }
}
