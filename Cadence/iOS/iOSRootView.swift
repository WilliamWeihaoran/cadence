#if os(iOS)
import SwiftData
import SwiftUI

enum iOSSidebarItem: Hashable {
    case today
    case allTasks
    case focus
    case inbox
    case calendar
    case notes
    case lists
    case search
    case settings
    case area(UUID)
    case project(UUID)
}

struct iOSRootView: View {
    @Environment(CadenceDeepLinkManager.self) private var deepLinkManager
    /// T-266. "Focus this" from a task row or a block sheet lands here as a `CadenceFocusHandoff`;
    /// this view is the only thing that can answer it, because navigation state lives here.
    @Environment(CadenceFocusHandoffCenter.self) private var focusHandoffCenter
    /// [[T-15548]]: told when the scene leaves and regains the foreground, here rather than on the
    /// Focus screen, because the session outlives that screen and a backgrounding with it gone
    /// still has to be noted ([[T-6223]]).
    @Environment(CadenceFocusSessionOwner.self) private var focusSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Read for two things, and neither is an observation: resolving a `.task` deep link to a real
    /// row before navigating, and handing a context to `CadenceUITestSupport.prepareAppState` on
    /// appear (T-2075). Both are fetches or writes by id, not a `@Query` — nothing here observes
    /// tasks. The scene-phase reconcile reads its container and its unsaved state ([[T-15462]]).
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Area.order) private var areas: [Area]
    @Query(sort: \Project.order) private var projects: [Project]
    @State private var selection: iOSSidebarItem? = .today
    /// One `NavigationPath` per compact tab, so switching tabs preserves where you were. Each is
    /// type-erased — see `iOSCompactTabPaths`.
    @State private var compactPaths = iOSCompactTabPaths()
    /// Restored across launches, like `ios.calendar.anchorDateKey`.
    ///
    /// Written from exactly two places, both of them deliberate acts: a tap on a bar item, and a
    /// deep link (which is a tap on a widget or a URL). Nothing derived, nothing measured, nothing
    /// written during layout — that is the lesson of `ecaf80f`, where a persisted navigation value
    /// took an initial scroll reading for a user action and then compounded across launches.
    @AppStorage("ios.compact.selectedTab") private var selectedTabRaw = CadenceCompactTab.defaultTab.rawValue
    @AppStorage("ios.compact.tasksSection") private var tasksSectionRaw = CadenceTasksSection.defaultSection.rawValue
    /// The feature screen sitting on each tab's stack, mirrored here because `NavigationPath` can
    /// be replaced and counted but never read back. Only the size-class bridge consults it; see
    /// `iOSCompactRootShell.onFeatureDestinationAppear`.
    @State private var compactPushedFeature: [CadenceCompactTab: CadenceFeatureDestination] = [:]
    /// [[T-18730]]: the list sitting on top of a tab's stack, mirrored for the same reason. Cleared
    /// whenever a feature appears on that tab or the tab's stack is replaced, so it only ever names
    /// the top. See `iOSCompactRootShell.onListRouteAppear`.
    @State private var compactPushedList: [CadenceCompactTab: CadenceCarriedListRoute] = [:]
    /// [[T-8791]]: Cmd+K asks Search to raise its field; a sidebar or More-list tap does not. Shared
    /// with both shells through the environment, since the compact shell builds its own Search.
    @State private var searchFocusRequest = CadenceSearchFocusRequest()
    /// [[T-13281]]: Cmd+N's composer. No `+` draws against it -- the key is the whole press --
    /// so its placement only satisfies the type; it never opens a palette.
    @State private var keyboardCapture = iOSCaptureInteraction(placement: .bottomCentre)
    /// [[T-18157]]: the one presenter every `+`'s host forwards to. Held here, above the size-class
    /// switch, so a resize across the compact/regular boundary cannot dismiss a half-typed composer
    /// by destroying the shell whose host presented it.
    @State private var capturePresenter = iOSCapturePresenter()
    /// [[T-18158]]: where the user was inside Notes and Lists, carried into whichever shell the
    /// size class builds next. Scene-scoped `@State`, never persisted -- see `CadenceShellPlaceCarry`.
    @State private var placeCarry = CadenceShellPlaceCarry()

    private var selectedTab: CadenceCompactTab {
        CadenceCompactTab.resolved(selectedTabRaw)
    }

    private var tasksSection: CadenceTasksSection {
        CadenceTasksSection.resolved(tasksSectionRaw)
    }

    /// The mirrored push, but only while the selected tab's stack is actually holding something.
    /// A tab popped back to its root keeps its last recorded value, and a count of zero is the one
    /// signal available that the value has been left behind.
    private var compactPushedDestination: CadenceFeatureDestination? {
        guard compactPaths[selectedTab].count > 0 else { return nil }
        return compactPushedFeature[selectedTab]
    }

    /// [[T-18730]]: the mirrored list push, under the same live-stack rule.
    private var compactPushedListRoute: CadenceCarriedListRoute? {
        guard compactPaths[selectedTab].count > 0 else { return nil }
        return compactPushedList[selectedTab]
    }

    /// [[T-18729]]: the sidebar's selection when it is a list row.
    private var selectedList: CadenceCarriedListRoute? {
        switch selection {
        case .area(let id): return .area(id)
        case .project(let id): return .project(id)
        default: return nil
        }
    }

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                iPadMacStyleRootShell(selection: $selection) {
                    detailView(for: selection ?? .today)
                }
            } else {
                iOSCompactRootShell(
                    selectedTab: Binding(
                        get: { selectedTab },
                        set: { selectedTabRaw = $0.rawValue }
                    ),
                    tasksSection: $tasksSectionRaw.compactTasksSection,
                    paths: $compactPaths,
                    onFeatureDestinationAppear: { tab, destination in
                        compactPushedFeature[tab] = destination
                        compactPushedList[tab] = nil
                    },
                    onListRouteAppear: { tab, route in
                        compactPushedList[tab] = route
                    }
                )
            }
        }
        // Both shells, one call. A banner that only appeared on the iPad sidebar shell would
        // recreate the macOS/iOS asymmetry it exists to close, one level down.
        .cadenceStartupIssueBanner(PersistenceController.startupIssue)
        .environment(searchFocusRequest)
        // [[T-18158]]: both shells' Notes and Lists read and write the carried place.
        .environment(placeCarry)
        // [[T-18157]] / [[T-18227]]: the editors a page or the iPad sidebar opens for itself (New
        // List / Edit, New / Edit Context, the Calendar's quick create) are presented from the
        // root rather than from a page, whose lifetime is one size class.
        .iOSPageEditorHost()
        // [[T-18252]]: Settings' archive import preview -- the chosen file and its mode -- for the
        // same reason: the Settings page is rebuilt with its shell.
        .iOSArchiveImportHost()
        // [[T-18252]]: Delete Account & Data's typed-phrase gate, and the reset it runs, for the
        // same reason.
        .iOSDataResetHost()
        // [[T-18252]]: a list's Notes folder sheet -- the folder name typed into it -- and its write.
        .iOSNoteFolderHost()
        // T-636, and `macOSRootView` says the same thing in the same place for the same reason:
        // the completion control is reached from six surfaces here and owned by none of them, so
        // a refused settle is named once at the shell rather than six times badly. Both shells,
        // one call — the rule the banner above records.
        //
        // **`shellOwnsTheSentence` is why it does not fire while a sheet is up (T-642).** Raising
        // this alert over a presented sheet does not layer over it on iOS 26: SwiftUI dismisses the
        // sheet to present the alert and never brings it back, so the user was told and lost the
        // editor they were told about. A sheet that can settle a task claims the sentence for as
        // long as it is on screen and draws it inline; this reads that claim rather than duplicating
        // the decision. Nothing is swallowed — the claim is dropped when the sheet goes, and the
        // flag with it.
        .alert(
            CadenceTaskMutationSupport.settleFailureAlertTitle,
            isPresented: Binding(
                get: {
                    CadenceTaskSettleFailureCenter.shared.shellOwnsTheSentence
                        && CadenceTaskSettleFailureCenter.shared.settleFailed
                },
                set: { if !$0 { CadenceTaskSettleFailureCenter.shared.clear() } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(CadencePendingChangePersistence.editFailureNotice)
        }
        // T-201, and the same "both shells, one call" reasoning. The task inspector used to be
        // presented by the row that opened it, so any status write that moved the task out of its
        // section took the row down and the panel with it. Presented here, its lifetime is the
        // shell's: nothing a page's own query does can reach it. One host rather than one per page
        // because a page that forgets is a page where tapping a row does nothing — and every route
        // into this UI passes through here. A sheet that grows task rows of its own needs a nearer
        // host, since a host that is already presenting cannot present again; `iOSTaskInspectorHost`
        // records which surfaces that applies to.
        .iOSTaskInspectorHost()
        // `.iOSBundleInspectorHost()` was applied here, T-217's second host: the Block panel was
        // presented by the bundle card and the timeline bundle block, both inside a
        // `ForEach(bundles)`, so the panel's own Save tore it down exactly when a re-date or a
        // re-time succeeded. [[T-3170]] removed every iOS Block surface, so there is no card, no
        // panel and no host — `iOSBundleInspectorHost.swift` is deleted with this line.
        // [[T-8766]]: Cmd+K opens Search from any page, as it does on the Mac (where the root key
        // monitor owns it). The hardware keyboard is the constraint: an iPad with one gets the
        // Mac's key, listed in the Cmd-hold overlay under the button's title. A zero-size,
        // transparent button rather than `.hidden()`, which can drop a button's shortcut. The
        // note editor's text view binds Cmd+Shift+K, never plain Cmd+K ([[T-5882]]), so a key
        // typed while editing reaches this through the responder chain.
        .background {
            Button("Search", action: openSearch)
                .keyboardShortcut("k", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            // [[T-13281]]: Cmd+N is New Task, as the Mac's File menu binds it ([[T-5953]]). It opens
            // the composer a plain tap on the `+` opens -- unscoped, through the same capture host --
            // and is listed in the Cmd-hold overlay as "New Task", the Mac item's title.
            Button("New Task", action: openNewTask)
                .keyboardShortcut("n", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        // [[T-18278]]: the two buttons' actions, published to the iPadOS menu bar's Search and New
        // Task items. The keys stay on the buttons above; see `iOSMenuBarCommands`.
        .iOSMenuBarPublish(.search, perform: openSearch)
        .iOSMenuBarPublish(.newTask, perform: openNewTask)
        // [[T-17173]]: Cmd+, opens Settings, the Mac's Cadence > Settings… key. See `iOSHardwareKeyCommand`.
        // Both shells, one route, as Cmd+K's `openSearch` does: the sidebar item, or More, pushed.
        .iOSCommandKey(.settings) {
            selection = CadenceFeatureDestination.settings.item
            apply(CadenceFeatureDestination.settings.compactRoute)
        }
        .iOSCaptureHost(keyboardCapture)
        // [[T-18157]]: every `+`'s composer is presented here, once, outside the shell switch, so
        // a Split View or Stage Manager resize keeps the draft on screen. After the Cmd+N host so
        // that host, like the shells', is inside the presenter's environment.
        .iOSCapturePresentationHost(capturePresenter)
        .background(Theme.bg)
        // Both shells, one call ([[T-9975]]). The palette's blue was declared only on the iPhone's
        // tab shell, so on the iPad sidebar shell every control that inherits its tint and sits
        // outside a sheet declaring its own (a page's field cursor, a menu's checkmark) drew the
        // system blue instead. After the inspector host, so this wraps it as well as both shells.
        .tint(Theme.blue)
        .preferredColorScheme(.dark)
        .statusBarHidden(horizontalSizeClass == .regular)
        .onOpenURL { url in
            CadenceDeepLinkManager.shared.handle(url)
        }
        // **T-2075/T-2074 — the call `macOSRootView` has made since UI-test mode existed, and this
        // root did not.** `CadenceUITestSupport.prepareAppState` was reached from exactly one place
        // in the app, `macOSRootView.swift`, so `CADENCE_UI_TEST_MODE`, `CADENCE_RESET_USER_DEFAULTS`
        // and `CADENCE_UI_TEST_SCENARIO` seeded **nothing** here. The dangerous half was that the
        // *store redirect* still worked — `CadenceUITestStoreDirectory` resolves
        // `CADENCE_UI_TEST_STORE_ID` on its own, before any view exists — so a seeded iOS launch
        // came up on a private, correctly isolated, and completely empty store, and a test asserting
        // against it would have passed for the wrong reason.
        //
        // Attached beside `.onOpenURL` rather than inside a shell, because both shells are below
        // this view and either one may be the one that appears: a call on the compact shell alone
        // would leave an iPad launch unseeded, which is the same defect one level down.
        .onAppear {
            CadenceUITestSupport.prepareAppState(modelContext: modelContext)
            // [[T-18715]]: a launch that is already `.active` here gets no `.onChange` edge below.
            // Before the route, as the Focus screen restores before it accepts a handoff.
            if scenePhase == .active { focusSession.adoptPersistedSession(in: modelContext) }
            // T-3049: the `.onChange` below never sees a route that was already standing when this
            // view first rendered, which is the shape of a widget or reminder tap that cold-launches
            // the app. After the seeding, so a seeded launch routes against the seeded state.
            // `takeUnappliedRoute()` is what keeps the pair exactly-once.
            handleDeepLinkRoute()
        }
        .onChange(of: deepLinkManager.route?.token) { _, _ in
            handleDeepLinkRoute()
        }
        // T-334. Split View and Stage Manager make the regular/compact switch an ordinary gesture,
        // and until this existed it was the one navigation event that carried nothing across: the
        // shell the user was *not* looking at kept whatever it was last told, so Calendar on iPad
        // narrowed into a stale Tasks and compact Calendar widened back into a stale Today. Deep
        // links and the Focus handoff had always written both shells; plain navigation never did.
        //
        // Bridged here rather than on every selection write because this is the only moment the
        // two stores are asked to agree, and because a bridge on each write is two properties
        // observing each other — the shape that turns one tap into a loop.
        .onChange(of: horizontalSizeClass) { previous, sizeClass in
            // `nil -> something` is the shell being told its width for the first time, not a
            // resize, and there is nothing to carry across it. Bridging there would read the
            // sidebar's `@State` default of Today against a *restored* `ios.compact.selectedTab`,
            // decide they disagree, and write the default over the restored tab — a launch that
            // silently forgets which tab you left the app on.
            guard previous != nil else { return }
            bridgeNavigation(to: sizeClass)
        }
        // The shell navigates; the Focus screen adopts. Split that way because they are two
        // different pieces of knowledge — which tab owns Focus, and what happens to the session
        // already on the clock — and only one of them belongs to a root view.
        .onChange(of: focusHandoffCenter.pending?.id) { _, pending in
            guard pending != nil else { return }
            routeToFocus()
        }
        .onChange(of: scenePhase) { oldPhase, phase in
            // [[T-7871]]: first, so the widgets and the reconcile below read the typing too. iOS
            // kills a suspended app without notice; held editor text must be in the store now.
            MarkdownEditorTerminationFlush.shared.flushPendingEditorContentOnLeavingActive(
                phase,
                committing: modelContext
            )
            // [[T-8203]]: settle a running completion fill before the widgets reload.
            TaskCompletionAnimationManager.shared.settleAllPending(onLeaving: phase)
            // [[T-18674]]: on the leaving edge only, and forced. Arriving passes through
            // `.inactive` too; reloading there stamped the throttle and dropped this reload.
            if CadenceWidgetRefreshCenter.reloadsOnScenePhaseChange(from: oldPhase, to: phase) {
                CadenceWidgetRefreshCenter.reloadAllWidgets(force: true)
            }
            // [[T-15548]]: the Focus session notes the gap here, so it is noted with Focus gone too.
            // [[T-18715]]: a session an eviction left on disk is adopted first, so the gap is
            // measured to now rather than to whenever Focus is next opened.
            if case .active = phase { focusSession.adoptPersistedSession(in: modelContext) }
            switch phase {
            case .background: focusSession.leaveForeground()
            case .active: focusSession.returnToForeground()
            default: break
            }
            if phase == .active {
                let container = modelContext.container
                Task {
                    do {
                        let snapshot = try CadenceForegroundNotificationSnapshot(container: container)
                        await NotificationManager.shared.reconcile(tasks: snapshot.tasks, completeStore: snapshot.completeStore)
                        withExtendedLifetime(snapshot) {}
                    } catch {
                        // An empty list cancels every request. A failed read must leave them alone.
                        return
                    }
                }
                return
            }
            // [[T-15462]]: leaving active reads fresh too. The flush above has committed this
            // process's edits, and a root `@Query` here held pre-widget models for the session, so
            // a widget completion's reminder was re-armed on every backgrounding. Read now, before
            // the `Task`, so the read is ordered after the flush; a failed read reconciles nothing.
            // This fixes notification input only; it deliberately does not replace the UI context.
            guard let input = try? CadenceLeavingActiveNotificationInput(sceneContext: modelContext) else {
                return
            }
            Task {
                await NotificationManager.shared.reconcile(tasks: input.tasks, completeStore: input.completeStore)
                withExtendedLifetime(input) {}
            }
        }
    }

    @ViewBuilder
    private func detailView(for item: iOSSidebarItem) -> some View {
        switch item {
        case .today:
            iOSTodayView()
        // One branch, one view: All Tasks and Inbox are two views of one page now, and separate
        // `switch` arms would give SwiftUI two identities and reset the page every time something
        // navigated between them.
        case .allTasks, .inbox:
            iOSTasksPageView(requestedScope: item == .inbox ? .inbox : nil)
        case .focus:
            iOSFocusView()
        case .calendar:
            iOSCalendarView()
        case .notes:
            NavigationStack {
                iOSNotesView(carriesPlaceAcrossShells: true)
                    .toolbar(.hidden, for: .navigationBar)
            }
        case .lists:
            NavigationStack {
                iOSListsView()
            }
        case .search:
            NavigationStack {
                iOSSearchView()
            }
        case .settings:
            iOSSettingsView()
        case .area(let id):
            if let area = areas.first(where: { $0.id == id }) {
                iOSListDetailView(area: area)
            } else {
                iOSMissingListView()
            }
        case .project(let id):
            if let project = projects.first(where: { $0.id == id }) {
                iOSListDetailView(project: project)
            } else {
                iOSMissingListView()
            }
        }
    }
}

private extension String {
    nonisolated var compactTasksSection: CadenceTasksSection {
        get { CadenceTasksSection.resolved(self) }
        set { self = newValue.rawValue }
    }
}

private extension iOSRootView {
    /// One route, resolved once, applied to both shells.
    ///
    /// The compact half is the part that changed shape: a link used to be a push onto the single
    /// stack, and now it has to answer *which tab* first. `CadenceCompactRoute` (in `Shared/`, with
    /// tests) is where that answer lives, so a widget tap cannot land on the wrong tab without a
    /// test failing.
    func handleDeepLinkRoute() {
        // `takeUnappliedRoute()`, not `route?.deepLink`: this is reached from `.onAppear` as well
        // as from `.onChange`, and exactly one of them should win for any one route (T-3049).
        guard let deepLink = deepLinkManager.takeUnappliedRoute() else { return }
        // Not `deepLink.featureDestination`: a `.task` link has to be resolved against the store
        // first, because Today's scope is narrower than "any task" and the id it arms has no owner
        // outside a rendered row. `CadenceDeepLinkResolutionSupport` holds that decision, in
        // `Shared/` where `CadenceTests` can reach it.
        let destination = deepLinkManager.resolvedDestination(
            for: deepLink,
            modelContext: modelContext
        )
        selection = destination.item
        apply(destination.compactRoute)
    }

    /// Cmd+K ([[T-8766]]). Both shells, one route, like a deep link: the sidebar's Search item for
    /// the regular shell, and Search's compact route (More, pushed) for the compact one -- the same
    /// two places the sidebar header's Search button and the More list reach.
    func openSearch() {
        let destination = CadenceFeatureDestination.search
        selection = destination.item
        apply(destination.compactRoute)
        // [[T-8791]]: the key means "I am about to type", so the field is raised -- by request,
        // never on appear, so reaching Search any other way leaves the keyboard down.
        searchFocusRequest.request()
    }

    /// Cmd+N ([[T-13281]]): what a plain tap on either `+` asks for, so the key and the button
    /// open one composer with one seed.
    func openNewTask() {
        keyboardCapture.request(.task(CadenceCaptureSeedResolver.seed(for: .tap, dropKey: nil, todayKey: DateFormatters.todayKey())))
    }

    /// Show the Focus screen on whichever shell is up, without disturbing a Focus screen already
    /// standing.
    ///
    /// The route comes from `CadenceCompactRoute` rather than being spelled here, so "the More tab,
    /// pushed" has one source and stays true if Focus ever moves. The equality guard is the part
    /// that is not decoration: replacing the stack with an equal-valued `NavigationPath` while the
    /// user is *on* Focus risks handing SwiftUI a fresh view identity, and a fresh `iOSFocusView`
    /// is a fresh `@State` clock — the running session would vanish at the exact moment the
    /// handoff was meant to be banked into it.
    func routeToFocus() {
        let route = CadenceFocusHandoff.destination.compactRoute
        selection = CadenceFocusHandoff.destination.item
        selectedTabRaw = route.tab.rawValue
        compactPushedFeature[route.tab] = route.pushedDestination
        compactPushedList[route.tab] = nil
        let path = route.pushedDestination.map { NavigationPath([$0]) } ?? NavigationPath()
        if compactPaths[route.tab] != path {
            compactPaths[route.tab] = path
        }
    }

    /// Carry the selection from the shell that is going away into the one that is arriving.
    ///
    /// Only ever writes the *arriving* shell's store, and only when it disagrees. The compact
    /// stack is left alone when both shells already name the same feature, so narrowing while the
    /// sidebar is on a project lands on Lists without flattening a list detail you were already
    /// inside.
    func bridgeNavigation(to sizeClass: UserInterfaceSizeClass?) {
        if sizeClass == .regular {
            let showing = CadenceShellNavigationBridge.visibleDestination(
                tab: selectedTab,
                tasksSection: tasksSection,
                pushedDestination: compactPushedDestination
            )
            // [[T-18729]] / [[T-18730]]: a list is an answer too, not only a feature.
            let item: iOSSidebarItem
            switch CadenceShellListArrival.resolve(
                compactShows: showing,
                pushedList: compactPushedListRoute,
                selectedList: selectedList,
                carriedList: placeCarry.listToRestore(isRegularWidth: true)
            ) {
            case .keep: return
            case .feature(let destination): item = destination.item
            case .list(.area(let id)): item = .area(id)
            case .list(.project(let id)): item = .project(id)
            }
            if selection != item {
                selection = item
            }
        } else {
            // [[T-18729]]: a sidebar list narrows into the Lists page, which has no standing
            // selection of its own -- hand it the list so widening again can tell it was not left.
            if let selectedList {
                placeCarry.recordList(selectedList, isRegularWidth: true)
            }
            guard let destination = (selection ?? .today).featureDestination else { return }
            let showing = CadenceShellNavigationBridge.visibleDestination(
                tab: selectedTab,
                tasksSection: tasksSection,
                pushedDestination: compactPushedDestination
            )
            guard showing != destination else { return }
            apply(destination.compactRoute)
        }
    }

    /// Only the target tab's stack is touched. Pushing onto — or clearing — a tab the link did not
    /// name would quietly rearrange a screen the user is not looking at and will come back to.
    func apply(_ route: CadenceCompactRoute) {
        selectedTabRaw = route.tab.rawValue
        if let section = route.tasksSection {
            tasksSectionRaw = section.rawValue
        }
        compactPushedFeature[route.tab] = route.pushedDestination
        compactPushedList[route.tab] = nil
        compactPaths[route.tab] = route.pushedDestination.map { NavigationPath([$0]) } ?? NavigationPath()
    }
}
#endif
