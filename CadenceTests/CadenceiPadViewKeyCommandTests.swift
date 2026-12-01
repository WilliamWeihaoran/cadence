#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import Cadence

/// [[T-17173]]. **On an iPad hardware keyboard, Cmd+, opens Settings, Cmd+O toggles the sidebar and
/// Cmd+\ toggles the timeline, as they do on the Mac.** The iPad bound Cmd+K and Cmd+N alone
/// ([[T-8766]], [[T-13281]]). `Cadence/iOS/` is invisible to this macOS target and a hardware key
/// cannot be pressed from it, so the wiring is read from source, for the reason
/// `CadenceiPadSearchKeyCommandTests` gives. The keys and titles are compared with the Mac's own
/// menu data, so editing one platform's key cannot leave the other behind.
@Suite
struct CadenceiPadViewKeyCommandTests {
    private static func code(_ path: String) throws -> String {
        CadenceSourceScan.strippingComments(try CadenceSourceScan.sourceFile(path))
    }

    private static func literal(_ character: Character) -> String {
        "\"" + String(character).replacingOccurrences(of: "\\", with: "\\\\") + "\""
    }

    private static func iOSCode() throws -> [String: String] {
        let folder = CadenceSourceScan.repositoryRoot().appendingPathComponent("Cadence/iOS")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        var code: [String: String] = [:]
        for file in files {
            code[file.lastPathComponent] = try Self.code("Cadence/iOS/\(file.lastPathComponent)")
        }
        return code
    }

    @Test func theKeysAndTitlesAreTheMacItemsOwn() throws {
        let keys = try Self.code("Cadence/iOS/iOSHardwareKeyCommands.swift")
        #expect(keys.contains("static let settingsKey: Character = \(Self.literal(CadenceAppSettingsMenu.settingsShortcut))"))
        #expect(keys.contains("static let toggleSidebarTitle = \"\(CadenceViewMenu.toggleSidebar.title)\""))
        #expect(keys.contains("static let toggleSidebarKey: Character = \(Self.literal(CadenceViewMenu.toggleSidebar.shortcut))"))
        #expect(keys.contains("static let toggleTimelineTitle = \"\(CadenceViewMenu.toggleTimeline.title)\""))
        #expect(keys.contains("static let toggleTimelineKey: Character = \(Self.literal(CadenceViewMenu.toggleTimeline.shortcut))"))
        // "Settings…" on the Mac opens a window; on the iPad the key navigates to a page.
        #expect(keys.contains("static let settingsTitle = \"Settings\""))
    }

    /// The same zero-size, transparent button Cmd+K and Cmd+N ride on, never `.hidden()`.
    @Test func theHelperBindsThePlainCommandKeyOnATransparentButton() throws {
        let keys = try Self.code("Cadence/iOS/iOSHardwareKeyCommands.swift")
        let helper = try #require(CadenceSourceScan.functionBody(named: "iOSCommandKey", in: keys))
        #expect(helper.contains("Button(command.title, action: action)\n                .keyboardShortcut(KeyEquivalent(command.key), modifiers: command.modifiers)"))
        // [[T-18913]]: Shift is opt-in; only the two list-tab keys carry it.
        #expect(iOSMenuBarCommand.allCases.filter { $0.modifiers != .command } == [.previousListTab, .nextListTab])
        #expect(helper.contains(".opacity(0)"))
        #expect(helper.contains(".frame(width: 0, height: 0)"))
        #expect(!helper.contains(".hidden()"))
    }

    /// Each key is bound exactly once in the iOS sources, by the surface that owns its state.
    @Test func eachKeyIsBoundOnceByItsOwner() throws {
        let code = try Self.iOSCode()
        #expect(code.count > 50, "the iOS folder scan found almost nothing")
        let owners: [(String, String)] = [
            ("iOSCommandKey(.settings)", "iOSRootView.swift"),
            ("iOSCommandKey(.toggleSidebar)", "iOSRootSidebar.swift"),
            ("iOSCommandKey(.toggleTimeline)", "iOSTodayView.swift")
        ]
        for (call, owner) in owners {
            let perFile = code.compactMapValues { text -> Int? in
                let count = text.components(separatedBy: call).count - 1
                return count > 0 ? count : nil
            }
            #expect(perFile == [owner: 1], "\(call)")
        }
        // Nothing else in the iOS folder spends the three keys.
        for key in [CadenceAppSettingsMenu.settingsShortcut, CadenceViewMenu.toggleSidebar.shortcut, CadenceViewMenu.toggleTimeline.shortcut] {
            for (file, text) in code {
                #expect(!text.contains(".keyboardShortcut(\(Self.literal(key))"), "\(file) binds \(key)")
            }
        }
    }

    /// Cmd+, takes Settings' route on both shells, the way Cmd+K's `openSearch` takes Search's.
    @Test func commandCommaRoutesBothShellsToSettings() throws {
        let root = try Self.code("Cadence/iOS/iOSRootView.swift")
        let call = "iOSCommandKey(.settings)"
        let body = try #require(CadenceSourceScan.declarationBody(call, in: root))
        #expect(body.contains("selection = CadenceFeatureDestination.settings.item"))
        #expect(body.contains("apply(CadenceFeatureDestination.settings.compactRoute)"))
        #expect(CadenceFeatureDestination.settings.compactRoute.pushedDestination == .settings)
    }

    /// Cmd+O flips what is on screen: the docked fold, or the drawer below the docking width.
    @Test func commandOTogglesTheSidebarThatIsDrawn() throws {
        let shell = try Self.code("Cadence/iOS/iOSRootSidebar.swift")
        let root = try cadenceFunctionBody("struct iPadMacStyleRootShell<Content: View>: View", in: shell)
        let call = "iOSCommandKey(.toggleSidebar)"
        let body = try #require(CadenceSourceScan.declarationBody(call, in: root))
        #expect(body.contains("setSidebarVisible(!isSidebarVisible, isDrawerMode: isDrawerMode)"))
        #expect(root.contains("let isSidebarVisible = isDrawerMode ? isDrawerPresented : !isSidebarCollapsed"))
    }

    /// Cmd+\ is bound on the two-pane Today only, and flips its inspector pane.
    @Test func commandBackslashFlipsTodaysInspectorPaneInTheTwoPaneLayoutOnly() throws {
        let today = try Self.code("Cadence/iOS/iOSTodayView.swift")
        let call = "iOSCommandKey(.toggleTimeline)"
        let twoPane = try #require(CadenceSourceScan.functionBody(named: "twoPaneTodayLayout", in: today))
        #expect(twoPane.contains(call))
        let compact = try #require(CadenceSourceScan.functionBody(named: "compactTodayLayout", in: today))
        #expect(!compact.contains(call))
        let body = try #require(CadenceSourceScan.declarationBody(call, in: today))
        #expect(body.contains("sidePanelRaw = sidePanel.togglingTimeline.rawValue"))

        let keys = try Self.code("Cadence/iOS/iOSHardwareKeyCommands.swift")
        let toggle = try #require(CadenceSourceScan.declarationBody("var togglingTimeline: iOSTodaySidePanel", in: keys))
        #expect(toggle.contains("self == .timeline ? .notes : .timeline"))
    }

    /// [[T-18913]]. **Cmd+Shift+[ / ] step the iPad list page's tabs, as on the Mac's list page.**
    /// Bound once, by `iOSListDetailView`, on the helper's transparent button (so the Cmd-hold
    /// overlay lists them under their titles, as it lists Cmd+K and Cmd+O), and stepped through the
    /// strip's own `pageBinding` along `ListDetailPage.stepped(by:)`, the wrap the Mac's
    /// `moveTab(by:)` calls. The wrap's behaviour is pinned in `ListDetailPageTests`.
    @Test func commandShiftBracketsStepTheIPadListTabsThroughTheSharedWrap() throws {
        let keys = try Self.code("Cadence/iOS/iOSHardwareKeyCommands.swift")
        #expect(keys.contains("static let previousListTabKey: Character = \"[\""))
        #expect(keys.contains("static let nextListTabKey: Character = \"]\""))
        #expect(keys.contains("static let listTabModifiers: EventModifiers = [.command, .shift]"))

        let code = try Self.iOSCode()
        let calls: [(String, String)] = [
            (".previousListTab", "stepPage(by: -1)"),
            (".nextListTab", "stepPage(by: 1)")
        ]
        // Whitespace-free on both sides, so a reflowed argument list still matches.
        let compact = code.mapValues { $0.filter { !$0.isWhitespace } }
        for (call, step) in calls {
            let needle = (".iOSCommandKey(" + call + ") {" + step + "}").filter { !$0.isWhitespace }
            let perFile = compact.compactMapValues { text -> Int? in
                let count = text.components(separatedBy: needle).count - 1
                return count > 0 ? count : nil
            }
            #expect(perFile == ["iOSListDetailView.swift": 1], "\(needle)")
        }

        let detail = try Self.code("Cadence/iOS/iOSListDetailView.swift")
        let step = try #require(CadenceSourceScan.functionBody(named: "stepPage", in: detail))
        #expect(step.contains("pageBinding.wrappedValue = page.stepped(by: delta)"), "got: \(step)")

        let mac = try Self.code("Cadence/macOS/Views/ListDetailView.swift")
        let move = try #require(CadenceSourceScan.functionBody(named: "moveTab", in: mac))
        #expect(move.contains("pickTab(tab.stepped(by: delta))"), "the Mac steps by its own rule again. got: \(move)")
    }

    /// The note editor's text view is the one iOS responder with its own key table; it must leave
    /// the three plain Cmd-keys unbound so the shell's bindings are reached while typing.
    @Test func theNoteEditorLeavesTheThreeKeysUnbound() throws {
        let editor = try Self.code("Cadence/iOS/iOSMarkdownTextView.swift")
        #expect(editor.contains("command(\"k\", [.command, .shift],"), "non-vacuity: the key table moved")
        for key in [CadenceAppSettingsMenu.settingsShortcut, CadenceViewMenu.toggleSidebar.shortcut, CadenceViewMenu.toggleTimeline.shortcut] {
            #expect(!editor.contains("command(\(Self.literal(key)), [.command],"))
            #expect(!editor.contains("input: \(Self.literal(key)), modifierFlags: .command"))
        }
    }

    // MARK: - [[T-18278]] The iPadOS menu bar

    /// **The menu bar lists every iPad key, under the Mac item's own title, key and menu.** Read by
    /// value: `iOSMenuBarCommand` is plain data compiled on the Mac too.
    @Test func theMenuBarListsEveryKeyUnderTheMacItemsOwnTitleKeyAndMenu() {
        let all = iOSMenuBarCommand.allCases
        #expect(all.count == 7)
        // No two items spend one chord.
        let chords = Set(all.map { "\($0.key)|\($0.modifiers.rawValue)" })
        #expect(chords.count == all.count)

        #expect(iOSMenuBarCommand.newTask.title == CadenceNewItemMenu.newTask.title)
        #expect(iOSMenuBarCommand.newTask.key == CadenceNewItemMenu.newTaskShortcut)
        #expect(iOSMenuBarCommand.settings.key == CadenceAppSettingsMenu.settingsShortcut)
        let viewPairs: [(iOSMenuBarCommand, CadenceViewMenu.Item)] = [
            (.search, CadenceViewMenu.search),
            (.toggleSidebar, CadenceViewMenu.toggleSidebar),
            (.toggleTimeline, CadenceViewMenu.toggleTimeline)
        ]
        for (command, item) in viewPairs {
            #expect(command.title == item.title, "\(command)")
            #expect(command.key == item.shortcut, "\(command)")
            #expect(command.modifiers == .command, "\(command)")
        }
        #expect(iOSMenuBarCommand.previousListTab.key == "[")
        #expect(iOSMenuBarCommand.nextListTab.key == "]")

        // The Mac's menus: File ▸ New Task, the app menu's Settings, then View in the Mac's order.
        #expect(iOSMenuBarCommand.commands(in: .file) == [.newTask])
        #expect(iOSMenuBarCommand.commands(in: .appSettings) == [.settings])
        #expect(iOSMenuBarCommand.commands(in: .view) == [.search, .toggleSidebar, .toggleTimeline, .previousListTab, .nextListTab])
        #expect(Array(iOSMenuBarCommand.commands(in: .view).prefix(3)) == viewPairs.map(\.0))
        let listed = iOSMenuBarCommand.Group.allCases.flatMap { iOSMenuBarCommand.commands(in: $0) }
        #expect(listed.count == all.count)
        #expect(Set(listed) == Set(all))
    }

    /// **Each item reads its own focused slot**, so no item can run another key's action. Distinct
    /// by value, and each case names the slot spelled after it (a swap of two would stay distinct).
    @MainActor
    @Test func eachMenuBarItemReadsItsOwnFocusedSlot() throws {
        let all = iOSMenuBarCommand.allCases
        #expect(Set(all.map(\.focusedAction)).count == all.count)

        let keys = try Self.code("Cadence/iOS/iOSHardwareKeyCommands.swift")
        let slots = try #require(CadenceSourceScan.declarationBody(
            "var focusedAction: WritableKeyPath<FocusedValues, iOSMenuBarAction?>", in: keys
        ))
        let names = ["newTask", "settings", "search", "toggleSidebar", "toggleTimeline", "previousListTab", "nextListTab"]
        #expect(names.count == all.count)
        for name in names {
            let slot = "iOSMenuBar" + name.prefix(1).uppercased() + name.dropFirst()
            #expect(slots.contains("case .\(name): \\.\(slot)"), "\(name) reads another slot. got: \(slots)")
            #expect(keys.contains("@Entry var \(slot): iOSMenuBarAction? = nil"), "\(slot)")
        }
    }

    /// **The item runs the closure the key's binder runs -- no second implementation.** The helper
    /// publishes the very `action` its button binds; Cmd+K and Cmd+N publish the functions their
    /// own buttons call. Every command is published exactly once in the iOS sources.
    @Test func everyMenuBarItemRunsTheActionItsKeyAlreadyRuns() throws {
        let keys = try Self.code("Cadence/iOS/iOSHardwareKeyCommands.swift")
        let helper = try #require(CadenceSourceScan.functionBody(named: "iOSCommandKey", in: keys))
        #expect(helper.contains("Button(command.title, action: action)"))
        #expect(helper.contains(".iOSMenuBarPublish(command, perform: action)"))
        let publish = try #require(CadenceSourceScan.functionBody(named: "iOSMenuBarPublish", in: keys))
        #expect(publish.contains("focusedSceneValue(command.focusedAction, iOSMenuBarAction(perform: action))"))

        let root = try Self.code("Cadence/iOS/iOSRootView.swift")
        #expect(root.contains("Button(\"Search\", action: openSearch)"), "non-vacuity: Cmd+K's button moved")
        #expect(root.contains("Button(\"New Task\", action: openNewTask)"), "non-vacuity: Cmd+N's button moved")
        #expect(iOSHardwareKeyCommand.searchTitle == "Search" && iOSHardwareKeyCommand.searchKey == "k")
        #expect(root.contains(".keyboardShortcut(\"\(iOSHardwareKeyCommand.searchKey)\", modifiers: .command)"))
        #expect(iOSHardwareKeyCommand.newTaskTitle == "New Task" && iOSHardwareKeyCommand.newTaskKey == "n")
        #expect(root.contains(".keyboardShortcut(\"\(iOSHardwareKeyCommand.newTaskKey)\", modifiers: .command)"))

        let code = try Self.iOSCode()
        let publishers: [(iOSMenuBarCommand, String, String)] = [
            (.newTask, ".iOSMenuBarPublish(.newTask, perform: openNewTask)", "iOSRootView.swift"),
            (.search, ".iOSMenuBarPublish(.search, perform: openSearch)", "iOSRootView.swift"),
            (.settings, ".iOSCommandKey(.settings)", "iOSRootView.swift"),
            (.toggleSidebar, ".iOSCommandKey(.toggleSidebar)", "iOSRootSidebar.swift"),
            (.toggleTimeline, ".iOSCommandKey(.toggleTimeline)", "iOSTodayView.swift"),
            (.previousListTab, ".iOSCommandKey(.previousListTab)", "iOSListDetailView.swift"),
            (.nextListTab, ".iOSCommandKey(.nextListTab)", "iOSListDetailView.swift")
        ]
        #expect(Set(publishers.map(\.0)) == Set(iOSMenuBarCommand.allCases))
        for (command, call, owner) in publishers {
            let name = call.split(separator: "(")[1].split(separator: ",")[0].split(separator: ")")[0]
            // Every way a case can be published, so a second publisher of any form is caught too.
            let forms = [".iOSCommandKey(\(name))", ".iOSMenuBarPublish(\(name),"]
            let perFile = code.compactMapValues { text -> Int? in
                let count = forms.reduce(0) { $0 + text.components(separatedBy: $1).count - 1 }
                return count > 0 ? count : nil
            }
            #expect(perFile == [owner: 1], "\(command)")
            #expect(code[owner]?.contains(call) == true, "\(command)")
        }
    }

    /// **The iPad scene attaches the commands, and each item runs what its slot holds.**
    @Test func theIPadSceneAttachesTheMenuBarCommands() throws {
        let keys = try Self.code("Cadence/iOS/iOSHardwareKeyCommands.swift")
        let commands = try #require(CadenceSourceScan.declarationBody("struct iOSMenuBarCommands: Commands", in: keys))
        for group in ["file", "appSettings", "view"] {
            #expect(commands.components(separatedBy: "iOSMenuBarItems(group: .\(group))").count - 1 == 1, "\(group)")
        }
        #expect(commands.contains("CommandGroup(replacing: .appSettings)"))
        #expect(!commands.contains("CommandGroup(replacing: .newItem)"), "the iPad keeps the system's New Window")
        let items = try #require(CadenceSourceScan.declarationBody("private struct iOSMenuBarItems: View", in: keys))
        #expect(items.contains("ForEach(iOSMenuBarCommand.commands(in: group)"))
        let item = try #require(CadenceSourceScan.declarationBody("private struct iOSMenuBarItem: View", in: keys))
        #expect(item.contains("_action = FocusedValue(command.focusedAction)"))
        #expect(item.contains("action?.perform()"))
        #expect(item.contains(".keyboardShortcut(KeyEquivalent(command.key), modifiers: command.modifiers)"))
        #expect(item.contains(".disabled(action == nil)"))

        let app = CadenceSourceScan.strippingComments(try CadenceSourceScan.sourceFile("Cadence/CadenceApp.swift"))
        #expect(CadenceSourceScan.matchCount(#"\.commands \{ iOSMenuBarCommands\(\) \}"#, in: app) == 1)
        let mac = try #require(app.range(of: ".commands { macOSRootMenuCommands() }"))
        let tail = app[mac.upperBound...]
        let branch = try #require(tail.range(of: "#endif"))
        let iOSArm = String(tail[..<branch.lowerBound])
        #expect(iOSArm.contains("#else"))
        #expect(iOSArm.contains(".commands { iOSMenuBarCommands() }"), "the iPad commands are not in the scene's non-Mac arm")
    }
}
#endif
