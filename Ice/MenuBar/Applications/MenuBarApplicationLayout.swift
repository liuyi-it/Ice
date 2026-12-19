//
//  MenuBarApplicationLayout.swift
//  Ice
//

import CoreGraphics
import Foundation

enum MenuBarPlatform {
    static let usesApplicationLayout: Bool = {
        if #available(macOS 27, *) {
            return true
        }
        return false
    }()
}

/// Items in the macOS overflow menu lose AXExtrasMenuBar entirely. Retain
/// their last identities for this process only, never their old click targets.
struct MenuBarApplicationItem: Hashable, Sendable {
    let pid: pid_t
    let bundleID: String
    let name: String?
    let index: Int
    let frame: CGRect

    static func snapshot(_ items: [Self], previous: [Self], owners: [pid_t: String]) -> [Self] {
        let reported = Set(items.map(\.pid))
        let unavailable = previous.compactMap { item -> Self? in
            guard owners[item.pid] == item.bundleID, !reported.contains(item.pid) else {
                return nil
            }
            return Self(pid: item.pid, bundleID: item.bundleID, name: item.name, index: item.index, frame: .zero)
        }
        return unavailable + items.sorted { $0.frame.minX < $1.frame.minX }
    }
}

/// MenuBarAgent controls visibility per application. Never infer an application's
/// identity from the transient Control Center window numbers stored on macOS 26.
struct MenuBarApplicationLayout: Equatable, Codable {
    typealias Section = MenuBarSection.Name

    /// One order makes it possible to reorder the combined row without losing
    /// assignments when the always-hidden section is temporarily disabled.
    private struct Placement: Equatable, Codable {
        let bundleID: String
        let alwaysHidden: Bool
    }

    private var placements = [Placement]()

    var hidden: [String] {
        placements.filter { !$0.alwaysHidden }.map(\.bundleID)
    }

    var alwaysHidden: [String] {
        placements.filter(\.alwaysHidden).map(\.bundleID)
    }

    func section(for bundleID: String, alwaysHiddenEnabled: Bool) -> Section {
        guard let placement = placements.first(where: { $0.bundleID == bundleID }) else {
            return .visible
        }
        return placement.alwaysHidden && alwaysHiddenEnabled ? .alwaysHidden : .hidden
    }

    func order(for section: Section, alwaysHiddenEnabled: Bool) -> [String] {
        switch section {
        case .visible: []
        case .hidden: alwaysHiddenEnabled ? hidden : placements.map(\.bundleID)
        case .alwaysHidden: alwaysHiddenEnabled ? alwaysHidden : []
        }
    }

    /// Only Ice Bar owns its display order. The visible row follows the
    /// actual status bar, including any subsequent Command-drags by the user.
    mutating func move(_ bundleID: String, to section: Section, before next: String?, alwaysHiddenEnabled: Bool = true) {
        let preserveAssignment = !alwaysHiddenEnabled && self.section(for: bundleID, alwaysHiddenEnabled: true) == .alwaysHidden
        placements.removeAll { $0.bundleID == bundleID }
        guard section != .visible else {
            return
        }
        let placement = Placement(bundleID: bundleID, alwaysHidden: section == .alwaysHidden || preserveAssignment)
        if let next, let index = placements.firstIndex(where: { $0.bundleID == next }) {
            placements.insert(placement, at: index)
        } else if section == .alwaysHidden {
            // By default the always-hidden group sits to the left of the hidden group.
            let end = placements.lastIndex(where: \.alwaysHidden).map { $0 + 1 } ?? placements.startIndex
            placements.insert(placement, at: end)
        } else {
            placements.append(placement)
        }
    }

    func concealed(alwaysHiddenEnabled: Bool, showHidden: Bool, showAlwaysHidden: Bool) -> Set<String> {
        var result = Set<String>()
        if !showHidden {
            result.formUnion(order(for: .hidden, alwaysHiddenEnabled: alwaysHiddenEnabled))
        }
        if !showAlwaysHidden && alwaysHiddenEnabled {
            result.formUnion(alwaysHidden)
        }
        return result
    }
}

/// A temporary reveal changes which app is allowed while retaining the
/// request. Releasing it to click the last hidden item makes MenuBarAgent
/// reattach every status item and invalidates the target during the click.
struct MenuBarApplicationVisibility {
    let concealed: Set<String>
    let allowed: Set<String>?

    init(running: Set<String>, hidden: Set<String>, temporary: String?, ice: String) {
        var excluded = hidden.intersection(running)
        excluded.remove(ice)
        let needsRequest = !excluded.isEmpty
        if let temporary {
            excluded.remove(temporary)
        }
        concealed = excluded
        allowed = needsRequest ? running.subtracting(excluded).union([ice]) : nil
    }
}
