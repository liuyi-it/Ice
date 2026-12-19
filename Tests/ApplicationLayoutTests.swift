//
//  ApplicationLayoutTests.swift
//  Ice
//

import CoreGraphics
import Foundation

enum MenuBarSection {
    enum Name { case visible, hidden, alwaysHidden }
}

@main
enum ApplicationLayoutTests {
    static func check(_ condition: Bool, _ label: String) {
        precondition(condition, label)
        print("PASS: \(label)")
    }

    /// The two background shades simulate the horizontal wallpaper gradient.
    private static func testGlyphs() {
        guard let context = CGContext(
            data: nil,
            width: 44,
            height: 44,
            bitsPerComponent: 8,
            bytesPerRow: 176,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            preconditionFailure("Cannot create test bitmap")
        }
        for dark in [false, true] {
            context.setFillColor(gray: dark ? 0.1 : 0.8, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 22, height: 44))
            context.setFillColor(gray: dark ? 0.2 : 0.9, alpha: 1)
            context.fill(CGRect(x: 22, y: 0, width: 22, height: 44))
            guard let background = context.makeImage() else {
                preconditionFailure("Cannot create background")
            }
            check(MenuBarGlyph.extract(from: background) == nil, "empty status crop falls back to application icon (dark: \(dark))")
            context.setFillColor(gray: dark ? 1 : 0, alpha: 1)
            context.fill(CGRect(x: 16, y: 12, width: 12, height: 20))
            guard
                let image = context.makeImage(),
                let glyph = MenuBarGlyph.extract(from: image),
                let bytes = glyph.dataProvider?.data,
                let pixels = CFDataGetBytePtr(bytes)
            else {
                preconditionFailure("Missing status glyph")
            }
            check(glyph.width == 44 && glyph.height == 44, "retain Retina crop dimensions (dark: \(dark))")
            check(pixels[3] == 0 && pixels[43 * 4 + 3] == 0, "remove both wallpaper shades (dark: \(dark))")
            check(pixels[22 * glyph.bytesPerRow + 22 * 4 + 3] == 255, "retain opaque status ink (dark: \(dark))")
        }
    }

    private static func testOverflow() {
        let first = MenuBarApplicationItem(pid: 7, bundleID: "a", name: nil, index: 0, frame: CGRect(x: 60, y: 4, width: 20, height: 22))
        let second = MenuBarApplicationItem(pid: 7, bundleID: "a", name: nil, index: 1, frame: CGRect(x: 32, y: 4, width: 20, height: 22))
        let live = MenuBarApplicationItem.snapshot([first, second], previous: [], owners: [7: "a"])
        check(live.map(\.index) == [1, 0], "visible items follow screen order instead of AX enumeration")
        let overflow = MenuBarApplicationItem.snapshot([], previous: live, owners: [7: "a"])
        check(overflow.map(\.index) == [1, 0] && overflow.allSatisfy(\.frame.isEmpty), "overflow retains group identities and drops stale geometry")
        let refreshed = MenuBarApplicationItem.snapshot([first], previous: overflow, owners: [7: "a"])
        check(refreshed.count == 1 && refreshed.first?.frame == first.frame, "fresh elements replace the overflow group")
        check(MenuBarApplicationItem.snapshot([], previous: live, owners: [:]).isEmpty, "terminated owners are forgotten")
        check(MenuBarApplicationItem.snapshot([], previous: live, owners: [7: "b"]).isEmpty, "reused process IDs never inherit overflow items")
    }

    private static func testVisibility() {
        let apps: Set<String> = ["first", "second", "ice"]
        func request(hidden: Set<String>, temporary: String? = nil) -> MenuBarApplicationVisibility {
            MenuBarApplicationVisibility(running: apps, hidden: hidden, temporary: temporary, ice: "ice")
        }
        check(request(hidden: []).allowed == nil, "empty layout creates no visibility request")
        check(request(hidden: ["stopped", "ice"]).allowed == nil, "exited apps and Ice itself do not hold the bar")
        let regular = request(hidden: ["first", "ice"])
        check(regular.concealed == ["first"] && regular.allowed == ["second", "ice"], "Ice and unrelated applications stay allowed")
        let both = request(hidden: ["first", "second"], temporary: "second")
        check(both.allowed == regular.allowed && both.concealed == regular.concealed, "temporarily reveal only the clicked owner")
        let last = request(hidden: ["first"], temporary: "first")
        check(last.allowed == apps && last.concealed.isEmpty, "revealing the last owner keeps hosted elements attached")
        check(request(hidden: [], temporary: "first").allowed == nil, "an explicit return to visible releases the request")
    }

    static func main() throws {
        testVisibility()
        testOverflow()
        testGlyphs()
        var layout = MenuBarApplicationLayout()
        check(layout.hidden.isEmpty && layout.alwaysHidden.isEmpty, "no imported legacy window identities")
        check(layout.section(for: "first", alwaysHiddenEnabled: true) == .visible, "unseen applications are visible")
        layout.move("first", to: .hidden, before: nil)
        check(layout.hidden == ["first"], "drop into empty hidden section")
        layout.move("second", to: .hidden, before: "first")
        check(layout.hidden == ["second", "first"], "group multiple icons of one owner")
        layout.move("third", to: .alwaysHidden, before: nil)
        check(layout.alwaysHidden == ["third"], "drop into empty always-hidden section")
        check(layout.concealed(alwaysHiddenEnabled: true, showHidden: false, showAlwaysHidden: false) == ["first", "second", "third"], "collapse both sections")
        check(layout.concealed(alwaysHiddenEnabled: true, showHidden: true, showAlwaysHidden: false) == ["third"], "normal reveal preserves always-hidden")
        check(layout.concealed(alwaysHiddenEnabled: true, showHidden: true, showAlwaysHidden: true).isEmpty, "full reveal")
        check(layout.section(for: "third", alwaysHiddenEnabled: false) == .hidden, "disabled always-hidden items stay accessible")
        check(layout.order(for: .hidden, alwaysHiddenEnabled: false) == ["third", "second", "first"], "merged section order")
        check(layout.concealed(alwaysHiddenEnabled: false, showHidden: true, showAlwaysHidden: false).isEmpty, "merged section reveals all")
        var merged = layout
        merged.move("first", to: .hidden, before: "third", alwaysHiddenEnabled: false)
        let reordered = try JSONDecoder().decode(MenuBarApplicationLayout.self, from: JSONEncoder().encode(merged))
        check(reordered.order(for: .hidden, alwaysHiddenEnabled: false) == ["first", "third", "second"], "mixed order survives restart")
        merged.move("third", to: .hidden, before: nil, alwaysHiddenEnabled: false)
        check(merged.order(for: .hidden, alwaysHiddenEnabled: false) == ["first", "second", "third"], "merged owner can be dropped at the end")
        check(merged.alwaysHidden == ["third"] && merged.hidden == ["first", "second"], "restoring separate rows preserves assignments after a merged reorder")
        merged.move("third", to: .visible, before: nil, alwaysHiddenEnabled: false)
        check(merged.alwaysHidden.isEmpty && merged.hidden == ["first", "second"], "dragging a merged app out explicitly clears its assignment")
        layout.move("first", to: .hidden, before: "second")
        check(layout.hidden == ["first", "second"], "reorder in section")
        layout.move("fourth", to: .hidden, before: nil)
        check(layout.hidden == ["first", "second", "fourth"], "temporarily absent application retains position")
        layout.move("second", to: .visible, before: "app")
        check(layout.section(for: "second", alwaysHiddenEnabled: true) == .visible && !layout.hidden.contains("second"), "restore from hidden without duplicates")
        layout.move("third", to: .hidden, before: "first")
        check(layout.alwaysHidden.isEmpty && layout.hidden.first == "third", "an explicit move replaces previous preference")
        layout.move("third", to: .hidden, before: "first")
        check(layout.hidden == ["third", "first", "fourth"], "multiple drops of the same owner are idempotent")
        layout.move("third", to: .alwaysHidden, before: nil)
        layout.move("third", to: .visible, before: nil)
        check(layout.alwaysHidden.isEmpty && !layout.hidden.contains("third"), "returning a merged owner removes its always-hidden preference")
        check(layout.order(for: .visible, alwaysHiddenEnabled: true).isEmpty, "visible order follows live positions")
        let data = try JSONEncoder().encode(layout)
        let restored = try JSONDecoder().decode(MenuBarApplicationLayout.self, from: data)
        check(restored == layout, "application sections survive restart")
    }
}
