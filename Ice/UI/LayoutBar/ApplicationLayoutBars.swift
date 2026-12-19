//
//  ApplicationLayoutBars.swift
//  Ice
//

import SwiftUI

/// An in-window drag changes the application layout. It does not need the
/// system drag server, a pasteboard or a physical divider in the target row.
struct ApplicationLayoutBars: View {
    private typealias Section = MenuBarSection.Name

    @EnvironmentObject private var appState: AppState
    @ObservedObject var manager: MenuBarItemManager
    @ObservedObject var imageCache: MenuBarItemImageCache
    @State private var rows = [Section: CGRect]()
    @State private var frames = [MenuBarItemInfo: CGRect]()
    @GestureState private var drag: (item: MenuBarItem, location: CGPoint)?
    @State private var failure: String?

    private var sections: [Section] {
        Section.allCases.filter { appState.menuBarManager.section(withName: $0)?.isEnabled == true }
    }

    var body: some View {
        VStack(spacing: 25) {
            if let error = manager.applicationLayoutError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
            ForEach(sections, id: \.self) { section in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("\(section.displayString)分区")
                            .font(.system(size: 14))
                            .padding(.leading, 2)
                        Spacer()
                        if section != .visible, !manager.itemCache.managedItems(for: section).isEmpty {
                            Button("切换分区显示") {
                                appState.menuBarManager.section(withName: section)?.toggle()
                            }
                            .buttonStyle(.link)
                        }
                    }
                    row(section)
                }
            }
        }
        .coordinateSpace(name: "applicationLayout")
        .overlay(alignment: .topLeading) {
            if let drag {
                icon(drag.item)
                    .shadow(radius: 3)
                    .position(drag.location)
                    .allowsHitTesting(false)
            }
        }
        .alert("无法更改分区", isPresented: Binding(get: { failure != nil }, set: { _ in failure = nil })) {
            Button("确定") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    private func row(_ section: Section) -> some View {
        let items = manager.itemCache.managedItems(for: section)
        let targeted = drag.map { rows[section]?.contains($0.location) == true } ?? false
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return ScrollView(.horizontal) {
            HStack(spacing: 2) {
                ForEach(items, id: \.info) { item in
                    itemView(item, section: section)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("applicationLayout")) } action: {
                            frames[item.info] = $0
                        }
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 50)
        }
        .defaultScrollAnchor(.trailing)
        .frame(height: 50)
        .frame(maxWidth: .infinity)
        .layoutBarStyle(appState: appState, averageColorInfo: appState.menuBarManager.averageColorInfo)
        .clipShape(shape)
        .overlay {
            if items.isEmpty {
                Text("将应用图标拖到这里").foregroundStyle(.secondary)
            }
            if targeted {
                shape.stroke(Color.accentColor, lineWidth: 2)
            } else {
                shape.stroke(.quaternary)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("applicationLayout")) } action: {
            rows[section] = $0
        }
    }

    private func icon(_ item: MenuBarItem) -> some View {
        Group {
            if let image = imageCache.displayImage(for: item) {
                Image(nsImage: image)
            } else {
                Image(systemName: "app")
            }
        }
        .frame(minWidth: 30, minHeight: 32)
        .contentShape(Rectangle())
        .help(item.displayName)
        .accessibilityLabel(item.displayName)
    }

    @ViewBuilder
    private func itemView(_ item: MenuBarItem, section: Section) -> some View {
        if item.isMovable {
            icon(item)
                .opacity(drag?.item.info.namespace == item.info.namespace ? 0.35 : 1)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 3, coordinateSpace: .named("applicationLayout"))
                        .updating($drag) { value, state, _ in
                            state = (item, value.location)
                        }
                        .onEnded { value in
                            guard let target = sections.first(where: { rows[$0]?.contains(value.location) == true }) else {
                                return
                            }
                            guard target != .visible || section != .visible else {
                                return
                            }
                            let next = manager.itemCache.managedItems(for: target).first {
                                $0.info.namespace != item.info.namespace && (frames[$0.info]?.midX ?? 0) > value.location.x
                            }
                            move(item, to: target, before: next?.info.namespace.rawValue)
                        }
                )
                .contextMenu { moveActions(for: item, from: section) }
                .accessibilityActions { moveActions(for: item, from: section) }
        } else {
            icon(item)
                .opacity(0.65)
                .help("可在“通用”中设置是否显示 Ice 图标。")
        }
    }

    private func moveActions(for item: MenuBarItem, from section: Section) -> some View {
        ForEach(sections.filter { $0 != section }, id: \.self) { target in
            Button("移至\(target.displayString)分区") {
                move(item, to: target, before: nil)
            }
        }
    }

    private func move(_ item: MenuBarItem, to section: Section, before next: String?) {
        Task {
            do {
                guard let applicationBar = manager.applicationBar else {
                    throw MenuBarVisibility.Failure.unavailable
                }
                try await applicationBar.move(item, to: section, before: next)
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
