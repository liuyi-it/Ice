//
//  MenuBarAccessibility.swift
//  Ice
//

import AXSwift
import Cocoa

/// MenuBarAgent composites the bar. The owning apps still publish their
/// individual status items through AXExtrasMenuBar, including concealed ones.
enum MenuBarAccessibility {
    /// Forwarded clicks must not be treated as fresh empty-space gestures while
    /// the application list still reflects the previous status-bar positions.
    static let clickEventTag = Int64.random(in: 1...Int64.max)

    private static let queue = DispatchQueue(label: "Ice.MenuBarAccessibility", qos: .userInitiated)

    /// Never wait for another application's accessibility server on the main thread.
    static func read(applications: [NSRunningApplication], previous: [MenuBarApplicationItem]) async -> [MenuBarApplicationItem] {
        await withCheckedContinuation { continuation in
            queue.async {
                var items = [MenuBarApplicationItem]()
                var owners = [pid_t: String]()
                for app in applications {
                    guard
                        let id = app.bundleIdentifier,
                        !app.isTerminated,
                        !id.isEmpty,
                        id != "com.apple.MenuBarAgent",
                        id != "com.apple.controlcenter",
                        id != "com.apple.systemuiserver"
                    else {
                        continue
                    }
                    let pid = app.processIdentifier
                    owners[pid] = id
                    do {
                        for (index, element) in try extras(pid: pid).enumerated() {
                            guard let frame = try frame(of: element), !frame.isEmpty else {
                                continue
                            }
                            items.append(MenuBarApplicationItem(pid: pid, bundleID: id, name: app.localizedName, index: index, frame: frame))
                        }
                    } catch {
                        // A quitting or unresponsive app must not block the rest of the bar.
                        Logger.accessibilityItems.debug("Skipping extras for PID \(pid): \(error)")
                    }
                }
                continuation.resume(returning: MenuBarApplicationItem.snapshot(items, previous: previous, owners: owners))
            }
        }
    }

    /// Resolve the element again after reveal. A concealed item's last frame
    /// can now belong to a different application.
    static func activate(_ item: MenuBarItem, button: CGMouseButton) async throws {
        // An AX press loses the mouse button (NSApp.currentEvent is nil).
        // Wait for the new frame to hit the expected element before posting
        // either button. A timeout must never click the previous occupant.
        let rect = try await Task.withTimeout(.seconds(1)) {
            while true {
                try Task.checkCancellation()
                guard item.owningApplication?.bundleIdentifier == item.info.namespace.rawValue else {
                    throw AXError.invalidUIElement
                }
                if let frame = try await targetFrame(for: item) {
                    return frame
                }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        try Task.checkCancellation()
        try click(rect, button: button)
    }

    private static func targetFrame(for item: MenuBarItem) async throws -> CGRect? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let elements = try extras(pid: item.ownerPID)
                    guard let index = item.applicationIndex, elements.indices.contains(index) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let element = elements[index]
                    guard let rect = try frame(of: element), hits(element, at: rect) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: rect)
                } catch AXError.invalidUIElement, AXError.cannotComplete {
                    // MenuBarAgent briefly detaches and recreates hosted elements.
                    // Only re-read the tree. Never retry a delivered click.
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Only use pixels for a positively identified element. During reflow a
    /// neighbouring application may have moved underneath a stale AX frame.
    static func verified(_ items: [MenuBarItem]) async -> [MenuBarItem] {
        await withCheckedContinuation { continuation in
            queue.async {
                let verified = items.filter { item in
                    guard
                        let index = item.applicationIndex,
                        let elements = try? extras(pid: item.ownerPID), elements.indices.contains(index),
                        let current = try? frame(of: elements[index]), current == item.frame
                    else {
                        return false
                    }
                    return hits(elements[index], at: current)
                }
                continuation.resume(returning: verified)
            }
        }
    }

    private static func hits(_ element: UIElement, at rect: CGRect) -> Bool {
        var found: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(
            AXUIElementCreateSystemWide(), Float(rect.midX), Float(rect.midY), &found
        )
        return result == .success && found == element.element
    }

    private static func click(_ rect: CGRect, button: CGMouseButton) throws {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        guard
            let down = CGEvent(mouseEventSource: nil, mouseType: button == .right ? .rightMouseDown : .leftMouseDown, mouseCursorPosition: center, mouseButton: button),
            let up = CGEvent(mouseEventSource: nil, mouseType: button == .right ? .rightMouseUp : .leftMouseUp, mouseCursorPosition: center, mouseButton: button)
        else {
            throw AXError.cannotComplete
        }
        for event in [down, up] {
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.setIntegerValueField(.eventSourceUserData, value: clickEventTag)
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private static func extras(pid: pid_t) throws -> [UIElement] {
        let app = UIElement(AXUIElementCreateApplication(pid))
        AXUIElementSetMessagingTimeout(app.element, 0.1)
        guard let bar: UIElement = try app.attribute(.extrasMenuBar) else {
            return []
        }
        AXUIElementSetMessagingTimeout(bar.element, 0.1)
        return try bar.arrayAttribute(.children) ?? []
    }

    private static func frame(of element: UIElement) throws -> CGRect? {
        AXUIElementSetMessagingTimeout(element.element, 0.1)
        if let rect: CGRect = try element.attribute(.frame) {
            return rect
        }
        guard
            let origin: CGPoint = try element.attribute(.position),
            let size: CGSize = try element.attribute(.size)
        else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }
}

private extension Logger {
    static let accessibilityItems = Logger(category: "MenuBarAccessibility")
}
