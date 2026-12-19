//
//  ControlItemTests.swift
//  Ice
//

import Cocoa
import Combine

// Simulate only AppKit's status-item/window boundary. No real status item,
// system input or persistent settings are created by these checks.
enum MenuBarPlatform {
    static var usesApplicationLayout = false
}

final class TestConstraint: NSObject {
    @objc dynamic var isActive = true
    weak var secondItem: AnyObject?

    func echo(_ value: Bool) {
        isActive = value
    }
}

final class TestContentView {
    let constraint = TestConstraint()
    func constraintsAffectingLayout(for orientation: NSLayoutConstraint.Orientation) -> [TestConstraint] {
        [constraint]
    }
}

final class TestWindow: NSObject {
    let windowNumber = 1
    @objc dynamic var frame = CGRect(x: 0, y: 0, width: 30, height: 33)
    var screen: NSScreen? { nil }
    let contentView: TestContentView? = TestContentView()
    var sizes = [CGSize]()

    func setContentSize(_ size: CGSize) {
        sizes.append(size)
        frame.size = size
    }
}

final class TestButton: NSObject {
    @objc dynamic var window: TestWindow? = TestWindow()
    let superview = NSObject()
    weak var target: AnyObject?
    var action: Selector?
    let cell: NSCell? = NSCell()
    var image: NSImage?
    var isHighlighted = false

    override init() {
        super.init()
        window?.contentView?.constraint.secondItem = superview
    }

    func sendAction(on mask: NSEvent.EventTypeMask) { }
}

final class TestStatusItem: NSObject {
    static let variableLength: CGFloat = -1
    @objc dynamic var button: TestButton? = TestButton()
    @objc dynamic var isVisible = true
    var autosaveName = ""
    var lengths = [CGFloat]()
    var length: CGFloat = 0 {
        didSet { lengths.append(length) }
    }
}

final class TestStatusBar {
    static let system = TestStatusBar()
    var item = TestStatusItem()
    func statusItem(withLength length: CGFloat) -> TestStatusItem {
        item = TestStatusItem()
        item.length = length
        return item
    }
    func removeStatusItem(_ item: TestStatusItem) { }
}

enum Predicates {
    static func controlItemConstraint(button: TestButton) -> (TestConstraint) -> Bool {
        { $0.secondItem === button.superview }
    }
}

enum StatusItemDefaults {
    struct Key<Value> { }
    static subscript<Value>(key: Key<Value>, name: String) -> Value? {
        get { nil }
        set { _ = newValue }
    }
}

extension StatusItemDefaults.Key where Value == CGFloat {
    static var preferredPosition: Self { Self() }
}

struct ControlItemImageSet: Equatable {
    enum Name { case custom, builtin }
    var name = Name.builtin
    var hidden: ControlItemImage { ControlItemImage() }
    var visible: ControlItemImage { ControlItemImage() }
}

struct ControlItemImage {
    enum Name { case chevronLarge, chevronSmall }
    static func builtin(_ name: Name) -> Self { Self() }
    func nsImage(for appState: AppState) -> NSImage? { nil }
}

extension NSImage {
    func resized(to size: CGSize) -> NSImage { self }
}

final class GeneralSettingsManager {
    @Published var showIceIcon = true
    @Published var iceIcon = ControlItemImageSet()
    @Published var customIceIconIsTemplate = false
    @Published var useIceBar = false
}

final class AdvancedSettingsManager {
    @Published var showSectionDividers = false
    @Published var enableAlwaysHiddenSection = true
}

final class Hotkey {
    func enable() { }
    func disable() { }
}

final class HotkeySettingsManager {
    enum Action { case toggleHiddenSection, toggleAlwaysHiddenSection }
    func hotkey(withAction action: Action) -> Hotkey? { nil }
}

final class SettingsManager {
    let generalSettingsManager = GeneralSettingsManager()
    let advancedSettingsManager = AdvancedSettingsManager()
    let hotkeySettingsManager = HotkeySettingsManager()
}

@MainActor
final class MenuBarSection {
    enum Name { case visible, hidden, alwaysHidden }
    let name: Name
    let controlItem: ControlItem
    init(name: Name, controlItem: ControlItem) {
        self.name = name
        self.controlItem = controlItem
    }
}

@MainActor
final class MenuBarManager {
    var sections = [MenuBarSection]()
}

@MainActor
final class AppState {
    let settingsManager = SettingsManager()
    let menuBarManager = MenuBarManager()
}

@main
private enum ControlItemTests {
    static var failures = 0

    static func check(_ condition: Bool, _ name: String) {
        print("\(condition ? "PASS" : "FAIL"): \(name)")
        if !condition { failures += 1 }
    }

    @MainActor
    static func settle() async {
        try? await Task.sleep(for: .milliseconds(40))
    }

    @MainActor
    static func main() async {
        for name in [MenuBarSection.Name.hidden, .alwaysHidden] {
            let appState = AppState()
            let identifier: ControlItem.Identifier = name == .hidden ? .hidden : .alwaysHidden
            let control = ControlItem(identifier: identifier, appState: appState)
            appState.menuBarManager.sections = [MenuBarSection(name: name, controlItem: control)]
            let item = TestStatusBar.system.item
            await settle()
            check(item.length == ControlItem.Lengths.expanded, "\(name): deferred setup expands divider")

            item.lengths.removeAll()
            for _ in 0..<100 { control.state = .hideItems }
            check(item.lengths.isEmpty, "\(name): unchanged hiding state does not write metrics")

            item.lengths.removeAll()
            control.state = .showItems
            check(item.lengths == [0], "\(name): showing without dividers applies only final length")
            check(!control.isVisible, "\(name): divider remains visually hidden")

            item.lengths.removeAll()
            item.button?.window?.sizes.removeAll()
            for _ in 0..<100 {
                control.state = .showItems
                control.isVisible = false
            }
            check(item.lengths.isEmpty && item.button?.window?.sizes.isEmpty == true, "\(name): unchanged collapsed divider does not resize its window")

            item.lengths.removeAll()
            control.state = .hideItems
            check(item.lengths == [ControlItem.Lengths.expanded], "\(name): hiding skips obsolete standard length")

            control.state = .showItems
            item.lengths.removeAll()
            item.button?.window?.contentView?.constraint.echo(true)
            check(!control.isVisible && item.lengths.isEmpty, "\(name): AppKit constraint feedback cannot rewrite user state")

            control.isVisible = true
            check(item.length == ControlItem.Lengths.standard, "\(name): command drag can reveal divider")
            item.lengths.removeAll()
            for _ in 0..<100 { control.isVisible = true }
            check(item.lengths.isEmpty, "\(name): repeated drag visibility does not write metrics")

            appState.settingsManager.advancedSettingsManager.showSectionDividers = true
            await settle()
            control.state = .hideItems
            item.lengths.removeAll()
            control.state = .showItems
            check(item.lengths == [ControlItem.Lengths.standard], "\(name): visible divider applies standard length once")
        }

        let appState = AppState()
        let control = ControlItem(identifier: .iceIcon, appState: appState)
        appState.menuBarManager.sections = [MenuBarSection(name: .visible, controlItem: control)]
        let item = TestStatusBar.system.item
        await settle()
        check(item.length == ControlItem.Lengths.standard && control.isVisible, "Ice icon initializes at standard length")
        item.lengths.removeAll()
        for _ in 0..<100 {
            control.state = .showItems
            control.state = .hideItems
        }
        check(item.lengths.isEmpty && control.isVisible, "Ice icon state changes preserve standard metrics")
        MenuBarPlatform.usesApplicationLayout = true
        let hidden = ControlItem(identifier: .hidden, appState: appState)
        let always = ControlItem(identifier: .alwaysHidden, appState: appState)
        check(hidden.window == nil && always.window == nil, "hosted sections have no physical divider")
        check(hidden.isAddedToMenuBar && always.isAddedToMenuBar, "logical sections remain available")
        appState.settingsManager.advancedSettingsManager.enableAlwaysHiddenSection = false
        check(!always.isAddedToMenuBar && hidden.isAddedToMenuBar, "always-hidden follows the setting independently")
        exit(failures == 0 ? EXIT_SUCCESS : EXIT_FAILURE)
    }
}
