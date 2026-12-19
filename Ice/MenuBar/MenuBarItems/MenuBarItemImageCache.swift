//
//  MenuBarItemImageCache.swift
//  Ice
//

import Cocoa
import Combine
import ScreenCaptureKit

/// Sendable screen values needed by the background image capture work.
private struct MenuBarImageCaptureContext: Sendable {
    let displayID: CGDirectDisplayID
    let displayBounds: CGRect
    let backingScaleFactor: CGFloat
    let defaultItemThickness: CGFloat

    @MainActor
    static func main() -> Self? {
        guard let screen = NSScreen.main else {
            return nil
        }
        let backingScaleFactor = screen.backingScaleFactor
        return Self(
            displayID: screen.displayID,
            displayBounds: CGDisplayBounds(screen.displayID),
            backingScaleFactor: backingScaleFactor,
            defaultItemThickness: NSStatusBar.system.thickness * backingScaleFactor
        )
    }
}

/// Cache for menu bar item images.
final class MenuBarItemImageCache: ObservableObject {
    /// The cached item images.
    @Published private(set) var images = [MenuBarItemInfo: CGImage]()

    /// The screen of the cached item images.
    private(set) var screen: NSScreen?

    /// The height of the menu bar of the cached item images.
    private(set) var menuBarHeight: CGFloat?

    /// The shared app state.
    private weak var appState: AppState?

    /// Storage for internal observers.
    private var cancellables = Set<AnyCancellable>()

    @MainActor private var updateTask: Task<Void, Never>?
    @MainActor private var pendingSections = Set<MenuBarSection.Name>()

    /// Creates a cache with the given app state.
    init(appState: AppState) {
        self.appState = appState
    }

    /// Sets up the cache.
    @MainActor
    func performSetup() {
        configureCancellables()
    }

    /// Configures the internal observers for the cache.
    @MainActor
    private func configureCancellables() {
        var c = Set<AnyCancellable>()

        if let appState {
            if MenuBarPlatform.usesApplicationLayout {
                appState.permissionsManager.screenRecordingPermission.$hasPermission
                    .removeDuplicates()
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] granted in
                        _ = ScreenCapture.cachedCheckPermissions(reset: true)
                        if !granted {
                            self?.images.removeAll()
                        }
                    }
                    .store(in: &c)
            }

            Publishers.Merge3(
                // Update every 3 seconds at minimum.
                Timer.publish(every: 3, on: .main, in: .default).autoconnect().mapToVoid(),

                // Update when the active space or screen parameters change.
                Publishers.Merge(
                    NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification),
                    NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                )
                .mapToVoid(),

                // Update when the average menu bar color or cached items change.
                Publishers.Merge(
                    appState.menuBarManager.$averageColorInfo.removeDuplicates().mapToVoid(),
                    appState.itemManager.$itemCache.removeDuplicates().mapToVoid()
                )
            )
            .throttle(for: 0.5, scheduler: DispatchQueue.main, latest: false)
            .sink { [weak self] in
                guard let self else {
                    return
                }
                Task.detached {
                    if ScreenCapture.cachedCheckPermissions() {
                        await self.updateCache()
                    }
                }
            }
            .store(in: &c)
        }

        cancellables = c
    }

    /// Logs a reason for skipping the cache.
    private func logSkippingCache(reason: String) {
        Logger.imageCache.debug("Skipping menu bar item image cache as \(reason)")
    }

    /// Returns a Boolean value that indicates whether caching menu bar items failed for
    /// the given section.
    @MainActor
    func cacheFailed(for section: MenuBarSection.Name) -> Bool {
        if MenuBarPlatform.usesApplicationLayout {
            return false
        }
        guard ScreenCapture.cachedCheckPermissions() else {
            return true
        }
        let items = appState?.itemManager.itemCache[section] ?? []
        guard !items.isEmpty else {
            return false
        }
        let keys = Set(images.keys)
        for item in items where keys.contains(item.info) {
            return false
        }
        return true
    }

    @MainActor
    func displayImage(for item: MenuBarItem) -> NSImage? {
        guard let image = images[item.info], let screen else {
            return item.applicationIcon
        }
        let size = CGSize(
            width: CGFloat(image.width) / screen.backingScaleFactor,
            height: CGFloat(image.height) / screen.backingScaleFactor
        )
        return NSImage(cgImage: image, size: size)
    }

    /// Captures the images of the current menu bar items and returns a dictionary containing
    /// the images, keyed by the current menu bar item infos.
    private func createImages(
        for section: MenuBarSection.Name,
        context: MenuBarImageCaptureContext
    ) async -> [MenuBarItemInfo: CGImage] {
        guard let appState else {
            return [:]
        }

        let items = await appState.itemManager.itemCache[section]

        var images = [MenuBarItemInfo: CGImage]()
        let backingScaleFactor = context.backingScaleFactor
        let displayBounds = context.displayBounds
        let option: CGWindowImageOption = [.boundsIgnoreFraming, .bestResolution]
        let defaultItemThickness = context.defaultItemThickness

        var itemInfos = [CGWindowID: MenuBarItemInfo]()
        var itemFrames = [CGWindowID: CGRect]()
        var windowIDs = [CGWindowID]()
        var frame = CGRect.null

        for item in items {
            let windowID = item.windowID
            guard
                // Use the most up-to-date window frame.
                let itemFrame = Bridging.getWindowFrame(for: windowID),
                itemFrame.minY == displayBounds.minY
            else {
                continue
            }
            itemInfos[windowID] = item.info
            itemFrames[windowID] = itemFrame
            windowIDs.append(windowID)
            frame = frame.union(itemFrame)
        }

        if
            let compositeImage = ScreenCapture.captureWindows(windowIDs, option: option),
            CGFloat(compositeImage.width) == frame.width * backingScaleFactor
        {
            for windowID in windowIDs {
                guard
                    let itemInfo = itemInfos[windowID],
                    let itemFrame = itemFrames[windowID]
                else {
                    continue
                }

                let frame = CGRect(
                    x: (itemFrame.origin.x - frame.origin.x) * backingScaleFactor,
                    y: (itemFrame.origin.y - frame.origin.y) * backingScaleFactor,
                    width: itemFrame.width * backingScaleFactor,
                    height: itemFrame.height * backingScaleFactor
                )

                guard let itemImage = compositeImage.cropping(to: frame) else {
                    continue
                }

                images[itemInfo] = itemImage
            }
        } else {
            Logger.imageCache.debug("Composite image capture failed. Attempting to capture items individually.")

            for windowID in windowIDs {
                guard
                    let itemInfo = itemInfos[windowID],
                    let itemFrame = itemFrames[windowID]
                else {
                    continue
                }

                let frame = CGRect(
                    x: 0,
                    y: ((itemFrame.height * backingScaleFactor) / 2) - (defaultItemThickness / 2),
                    width: itemFrame.width * backingScaleFactor,
                    height: defaultItemThickness
                )

                guard
                    let itemImage = ScreenCapture.captureWindow(windowID, option: option),
                    let croppedImage = itemImage.cropping(to: frame)
                else {
                    continue
                }

                images[itemInfo] = croppedImage
            }
        }

        return images
    }

    /// Updates the cache for the given sections, without checking whether caching is necessary.
    @MainActor
    func updateCacheWithoutChecks(sections: [MenuBarSection.Name]) async {
        pendingSections.formUnion(sections)
        if let updateTask {
            await updateTask.value
            return
        }

        let task = Task {
            while !pendingSections.isEmpty {
                let sections = MenuBarSection.Name.allCases.filter { pendingSections.contains($0) }
                pendingSections.subtract(sections)
                await captureImages(sections: sections)
            }
            updateTask = nil
        }
        updateTask = task
        await task.value
    }

    /// Performs WindowServer capture away from the main actor. Concurrent UI and
    /// timer requests share one worker so an older capture cannot overwrite a newer one.
    private func captureImages(sections: [MenuBarSection.Name]) async {
        guard
            let appState,
            let captureContext = await MenuBarImageCaptureContext.main()
        else {
            return
        }

        if #available(macOS 27, *) {
            await captureApplicationImages(sections: sections, context: captureContext)
            return
        }

        var newImages = [MenuBarItemInfo: CGImage]()

        for section in sections {
            guard await !appState.itemManager.itemCache[section].isEmpty else {
                continue
            }
            let sectionImages = await createImages(for: section, context: captureContext)
            guard !sectionImages.isEmpty else {
                Logger.imageCache.warning("Update image cache failed for \(section.logString)")
                continue
            }
            newImages.merge(sectionImages) { (_, new) in new }
        }

        // Update the published images and the non-atomic screen properties on
        // the main actor together: this method runs on a detached task while
        // SwiftUI views read `screen`/`menuBarHeight` on the main thread.
        await MainActor.run { [newImages, captureContext] in
            let validItemInfos = Set(appState.itemManager.itemCache.allItems.map(\.info))
            images = images.filter { validItemInfos.contains($0.key) }
            images.merge(newImages.filter { validItemInfos.contains($0.key) }) { (_, new) in new }
            let screen = NSScreen.screens.first { $0.displayID == captureContext.displayID }
            self.screen = screen
            self.menuBarHeight = screen?.getMenuBarHeight()
        }
    }

    /// No per-icon windows exist on 27. Capture only the visible status strip,
    /// and never replace an off-screen item's image with its neighbour's pixels.
    @available(macOS 27, *)
    @MainActor
    private func captureApplicationImages(sections: [MenuBarSection.Name], context: MenuBarImageCaptureContext) async {
        guard
            let appState,
            let screen = NSScreen.screens.first(where: { $0.displayID == context.displayID }),
            let height = screen.getMenuBarHeight(),
            appState.permissionsManager.screenRecordingPermission.hasPermission,
            CGPreflightScreenCaptureAccess()
        else {
            return
        }
        let bar = CGRect(
            x: context.displayBounds.minX,
            y: context.displayBounds.minY,
            width: context.displayBounds.width,
            height: height
        )
        let candidates = sections.flatMap { appState.itemManager.itemCache[$0] }.filter {
            $0.isOnScreen && bar.contains($0.frame)
        }
        let items = await MenuBarAccessibility.verified(candidates)
        let strip = items.reduce(CGRect.null) { $0.union($1.frame) }.integral
        guard !items.isEmpty, !strip.isEmpty else {
            return
        }
        let capture: CGImage
        do {
            capture = try await SCScreenshotManager.captureImage(in: strip)
        } catch {
            Logger.imageCache.warning("Menu bar capture unavailable: \(error)")
            return
        }
        let scale = context.backingScaleFactor
        guard capture.width == Int(strip.width * scale), capture.height == Int(strip.height * scale) else {
            return
        }
        let current = Set(appState.itemManager.itemCache.allItems)
        let stable = await MenuBarAccessibility.verified(items.filter(current.contains))
        guard appState.permissionsManager.screenRecordingPermission.hasPermission else {
            return
        }
        var result = self.screen?.displayID == screen.displayID ? images : [:]
        for item in stable {
            let bounds = item.frame.offsetBy(dx: -strip.minX, dy: -strip.minY)
                .applying(CGAffineTransform(scaleX: scale, y: scale))
            if let crop = capture.cropping(to: bounds), let glyph = MenuBarGlyph.extract(from: crop) {
                result[item.info] = glyph
            }
        }
        let valid = Set(appState.itemManager.itemCache.allItems.map(\.info))
        self.screen = screen
        menuBarHeight = height
        images = result.filter { valid.contains($0.key) }
    }

    /// Updates the cache for the given sections, if necessary.
    func updateCache(sections: [MenuBarSection.Name]) async {
        guard let appState else {
            return
        }

        let isIceBarPresented = await appState.navigationState.isIceBarPresented
        let isSearchPresented = await appState.navigationState.isSearchPresented

        if !isIceBarPresented && !isSearchPresented {
            guard await appState.navigationState.isAppFrontmost else {
                logSkippingCache(reason: "Ice Bar not visible, app not frontmost")
                return
            }
            guard await appState.navigationState.isSettingsPresented else {
                logSkippingCache(reason: "Ice Bar not visible, Settings not visible")
                return
            }
            guard case .menuBarLayout = await appState.navigationState.settingsNavigationIdentifier else {
                logSkippingCache(reason: "Ice Bar not visible, Settings visible but not on Menu Bar Layout")
                return
            }
        }

        guard await !appState.itemManager.isMovingItem else {
            logSkippingCache(reason: "an item is currently being moved")
            return
        }

        guard await !appState.itemManager.itemHasRecentlyMoved else {
            logSkippingCache(reason: "an item was recently moved")
            return
        }

        await updateCacheWithoutChecks(sections: sections)
    }

    /// Updates the cache for all sections, if necessary.
    func updateCache() async {
        guard let appState else {
            return
        }

        let isIceBarPresented = await appState.navigationState.isIceBarPresented
        let isSearchPresented = await appState.navigationState.isSearchPresented
        let isSettingsPresented = await appState.navigationState.isSettingsPresented

        var sectionsNeedingDisplay = [MenuBarSection.Name]()
        if isSettingsPresented || isSearchPresented {
            sectionsNeedingDisplay = MenuBarSection.Name.allCases
        } else if
            isIceBarPresented,
            let section = await appState.menuBarManager.iceBarPanel.currentSection
        {
            // The hidden bar also includes visible-section items obscured by
            // application menus or the notch. Refresh their images as well.
            if section == .hidden {
                sectionsNeedingDisplay.append(.visible)
            }
            sectionsNeedingDisplay.append(section)
        }

        await updateCache(sections: sectionsNeedingDisplay)
    }

    /// Captures images for the given items without requiring any UI to be visible.
    ///
    /// This is used for identity resolution when an app restarts with a new windowID
    /// on macOS 26. The captured images are stored into the main cache so that
    /// `imageHash(for:)` can find them for orphan identity matching.
    func captureImagesForIdentityResolution(items: [MenuBarItem]) async {
        guard
            let captureContext = await MenuBarImageCaptureContext.main(),
            !items.isEmpty
        else {
            return
        }

        let backingScaleFactor = captureContext.backingScaleFactor
        let displayBounds = captureContext.displayBounds
        let option: CGWindowImageOption = [.boundsIgnoreFraming, .bestResolution]
        let defaultItemThickness = captureContext.defaultItemThickness

        var itemInfos = [CGWindowID: MenuBarItemInfo]()
        var itemFrames = [CGWindowID: CGRect]()
        var windowIDs = [CGWindowID]()
        var frame = CGRect.null

        for item in items {
            let windowID = item.windowID
            guard
                let itemFrame = Bridging.getWindowFrame(for: windowID),
                itemFrame.minY == displayBounds.minY
            else {
                continue
            }
            itemInfos[windowID] = item.info
            itemFrames[windowID] = itemFrame
            windowIDs.append(windowID)
            frame = frame.union(itemFrame)
        }

        guard !windowIDs.isEmpty else {
            return
        }

        var newImages = [MenuBarItemInfo: CGImage]()

        if
            let compositeImage = ScreenCapture.captureWindows(windowIDs, option: option),
            CGFloat(compositeImage.width) == frame.width * backingScaleFactor
        {
            for windowID in windowIDs {
                guard
                    let itemInfo = itemInfos[windowID],
                    let itemFrame = itemFrames[windowID]
                else {
                    continue
                }
                let cropRect = CGRect(
                    x: (itemFrame.origin.x - frame.origin.x) * backingScaleFactor,
                    y: (itemFrame.origin.y - frame.origin.y) * backingScaleFactor,
                    width: itemFrame.width * backingScaleFactor,
                    height: itemFrame.height * backingScaleFactor
                )
                if let itemImage = compositeImage.cropping(to: cropRect) {
                    newImages[itemInfo] = itemImage
                }
            }
        } else {
            for windowID in windowIDs {
                guard
                    let itemInfo = itemInfos[windowID],
                    let itemFrame = itemFrames[windowID]
                else {
                    continue
                }
                let cropRect = CGRect(
                    x: 0,
                    y: ((itemFrame.height * backingScaleFactor) / 2) - (defaultItemThickness / 2),
                    width: itemFrame.width * backingScaleFactor,
                    height: defaultItemThickness
                )
                if
                    let itemImage = ScreenCapture.captureWindow(windowID, option: option),
                    let croppedImage = itemImage.cropping(to: cropRect)
                {
                    newImages[itemInfo] = croppedImage
                }
            }
        }

        guard !newImages.isEmpty else {
            return
        }

        await MainActor.run { [newImages] in
            images.merge(newImages) { _, new in new }
        }
    }
}

// MARK: - Logger

private extension Logger {
    static let imageCache = Logger(category: "MenuBarItemImageCache")
}
