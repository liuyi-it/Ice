//
//  ApplicationControllerTests.swift
//  Ice
//

import Cocoa
import Combine

// In-memory boundaries for the production controller. Neither the system
// menu bar nor the user's defaults and permission grants are touched.
enum Constants {
    static let bundleIdentifier = "ice"
}

enum Defaults {
    enum Key { case menuBarApplicationLayout }
    static var saved: Data?
    static func data(forKey key: Key) -> Data? { saved }
    static func set(_ data: Data, forKey key: Key) { saved = data }
}

struct Logger {
    let category: String
    func error(_ message: String) { }
}

extension Publisher {
    func mapToVoid() -> Publishers.Map<Self, Void> { map { _ in () } }
}

final class TestApplication: NSObject {
    let bundleIdentifier: String?
    init(_ id: String) { bundleIdentifier = id }
}

final class NSWorkspace: NSObject {
    static let shared = NSWorkspace()
    @objc dynamic var runningApplications = ["a", "b", "ice"].map(TestApplication.init)
}

struct NSScreen {
    static let screens = [Self()]
    let displayID = CGMainDisplayID()
}

final class MenuBarVisibility {
    enum Failure: Error { case unavailable, accessibilityRequired }
    static var lastAllowed: Set<String>?
    static var reject = false
    static var revokeDuringApply = false

    func release() { Self.lastAllowed = nil }

    func apply(allowed: Set<String>?) async throws {
        await Task.yield()
        if Self.reject && allowed != nil {
            throw Failure.unavailable
        }
        if Self.revokeDuringApply {
            MenuBarAccessibility.granted = false
        }
        Self.lastAllowed = allowed
    }
}

func AXIsProcessTrusted() -> Bool { MenuBarAccessibility.granted }

enum MenuBarAccessibility {
    static var granted = true
    static var snapshot = [MenuBarApplicationItem]()
    static var clicks = [Int]()

    static func read(applications: [TestApplication], previous: [MenuBarApplicationItem]) async -> [MenuBarApplicationItem] {
        snapshot
    }

    static func activate(_ item: MenuBarItem, button: CGMouseButton) async throws {
        if let index = item.applicationIndex {
            clicks.append(index)
        }
    }
}

final class MenuBarSection {
    enum Name: CaseIterable { case visible, hidden, alwaysHidden }
    enum State { case showItems, hideItems }
    let name: Name
    var controlItem: MenuBarSection { self }
    @Published var state = State.hideItems
    init(_ name: Name) { self.name = name }
}

struct MenuBarItemInfo: Hashable {
    struct Namespace: Hashable { let rawValue: String }
    let namespace: Namespace
    let index: Int
}

struct MenuBarItem {
    let applicationItem: MenuBarApplicationItem
    let isOnScreen: Bool
    var ownerPID: pid_t { applicationItem.pid }
    var applicationIndex: Int? { applicationItem.index }
    var isMovable: Bool { applicationItem.bundleID != Constants.bundleIdentifier }
    var info: MenuBarItemInfo {
        MenuBarItemInfo(namespace: .init(rawValue: applicationItem.bundleID), index: applicationItem.index)
    }
}

final class MenuBarItemManager {
    struct ItemCache {
        private var rows = [MenuBarSection.Name: [MenuBarItem]]()
        subscript(section: MenuBarSection.Name) -> [MenuBarItem] {
            get { rows[section] ?? [] }
            set { rows[section] = newValue }
        }
    }

    var cache = ItemCache()
    var failure: String?
    func setApplicationItems(_ cache: ItemCache, error: String?) {
        self.cache = cache
        failure = error
    }
}

final class AppState {
    var menuBarManager: AppState { self }
    var settingsManager: AppState { self }
    var generalSettingsManager: AppState { self }
    var advancedSettingsManager: AppState { self }
    var permissionsManager: AppState { self }
    var accessibilityPermission: AppState { self }
    let itemManager = MenuBarItemManager()
    let sections = MenuBarSection.Name.allCases.map(MenuBarSection.init)
    @Published var enableAlwaysHiddenSection = true
    @Published var hasPermission = true
    var showIceIcon = true
    var tempShowInterval = 60.0

    func section(withName name: MenuBarSection.Name) -> MenuBarSection? {
        sections.first { $0.name == name }
    }
}

@main
@MainActor
enum ApplicationControllerTests {
    static func check(_ result: Bool, _ label: String) {
        precondition(result, label)
        print("PASS: \(label)")
    }

    static func main() async throws {
        func item(_ id: String, _ pid: pid_t, _ index: Int) -> MenuBarApplicationItem {
            MenuBarApplicationItem(pid: pid, bundleID: id, name: nil, index: index, frame: CGRect(x: 40, y: 0, width: 20, height: 24))
        }
        let app = AppState()
        let manager = app.itemManager
        let controller = MenuBarApplicationController(appState: app)
        MenuBarAccessibility.snapshot = [item("a", 7, 0), item("a", 7, 1), item("b", 8, 0), item("ice", 9, 0)]
        controller.performSetup()
        await controller.refresh()
        check(manager.cache[.visible].count == 4 && Defaults.saved == nil, "first scan leaves all owners visible without writing preferences")
        let first = manager.cache[.visible][1]
        let other = manager.cache[.visible][2]
        try await controller.move(first, to: .hidden, before: nil)
        check(manager.cache[.hidden].count == 2 && MenuBarVisibility.lastAllowed == ["b", "ice"], "moving a single item hides its entire owner")

        let saved = Defaults.saved
        MenuBarVisibility.reject = true
        do {
            try await controller.move(other, to: .alwaysHidden, before: nil)
            preconditionFailure("A rejected request must fail the move")
        } catch MenuBarVisibility.Failure.unavailable {
            check(Defaults.saved == saved && manager.cache[.alwaysHidden].isEmpty, "failed move does not change saved or displayed groups")
        }
        await controller.refresh()
        check(manager.failure != nil && MenuBarVisibility.lastAllowed == nil, "failed background refresh releases any stale request")
        check(manager.cache[.hidden].count == 2, "failed refresh leaves items available to move back")
        MenuBarVisibility.reject = false

        try await controller.move(other, to: .alwaysHidden, before: nil)
        check(MenuBarVisibility.lastAllowed == ["ice"], "both groups collapse independently")
        app.section(withName: .hidden)?.state = .showItems
        await controller.refresh()
        check(MenuBarVisibility.lastAllowed == ["a", "ice"], "direct reveal leaves always-hidden collapsed")
        app.section(withName: .alwaysHidden)?.state = .showItems
        await controller.refresh()
        check(MenuBarVisibility.lastAllowed == nil, "expanding both groups releases the system request")
        app.section(withName: .hidden)?.state = .hideItems
        app.section(withName: .alwaysHidden)?.state = .hideItems
        app.enableAlwaysHiddenSection = false
        await controller.refresh()
        check(manager.cache[.hidden].map(\.ownerPID) == [8, 7, 7], "turning off always-hidden merges rows without losing assignments")
        try await controller.move(first, to: .hidden, before: "b")
        check(manager.cache[.hidden].map(\.ownerPID) == [7, 7, 8], "a group can move ahead of an always-hidden app in the combined row")
        try await controller.move(other, to: .hidden, before: "a")
        check(manager.cache[.hidden].map(\.ownerPID) == [8, 7, 7], "reordering a merged always-hidden app keeps both icons of its neighbour together")
        app.enableAlwaysHiddenSection = true
        await controller.refresh()
        check(manager.cache[.alwaysHidden].map(\.ownerPID) == [8], "turning on always-hidden restores its row")

        let persisted = Defaults.saved
        MenuBarVisibility.revokeDuringApply = true
        await controller.refresh()
        check(MenuBarVisibility.lastAllowed == nil && manager.cache[.hidden].isEmpty, "permission loss during activation clears access and releases the bar")
        check(Defaults.saved == persisted, "permission loss preserves persisted preferences")
        MenuBarVisibility.revokeDuringApply = false
        MenuBarAccessibility.granted = true
        await controller.refresh()
        check(manager.failure == nil && manager.cache[.hidden].count == 2, "restoring access rebuilds the cache and reapplies sections")
        controller.reveal(first, click: true, button: .right)
        for _ in 0..<100 where MenuBarAccessibility.clicks.isEmpty {
            try await Task.sleep(for: .milliseconds(2))
        }
        check(MenuBarAccessibility.clicks == [1] && MenuBarVisibility.lastAllowed == ["a", "ice"], "temporary reveal activates the selected index once")
        check(Defaults.saved == persisted, "temporary reveal never overwrites permanent assignments")
        try await controller.move(first, to: .visible, before: nil)
        try await controller.move(first, to: .hidden, before: nil)
        check(MenuBarVisibility.lastAllowed == ["ice"], "explicit drop supersedes a pending temporary reveal")
        NSWorkspace.shared.runningApplications = [TestApplication("ice")]
        MenuBarAccessibility.snapshot = []
        await controller.refresh()
        check(MenuBarVisibility.lastAllowed == nil && manager.cache[.hidden].isEmpty, "exiting all owners releases the bar without deleting their choices")
        NSWorkspace.shared.runningApplications.append(TestApplication("a"))
        MenuBarAccessibility.snapshot = [item("a", 17, 0)]
        await controller.refresh()
        check(manager.cache[.hidden].first?.ownerPID == 17 && MenuBarVisibility.lastAllowed == ["ice"], "relaunched owner inherits its saved section with a new PID")
    }
}
