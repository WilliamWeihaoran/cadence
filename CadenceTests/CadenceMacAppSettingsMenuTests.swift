// macOS only: the Cadence ▸ Settings… item and the root it routes to are macOS concerns.
#if os(macOS)
import Foundation
import Testing
@testable import Cadence

/// **[[T-7232]] — Cadence ▸ Settings… exists, carries Cmd+, , and opens the Settings page.**
///
/// The app has no `Settings` scene, so SwiftUI left the app menu without a Settings… item and
/// Cmd+, reached nothing. Settings is an in-app page, so the item routes through
/// `CadenceMenuCommandRoute` to the same command table Cmd+K's "Settings" row runs.
///
/// The item and the route are values and are driven directly; the wiring — a `Commands` value on
/// a `Scene`, and the root's `.onChange` — cannot be built from this target, so it is pinned as
/// source, the way `CadenceMacNewItemMenuTests` pins the New Task item.
@MainActor
struct CadenceMacAppSettingsMenuTests {

    // MARK: - The item

    @Test func settingsCarriesCommandCommaAndRunsThePalettesSettingsCommand() {
        #expect(CadenceAppSettingsMenu.settings.title == "Settings…")
        #expect(CadenceAppSettingsMenu.settings.commandShortcut == ",")
        #expect(CadenceAppSettingsMenu.command == .settings)
        // Cmd+, is not also claimed by File ▸ New.
        #expect(!CadenceNewItemMenu.items.contains { $0.commandShortcut == CadenceAppSettingsMenu.settingsShortcut })
    }

    // MARK: - The route

    /// Each send is a new request, so a second Cmd+, — after the user has left Settings — still
    /// changes the token the root observes.
    @Test func everySendIsAFreshRequestForTheCommand() throws {
        let route = CadenceMenuCommandRoute()
        #expect(route.request == nil)

        route.send(.settings)
        let first = try #require(route.request)
        #expect(first.command == .settings)

        route.send(.settings)
        let second = try #require(route.request)
        #expect(second.command == .settings)
        #expect(second.token != first.token)
    }

    /// The routed request opens the Settings page exactly once, and dismisses Cmd+K so the palette
    /// does not stand over the page it opened.
    @Test func aRoutedSettingsRequestSelectsTheSettingsPageAndDismissesSearch() throws {
        let route = CadenceMenuCommandRoute()
        route.send(CadenceAppSettingsMenu.command)
        let request = try #require(route.request)

        var selections: [SidebarItem] = []
        var dismissals = 0
        var creations = 0
        RootCommandActionSupport.handleMenuCommand(
            request.command,
            hasModal: false,
            isQuickTaskPanelVisible: false,
            clearAppEditingFocus: {},
            presentTaskCreation: { creations += 1 },
            setSelection: { selections.append($0) },
            dismissSearch: { dismissals += 1 }
        )

        #expect(selections == [.settings])
        #expect(dismissals == 1)
        #expect(creations == 0)
    }

    // MARK: - That it is installed

    @Test func theMenuReplacesTheAppSettingsGroupOnceAndBindsCommandComma() throws {
        let menu = try CadenceSourceScan.strippedSourceReader()("Cadence/macOS/Views/macOSRootMenuCommands.swift")
        #expect(menu.contains("struct macOSRootMenuCommands: Commands"), "non-vacuity: the scan read the menu")
        let group = try #require(CadenceSourceScan.declarationBody("CommandGroup(replacing: .appSettings)", in: menu))
        #expect(group.contains("CadenceMenuCommandRoute.shared.send(CadenceAppSettingsMenu.command)"))
        #expect(group.contains("KeyEquivalent(CadenceAppSettingsMenu.settingsShortcut), modifiers: .command"))
        #expect(CadenceSourceScan.matchCount(#"\.keyboardShortcut\("#, in: group) == 1)

        // Once PER PLATFORM: the iPad scene's `iOSMenuBarCommands` ([[T-18278]]) replaces the same
        // group behind `#if os(iOS)`, so the census counts `Cadence/iOS/` apart from the rest
        // ([[T-20220]]). A second replacement on either side still fails.
        var macReplacements = 0
        var iOSReplacements = 0
        for path in try CadenceSourceScan.swiftFiles(under: "Cadence") {
            let source = try CadenceSourceScan.strippedSourceReader()(path)
            let count = CadenceSourceScan.matchCount(#"CommandGroup\(replacing: \.appSettings\)"#, in: source)
            if path.hasPrefix("Cadence/iOS/") { iOSReplacements += count } else { macReplacements += count }
        }
        #expect(macReplacements == 1)
        #expect(iOSReplacements == 1)
    }

    /// The root is the one observer of the route, and hands it to the menu-command arm.
    @Test func theRootObservesTheRouteAndRunsTheMenuCommand() throws {
        let root = try CadenceSourceScan.strippedSourceReader()("Cadence/macOS/macOSRootView.swift")
        #expect(root.contains("struct macOSRootView: View"), "non-vacuity: the scan read the root")
        #expect(CadenceSourceScan.matchCount(#"\.onChange\(of: menuCommandRoute\.request\?\.token\)"#, in: root) == 1)
        let arm = try #require(CadenceSourceScan.declarationBody(".onChange(of: menuCommandRoute.request?.token)", in: root))
        #expect(arm.contains("RootCommandHandler.handleMenuCommand("))
        #expect(arm.contains("context: makeSearchSelectionContext()"))
        // [[T-17170]]: the arm hands the handler both modals, so neither menu item runs behind one.
        #expect(arm.contains("hasModal: deleteConfirmationManager.request != nil || hoveredTaskDatePickerManager.request != nil"))
    }

    /// **[[T-17170]] — a menu command stands down behind the delete confirmation or the date
    /// picker.** The monitor hands Cmd+N and Cmd+, on to the menu there (`.passToOverlay`), so
    /// without this New Task opened beneath the confirmation and Settings swapped the page behind
    /// it, and the next Return confirmed a delete the user could no longer see. Every command the
    /// menu can send, so a third item routed this way is covered as it lands.
    @Test func noMenuCommandRunsBehindAModal() {
        for command in [CadenceNewItemMenu.newTaskCommand, CadenceAppSettingsMenu.command] {
            var selections: [SidebarItem] = []
            var dismissals = 0
            var creations = 0
            var focusClears = 0
            RootCommandActionSupport.handleMenuCommand(
                command,
                hasModal: true,
                isQuickTaskPanelVisible: false,
                clearAppEditingFocus: { focusClears += 1 },
                presentTaskCreation: { creations += 1 },
                setSelection: { selections.append($0) },
                dismissSearch: { dismissals += 1 }
            )
            #expect(selections.isEmpty, "\(command)")
            #expect(creations == 0, "\(command)")
            #expect(dismissals == 0, "\(command)")
            #expect(focusClears == 0, "\(command)")
        }
    }

    /// **[[T-18440]] — nor over the global quick-task panel.** The root monitor hands every
    /// Cmd-key on while the ⌃Space panel is up, so Cmd+N put the panel away and fronted the main
    /// window with a second, blank New Task panel, and Cmd+, swapped the page behind it. Both
    /// commands, as above; with the panel down the same call runs (the non-vacuity half).
    @Test func noMenuCommandRunsOverTheQuickTaskPanel() {
        for command in [CadenceNewItemMenu.newTaskCommand, CadenceAppSettingsMenu.command] {
            var selections: [SidebarItem] = []
            var dismissals = 0
            var creations = 0
            var focusClears = 0
            RootCommandActionSupport.handleMenuCommand(
                command,
                hasModal: false,
                isQuickTaskPanelVisible: true,
                clearAppEditingFocus: { focusClears += 1 },
                presentTaskCreation: { creations += 1 },
                setSelection: { selections.append($0) },
                dismissSearch: { dismissals += 1 }
            )
            #expect(selections.isEmpty, "\(command)")
            #expect(creations == 0, "\(command)")
            #expect(dismissals == 0, "\(command)")
            #expect(focusClears == 0, "\(command)")

            RootCommandActionSupport.handleMenuCommand(
                command,
                hasModal: false,
                isQuickTaskPanelVisible: false,
                clearAppEditingFocus: { focusClears += 1 },
                presentTaskCreation: { creations += 1 },
                setSelection: { selections.append($0) },
                dismissSearch: { dismissals += 1 }
            )
            #expect(dismissals == 1, "non-vacuity: \(command) runs with the panel down")
        }
    }

    /// [[T-18440]]: the root's arm leaves the panel to the handler's default, the singleton, so
    /// the gate reads the live panel rather than a constant someone passed.
    @Test func theRootArmReadsTheLiveQuickTaskPanel() throws {
        let support = try CadenceSourceScan.strippedSourceReader()("Cadence/macOS/Views/macOSRootCommandSupport.swift")
        #expect(support.contains("enum RootCommandHandler"), "non-vacuity: the scan read the handler")
        #expect(CadenceSourceScan.matchCount(
            #"static func handleMenuCommand\([^)]*isQuickTaskPanelVisible: Bool = QuickTaskPanelController\.shared\.isVisible"#,
            in: support
        ) == 1)
        let root = try CadenceSourceScan.strippedSourceReader()("Cadence/macOS/macOSRootView.swift")
        let arm = try #require(CadenceSourceScan.declarationBody(".onChange(of: menuCommandRoute.request?.token)", in: root))
        #expect(!arm.contains("isQuickTaskPanelVisible:"))
    }

    /// **No double fire.** The root key monitor sees Cmd+, before the menu does; it has no arm for
    /// keyCode 43, so the key reaches the menu item once and only there.
    @Test func theRootMonitorHasNoArmForCommandComma() throws {
        let source = try CadenceSourceScan.strippedSourceReader()("Cadence/macOS/Views/macOSRootCommandEventSupport.swift")
        let handler = try #require(CadenceSourceScan.declarationBody("static func handleCommandKeyEvent", in: source))
        #expect(handler.contains("case 40:"), "non-vacuity: the scan read the whole shortcut table")
        #expect(CadenceSourceScan.matchCount(#"case[^:\n]*\b43\b"#, in: handler) == 0)
        #expect(!RootCommandTextEditingGate.hoverScopedKeyCodes.contains(43))
    }
}
#endif
