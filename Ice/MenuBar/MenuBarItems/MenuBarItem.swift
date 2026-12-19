//
//  MenuBarItem.swift
//  Ice
//

import Cocoa

// MARK: - MenuBarItem

/// A representation of an item in the menu bar.
struct MenuBarItem: Hashable {
    private enum Source: Hashable {
        case window(WindowInfo)
        case application(MenuBarApplicationItem)
    }

    private let source: Source
    let info: MenuBarItemInfo
    let isOnScreen: Bool

    /// Only WindowServer items have an addressable window.
    var windowID: CGWindowID {
        switch source {
        case .window(let window): window.windowID
        case .application: kCGNullWindowID
        }
    }

    var applicationIndex: Int? {
        switch source {
        case .window: nil
        case .application(let item): item.index
        }
    }

    var frame: CGRect {
        switch source {
        case .window(let window): window.frame
        case .application(let item): item.frame
        }
    }

    var title: String? {
        switch source {
        case .window(let window): window.title
        case .application: info.title
        }
    }

    var ownerPID: pid_t {
        switch source {
        case .window(let window): window.ownerPID
        case .application(let item): item.pid
        }
    }

    var ownerName: String? {
        switch source {
        case .window(let window): window.ownerName
        case .application(let item): item.name
        }
    }

    var owningApplication: NSRunningApplication? {
        NSRunningApplication(processIdentifier: ownerPID)
    }

    var isMovable: Bool {
        !MenuBarItemInfo.immovableItems.contains(info) && (applicationIndex == nil || info.namespace != .ice)
    }

    var canBeHidden: Bool {
        !MenuBarItemInfo.nonHideableItems.contains(info)
    }

    init(applicationItem: MenuBarApplicationItem, isOnScreen: Bool) {
        let owner = applicationItem.bundleID
        let title = owner == Constants.bundleIdentifier ? ControlItem.Identifier.iceIcon.rawValue : "Item-\(applicationItem.index)"
        self.info = MenuBarItemInfo(namespace: .init(owner), title: title)
        self.source = .application(applicationItem)
        self.isOnScreen = isOnScreen
    }

    /// A concealed app has no pixels in MenuBarAgent's composited surface.
    @MainActor
    var applicationIcon: NSImage? {
        guard applicationIndex != nil else {
            return nil
        }
        let icon = owningApplication?.icon ?? NSImage(named: NSImage.applicationIconName)
        return NSImage(size: CGSize(width: 30, height: 24), flipped: false) { _ in
            icon?.draw(in: CGRect(x: 6, y: 3, width: 18, height: 18))
            return true
        }
    }

    /// A name associated with the item that is suited for display to
    /// the user.
    var displayName: String {
        var fallback: String { "Unknown" }
        guard let owningApplication else {
            return ownerName ?? title ?? fallback
        }
        var bestName: String {
            owningApplication.localizedName ??
            ownerName ??
            owningApplication.bundleIdentifier ??
            fallback
        }
        guard let title else {
            return bestName
        }
        // by default, use the application name, but handle a few special cases
        return switch MenuBarItemInfo.Namespace(owningApplication.bundleIdentifier) {
        case .controlCenter:
            switch title {
            case "AccessibilityShortcuts": "Accessibility Shortcuts"
            case "BentoBox": bestName // Control Center
            case "FocusModes": "Focus"
            case "KeyboardBrightness": "Keyboard Brightness"
            case "MusicRecognition": "Music Recognition"
            case "NowPlaying": "Now Playing"
            case "ScreenMirroring": "Screen Mirroring"
            case "StageManager": "Stage Manager"
            case "UserSwitcher": "Fast User Switching"
            case "WiFi": "Wi-Fi"
            default: title
            }
        case .systemUIServer:
            switch title {
            case "TimeMachine.TMMenuExtraHost"/*Sonoma*/, "TimeMachineMenuExtra.TMMenuExtraHost"/*Sequoia*/: "Time Machine"
            default: title
            }
        case MenuBarItemInfo.Namespace("com.apple.Passwords.MenuBarExtra"): "Passwords"
        default:
            bestName
        }
    }

    /// A Boolean value that indicates whether the item is currently
    /// in the menu bar.
    var isCurrentlyInMenuBar: Bool {
        if case .application = source {
            return isOnScreen
        }
        let list = Set(Bridging.getWindowList(option: .menuBarItems))
        return list.contains(windowID)
    }

    /// A string to use for logging purposes.
    var logString: String {
        String(describing: info)
    }

    /// Creates a menu bar item from the given window.
    ///
    /// This initializer does not perform any checks on the window to ensure that
    /// it is a valid menu bar item window. Only call this initializer if you are
    /// certain that the window is valid.
    private init(uncheckedItemWindow itemWindow: WindowInfo) {
        self.source = .window(itemWindow)
        self.isOnScreen = itemWindow.isOnScreen
        self.info = MenuBarItemInfo(uncheckedItemWindow: itemWindow)
    }

    /// Creates a menu bar item.
    ///
    /// The parameters passed into this initializer are verified during the menu
    /// bar item's creation. If `itemWindow` does not represent a menu bar item,
    /// the initializer will fail.
    ///
    /// - Parameter itemWindow: A window that contains information about the item.
    init?(itemWindow: WindowInfo) {
        guard itemWindow.isMenuBarItem else {
            return nil
        }
        self.init(uncheckedItemWindow: itemWindow)
    }

    /// Creates a menu bar item with the given window identifier.
    ///
    /// The parameters passed into this initializer are verified during the menu
    /// bar item's creation. If `windowID` does not represent a menu bar item,
    /// the initializer will fail.
    ///
    /// - Parameter windowID: An identifier for a window that contains information
    ///   about the item.
    init?(windowID: CGWindowID) {
        guard let window = WindowInfo(windowID: windowID) else {
            return nil
        }
        self.init(itemWindow: window)
    }
}

// MARK: MenuBarItem Getters
extension MenuBarItem {
    /// Returns an array of the current menu bar items in the menu bar on the given display.
    ///
    /// - Parameters:
    ///   - display: The display to retrieve the menu bar items on. Pass `nil` to return the
    ///     menu bar items across all displays.
    ///   - onScreenOnly: A Boolean value that indicates whether only the menu bar items that
    ///     are on screen should be returned.
    ///   - activeSpaceOnly: A Boolean value that indicates whether only the menu bar items
    ///     that are on the active space should be returned.
    static func getMenuBarItems(on display: CGDirectDisplayID? = nil, onScreenOnly: Bool, activeSpaceOnly: Bool) -> [MenuBarItem] {
        var option: Bridging.WindowListOption = [.menuBarItems]

        var boundsPredicate: (CGWindowID) -> Bool = { _ in true }

        if onScreenOnly {
            option.insert(.onScreen)
        }
        if activeSpaceOnly {
            option.insert(.activeSpace)
        }
        if let display {
            let displayBounds = CGDisplayBounds(display)
            boundsPredicate = { windowID in
                guard let windowFrame = Bridging.getWindowFrame(for: windowID) else {
                    return false
                }
                return displayBounds.intersects(windowFrame)
            }
        }

        let windows = Bridging.getWindowList(option: option).lazy
            .filter(boundsPredicate)
            .compactMap { WindowInfo(windowID: $0) }
        let applicationBundleIdentifiers = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return WindowInfo.menuBarItemWindows(from: Array(windows), applicationBundleIdentifiers: applicationBundleIdentifiers)
            .map { MenuBarItem(uncheckedItemWindow: $0) }
            .sortedByOrderInMenuBar()
    }
}

// MARK: MenuBarItemInfo Unchecked Item Window Initializer
private extension MenuBarItemInfo {
    /// Creates a simplified item from the given window.
    ///
    /// This initializer does not perform any checks on the window to ensure that
    /// it is a valid menu bar item window. Only call this initializer if you are
    /// certain that the window is valid.
    init(uncheckedItemWindow itemWindow: WindowInfo) {
        let bundleIdentifier = itemWindow.owningApplication?.bundleIdentifier
        if
            #available(macOS 26.0, *),
            let bundleIdentifier,
            bundleIdentifier == MenuBarItemInfo.Namespace.controlCenter.rawValue,
            let title = itemWindow.title,
            ControlItem.Identifier.allCases.map(\.rawValue).contains(title)
        {
            // macOS 26 reparents Ice's status items to Control Center.
            // Their titles remain stable, so restore the Ice namespace.
            self.namespace = .ice
        } else if
            #available(macOS 26.0, *),
            let bundleIdentifier,
            bundleIdentifier == MenuBarItemInfo.Namespace.controlCenter.rawValue,
            itemWindow.title == nil || itemWindow.title == "Item-0"
        {
            // macOS 26 reparents third-party status items to Control Center
            // and may omit their titles or replace them with the generic
            // "Item-0". Use a per-window cache identity so views and captured
            // images do not overwrite each other.
            self.namespace = Namespace("\(bundleIdentifier).window.\(itemWindow.windowID)")
        } else if let bundleIdentifier {
            self.namespace = Namespace(bundleIdentifier)
        } else {
            self.namespace = .null
        }
        if let title = itemWindow.title {
            self.title = title
        } else {
            self.title = ""
        }
    }
}
