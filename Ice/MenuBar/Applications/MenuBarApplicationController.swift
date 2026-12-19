//
//  MenuBarApplicationController.swift
//  Ice
//

import Cocoa
import Combine

/// Coordinates macOS 27's application-wide visibility with Ice's item-based UI.
@MainActor
final class MenuBarApplicationController {
    private weak var appState: AppState?
    private var layout = MenuBarApplicationLayout()
    private let visibility = MenuBarVisibility()
    private let transitions = AsyncSerialQueue()
    private var cancellables = Set<AnyCancellable>()
    private var scan: Task<Void, Never>?
    private var lastConcealed = Set<String>()
    private var reflowTask: Task<Void, Never>?
    private var items = [MenuBarApplicationItem]()
    private var temporaryBundleID: String?
    private var rehideTask: Task<Void, Never>?

    init(appState: AppState) {
        self.appState = appState
    }

    private var alwaysHiddenEnabled: Bool {
        appState?.settingsManager.advancedSettingsManager.enableAlwaysHiddenSection == true
    }

    func performSetup() {
        guard let appState else {
            return
        }
        if let data = Defaults.data(forKey: .menuBarApplicationLayout) {
            do {
                layout = try JSONDecoder().decode(MenuBarApplicationLayout.self, from: data)
            } catch {
                Logger.applicationBar.error("Cannot read application layout: \(error)")
            }
        }
        let settings = appState.settingsManager.advancedSettingsManager
        Publishers.MergeMany(appState.menuBarManager.sections.map { $0.controlItem.$state.removeDuplicates().mapToVoid() })
            .merge(with: settings.$enableAlwaysHiddenSection.removeDuplicates().mapToVoid())
            .merge(with: appState.permissionsManager.accessibilityPermission.$hasPermission.removeDuplicates().mapToVoid())
            .debounce(for: .milliseconds(20), scheduler: DispatchQueue.main)
            .sink { [weak self] in
                self?.refreshVisibility()
            }
            .store(in: &cancellables)

        NSWorkspace.shared.publisher(for: \.runningApplications)
            .dropFirst()
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshVisibility()
            }
            .store(in: &cancellables)
    }

    /// The 5-second poll also discovers items created after an app has launched.
    func refresh() async {
        if let scan {
            await scan.value
            return
        }
        let task = Task {
            defer { scan = nil }
            if AXIsProcessTrusted() {
                items = await MenuBarAccessibility.read(applications: NSWorkspace.shared.runningApplications, previous: items)
            }
            await updateVisibility()
        }
        scan = task
        await task.value
    }

    private func refreshVisibility() {
        Task { [weak self] in
            await self?.updateVisibility()
        }
    }

    private func updateVisibility() async {
        do {
            try await transitions.run {
                do {
                    try await self.apply(self.layout)
                } catch is CancellationError {
                    return
                } catch {
                    // A failed refresh must not leave a stale allow-list in
                    // effect, or remove the user's route back to the visible row.
                    self.visibility.release()
                    self.lastConcealed = []
                    if !AXIsProcessTrusted() {
                        self.items.removeAll()
                    }
                    self.publish(concealed: [], using: self.layout, error: error.localizedDescription)
                    throw error
                }
            }
        } catch is CancellationError {
            return
        } catch {
            Logger.applicationBar.error("Could not update menu bar visibility: \(error)")
        }
    }

    func move(_ item: MenuBarItem, to section: MenuBarSection.Name, before next: String?) async throws {
        let bundleID = item.info.namespace.rawValue
        try await transitions.run {
            guard
                item.isMovable, item.applicationIndex != nil,
                self.items.contains(where: { $0.pid == item.ownerPID && $0.bundleID == bundleID }),
                section != .alwaysHidden || self.alwaysHiddenEnabled
            else {
                throw MenuBarVisibility.Failure.unavailable
            }
            if self.temporaryBundleID == bundleID {
                self.rehideTask?.cancel()
                self.temporaryBundleID = nil
            }
            var proposed = self.layout
            proposed.move(bundleID, to: section, before: next, alwaysHiddenEnabled: self.alwaysHiddenEnabled)
            let data = try JSONEncoder().encode(proposed)
            try await self.apply(proposed)
            self.layout = proposed
            Defaults.set(data, forKey: .menuBarApplicationLayout)
        }
    }

    func reveal(_ item: MenuBarItem, click: Bool, button: CGMouseButton) {
        rehideTask?.cancel()
        rehideTask = Task { [weak self] in
            guard let self, let appState else {
                return
            }
            do {
                try await transitions.run {
                    let id = item.info.namespace.rawValue
                    let needsReveal = self.layout.section(for: id, alwaysHiddenEnabled: self.alwaysHiddenEnabled) != .visible
                    self.temporaryBundleID = needsReveal ? id : nil
                    try await self.apply(self.layout)
                    if click {
                        try await MenuBarAccessibility.activate(item, button: button)
                    }
                }
                guard temporaryBundleID != nil else {
                    return
                }
                let interval = appState.settingsManager.advancedSettingsManager.tempShowInterval
                try await Task.sleep(for: .seconds(interval))
            } catch is CancellationError {
                return
            } catch {
                Logger.applicationBar.error("Cannot reveal menu bar application: \(error)")
                NSSound.beep()
            }
            guard !Task.isCancelled else {
                return
            }
            temporaryBundleID = nil
            await updateVisibility()
        }
    }

    private func apply(_ proposed: MenuBarApplicationLayout) async throws {
        guard let manager = appState?.menuBarManager else {
            throw MenuBarVisibility.Failure.unavailable
        }
        guard AXIsProcessTrusted() else {
            visibility.release()
            throw MenuBarVisibility.Failure.accessibilityRequired
        }
        let hidden = proposed.concealed(
            alwaysHiddenEnabled: alwaysHiddenEnabled,
            showHidden: manager.section(withName: .hidden)?.controlItem.state == .showItems,
            showAlwaysHidden: manager.section(withName: .alwaysHidden)?.controlItem.state == .showItems
        )
        let request = MenuBarApplicationVisibility(
            running: Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)),
            hidden: hidden,
            temporary: temporaryBundleID,
            ice: Constants.bundleIdentifier
        )
        try await visibility.apply(allowed: request.allowed)
        guard AXIsProcessTrusted() else {
            visibility.release()
            throw MenuBarVisibility.Failure.accessibilityRequired
        }
        publish(concealed: request.concealed, using: proposed)
        if lastConcealed != request.concealed {
            lastConcealed = request.concealed
            // The assertion reply precedes the reflow of neighbouring status items.
            reflowTask?.cancel()
            reflowTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else {
                    return
                }
                await self?.refresh()
            }
        }
    }

    private func publish(concealed: Set<String>, using current: MenuBarApplicationLayout, error: String? = nil) {
        guard let appState else {
            return
        }
        var cache = MenuBarItemManager.ItemCache()
        let displays = NSScreen.screens.map { CGDisplayBounds($0.displayID) }
        var seen = Set<MenuBarItemInfo>()
        for item in items {
            if item.bundleID == Constants.bundleIdentifier && !appState.settingsManager.generalSettingsManager.showIceIcon {
                continue
            }
            let center = CGPoint(x: item.frame.midX, y: item.frame.midY)
            let visible = !item.frame.isEmpty && !concealed.contains(item.bundleID) && displays.contains { $0.contains(center) }
            let entry = MenuBarItem(applicationItem: item, isOnScreen: visible)
            guard seen.insert(entry.info).inserted else {
                continue
            }
            let section = current.section(for: item.bundleID, alwaysHiddenEnabled: alwaysHiddenEnabled)
            cache[section].append(entry)
        }
        for section in MenuBarSection.Name.allCases where section != .visible {
            let order = current.order(for: section, alwaysHiddenEnabled: alwaysHiddenEnabled)
            cache[section].sort {
                (order.firstIndex(of: $0.info.namespace.rawValue) ?? order.endIndex) <
                    (order.firstIndex(of: $1.info.namespace.rawValue) ?? order.endIndex)
            }
        }
        appState.itemManager.setApplicationItems(cache, error: error)
    }
}

private extension Logger {
    static let applicationBar = Logger(category: "MenuBarApplicationController")
}
