import SwiftUI

/// **[[T-17173]] — the Mac's Cmd-keys on an iPad hardware keyboard, beyond Cmd+K and Cmd+N.**
///
/// A hardware keyboard is the same input on both platforms, so under [[T-8201]] a Mac key with an
/// iPad equivalent is bound here too. Each key is bound by the surface that owns the state it
/// changes, the way Cmd+K and Cmd+N are bound by `iOSRootView` ([[T-8766]], [[T-13281]]):
///
/// - Cmd+, (the Mac's Cadence > Settings…) by `iOSRootView`, which owns both shells' navigation.
/// - Cmd+O (View > Toggle Sidebar) by `iPadMacStyleRootShell`, which owns the fold and the drawer.
///   The compact shell has no sidebar to fold -- a tab bar on a narrow width -- so the key is bound
///   only where a sidebar is drawn.
/// - Cmd+\ (View > Toggle Timeline) by `iOSTodayView`'s two-pane layout, the one iPad surface that
///   shows a timeline beside a page: it flips that inspector pane between Notes and Timeline. The
///   iPad has no timeline overlay over other pages, so the key is bound nowhere else. The iPadOS
///   menu bar does not list these keys -- no `Commands` value is attached to the iPad scene
///   ([[T-18278]]).
/// - Cmd+Shift+[ / Cmd+Shift+] (the Mac list page's tab step, [[T-18913]]) by `iOSListDetailView`,
///   which owns the page's tab: they walk the same `ListDetailPage.allCases` strip, wrapping,
///   through `ListDetailPage.stepped(by:)`, the rule the Mac's `moveTab(by:)` calls. The Mac binds
///   them in a key monitor rather than a menu, so the titles are the overlay's own words.
///
/// The titles are the Mac items' own, so the Cmd-hold overlay lists what the Mac's menu does, and
/// [[T-18278]]'s `iOSMenuBarCommands` lists the same keys in the iPadOS menu bar.
/// Each key rides on the same zero-size, transparent button Cmd+K and Cmd+N use rather than
/// `.hidden()`, which can drop a button's shortcut. None of them is Return or Escape, so none
/// competes with a composer's own Cmd+Return / Escape layer ([[T-18083]]); and like Cmd+K and
/// Cmd+N they are reached through the responder chain, so a key typed in a text field that does
/// not bind it still arrives. The note editor's key table binds none of the three.
///
/// **Not platform-gated, unlike the rest of this folder** ([[T-18278]]): this table and
/// `iOSMenuBarCommand` are plain data, compiled on the Mac too so the macOS test target can compare
/// them with the Mac's menu data by value. Everything that draws or binds stays `#if os(iOS)`.
nonisolated enum iOSHardwareKeyCommand {
    /// Cmd+K and Cmd+N stay on `iOSRootView`'s own two buttons ([[T-8766]], [[T-13281]]); these
    /// name the keys those buttons bind so the menu bar can list them.
    static let searchTitle = "Search"
    static let searchKey: Character = "k"
    static let newTaskTitle = "New Task"
    static let newTaskKey: Character = "n"
    static let settingsTitle = "Settings"
    static let settingsKey: Character = ","
    static let toggleSidebarTitle = "Toggle Sidebar"
    static let toggleSidebarKey: Character = "o"
    static let toggleTimelineTitle = "Toggle Timeline"
    static let toggleTimelineKey: Character = "\\"
    static let previousListTabTitle = "Previous Tab"
    static let previousListTabKey: Character = "["
    static let nextListTabTitle = "Next Tab"
    static let nextListTabKey: Character = "]"
    /// The two list-tab keys carry Shift, as the Mac's do.
    static let listTabModifiers: EventModifiers = [.command, .shift]
}

/// **[[T-18278]] — every iPad hardware key, as one table the menu bar and the bindings both read.**
///
/// The iPadOS 26 menu bar lists a scene's `Commands`; until this the iPad scene attached none, so
/// the keys above were discoverable only from the Cmd-hold overlay. Each case is one key: its title
/// and key come from `iOSHardwareKeyCommand`, its `group` names where the Mac's menu puts it, and
/// its `focusedAction` names the one focused-scene slot its binder publishes its action into.
nonisolated enum iOSMenuBarCommand: Hashable, CaseIterable {
    case newTask
    case settings
    case search
    case toggleSidebar
    case toggleTimeline
    case previousListTab
    case nextListTab

    /// Where an item sits: the Mac's File ▸ New group, its app-menu Settings… slot, and its View
    /// menu (`macOSRootMenuCommands`). The list-tab keys have no Mac menu item -- the Mac binds them
    /// in a key monitor -- and go under View beside the other page-navigation keys.
    nonisolated enum Group: Hashable, CaseIterable {
        case file
        case appSettings
        case view
    }

    var title: String {
        switch self {
        case .newTask: iOSHardwareKeyCommand.newTaskTitle
        case .settings: iOSHardwareKeyCommand.settingsTitle
        case .search: iOSHardwareKeyCommand.searchTitle
        case .toggleSidebar: iOSHardwareKeyCommand.toggleSidebarTitle
        case .toggleTimeline: iOSHardwareKeyCommand.toggleTimelineTitle
        case .previousListTab: iOSHardwareKeyCommand.previousListTabTitle
        case .nextListTab: iOSHardwareKeyCommand.nextListTabTitle
        }
    }

    var key: Character {
        switch self {
        case .newTask: iOSHardwareKeyCommand.newTaskKey
        case .settings: iOSHardwareKeyCommand.settingsKey
        case .search: iOSHardwareKeyCommand.searchKey
        case .toggleSidebar: iOSHardwareKeyCommand.toggleSidebarKey
        case .toggleTimeline: iOSHardwareKeyCommand.toggleTimelineKey
        case .previousListTab: iOSHardwareKeyCommand.previousListTabKey
        case .nextListTab: iOSHardwareKeyCommand.nextListTabKey
        }
    }

    var modifiers: EventModifiers {
        switch self {
        case .previousListTab, .nextListTab: iOSHardwareKeyCommand.listTabModifiers
        case .newTask, .settings, .search, .toggleSidebar, .toggleTimeline: .command
        }
    }

    var group: Group {
        switch self {
        case .newTask: .file
        case .settings: .appSettings
        case .search, .toggleSidebar, .toggleTimeline, .previousListTab, .nextListTab: .view
        }
    }

    /// The commands a group lists, in declaration order.
    static func commands(in group: Group) -> [iOSMenuBarCommand] {
        allCases.filter { $0.group == group }
    }
}

/// Main-actor, unlike the table above: `FocusedValues`' entries are main-actor properties, and a
/// key path to one cannot be formed off it.
@MainActor
extension iOSMenuBarCommand {
    /// The focused-scene slot the key's binder publishes into and the menu item reads. One slot
    /// per case: two cases sharing one would make one item run the other's action.
    var focusedAction: WritableKeyPath<FocusedValues, iOSMenuBarAction?> {
        switch self {
        case .newTask: \.iOSMenuBarNewTask
        case .settings: \.iOSMenuBarSettings
        case .search: \.iOSMenuBarSearch
        case .toggleSidebar: \.iOSMenuBarToggleSidebar
        case .toggleTimeline: \.iOSMenuBarToggleTimeline
        case .previousListTab: \.iOSMenuBarPreviousListTab
        case .nextListTab: \.iOSMenuBarNextListTab
        }
    }
}

/// The action a key's binder runs, handed to the menu bar through `FocusedValues`. A `Commands`
/// value holds no handle on a view's state (the reason `CadenceMenuCommandRoute` exists on the
/// Mac), so the surface that owns the state publishes the very closure its key runs.
struct iOSMenuBarAction {
    let perform: () -> Void
}

extension FocusedValues {
    @Entry var iOSMenuBarNewTask: iOSMenuBarAction? = nil
    @Entry var iOSMenuBarSettings: iOSMenuBarAction? = nil
    @Entry var iOSMenuBarSearch: iOSMenuBarAction? = nil
    @Entry var iOSMenuBarToggleSidebar: iOSMenuBarAction? = nil
    @Entry var iOSMenuBarToggleTimeline: iOSMenuBarAction? = nil
    @Entry var iOSMenuBarPreviousListTab: iOSMenuBarAction? = nil
    @Entry var iOSMenuBarNextListTab: iOSMenuBarAction? = nil
}

#if os(iOS)
extension View {
    /// Binds `command`'s key to `action` through a zero-size, transparent button titled with the
    /// command's title, and publishes the SAME `action` to the iPadOS menu bar's item for it
    /// ([[T-18278]]), so the menu and the key cannot run two different things.
    func iOSCommandKey(_ command: iOSMenuBarCommand, action: @escaping () -> Void) -> some View {
        background {
            Button(command.title, action: action)
                .keyboardShortcut(KeyEquivalent(command.key), modifiers: command.modifiers)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .iOSMenuBarPublish(command, perform: action)
    }

    /// Publishes `action` as `command`'s menu-bar action without binding a key here -- for Cmd+K and
    /// Cmd+N, whose keys `iOSRootView`'s own buttons already bind.
    func iOSMenuBarPublish(_ command: iOSMenuBarCommand, perform action: @escaping () -> Void) -> some View {
        focusedSceneValue(command.focusedAction, iOSMenuBarAction(perform: action))
    }
}

/// **[[T-18278]] — the iPad scene's `Commands`: every `iOSMenuBarCommand`, in the menu bar.**
///
/// Placed where `macOSRootMenuCommands` places the Mac's items: New Task after File ▸ New, Settings
/// in the app menu's Settings slot, the rest before View's toolbar group. Unlike the Mac this
/// replaces no group but Settings -- the iPad scene keeps the system's New Window -- because the
/// hazard the Mac's `.newItem` replacement answers (an unclaimed Cmd+N reaching New Window) is
/// already answered here by `iOSRootView`'s Cmd+N button.
///
/// Each item runs the action its binder published, and is disabled while none is published (the
/// sidebar shell is not up, or Today is not two-pane). The key itself is ALSO still bound by the
/// binder's transparent button, which keeps the iPhone and the Cmd-hold overlay exactly as they
/// were; both carry the one published closure, so whichever UIKit picks for a key press, the same
/// action runs once. It is the Mac's own arrangement for Cmd+K/O/\: the root key monitor acts on
/// the key and the menu item names it ([[T-7203]]).
struct iOSMenuBarCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .newItem) {
            iOSMenuBarItems(group: .file)
        }
        CommandGroup(replacing: .appSettings) {
            iOSMenuBarItems(group: .appSettings)
        }
        CommandGroup(before: .toolbar) {
            iOSMenuBarItems(group: .view)
            Divider()
        }
    }
}

private struct iOSMenuBarItems: View {
    let group: iOSMenuBarCommand.Group

    var body: some View {
        ForEach(iOSMenuBarCommand.commands(in: group), id: \.self) { command in
            iOSMenuBarItem(command: command)
        }
    }
}

private struct iOSMenuBarItem: View {
    let command: iOSMenuBarCommand
    @FocusedValue private var action: iOSMenuBarAction?

    init(command: iOSMenuBarCommand) {
        self.command = command
        _action = FocusedValue(command.focusedAction)
    }

    var body: some View {
        Button(command.title) {
            action?.perform()
        }
        .keyboardShortcut(KeyEquivalent(command.key), modifiers: command.modifiers)
        .disabled(action == nil)
    }
}

extension iOSTodaySidePanel {
    /// Cmd+\ on the two-pane Today ([[T-17173]]): Timeline when Notes is up, Notes when Timeline is.
    var togglingTimeline: iOSTodaySidePanel {
        self == .timeline ? .notes : .timeline
    }
}
#endif
