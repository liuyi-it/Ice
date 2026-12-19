//
//  MenuBarLayoutSettingsPane.swift
//  Ice
//

import SwiftUI

struct MenuBarLayoutSettingsPane: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        if !MenuBarPlatform.usesApplicationLayout && !ScreenCapture.cachedCheckPermissions() {
            missingScreenRecordingPermission
        } else if !MenuBarPlatform.usesApplicationLayout && appState.menuBarManager.isMenuBarHiddenBySystemUserDefaults {
            cannotArrange
        } else {
            IceForm(alignment: .leading, spacing: 20) {
                header
                if MenuBarPlatform.usesApplicationLayout {
                    ApplicationLayoutBars(manager: appState.itemManager, imageCache: appState.imageCache)
                    Text("隐藏图标时，macOS 27 也可能收起实时活动、录制控件和“应用程序”文件夹外的应用图标。退出 Ice 可恢复显示。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    layoutBars
                }
            }
        }
    }

    @ViewBuilder
    private var header: some View {
        Text("拖拽排列你的菜单栏项目")
            .font(.title2)

        IceGroupBox {
            AnnotationView(
                alignment: .center,
                font: .callout.bold()
            ) {
                Label {
                    if MenuBarPlatform.usesApplicationLayout {
                        Text("拖动图标可更改分区。同一应用的图标会一起移动。按住 Command 可在系统菜单栏中调整显示顺序。")
                    } else {
                        Text("提示：你也可以按住 Command 键直接在菜单栏中拖拽排列项目")
                    }
                } icon: {
                    Image(systemName: "lightbulb")
                }
            }
        }
    }

    @ViewBuilder
    private var layoutBars: some View {
        VStack(spacing: 25) {
            ForEach(MenuBarSection.Name.allCases, id: \.self) { section in
                layoutBar(for: section)
            }
        }
    }

    @ViewBuilder
    private var cannotArrange: some View {
        Text("Ice 无法对自动隐藏的菜单栏进行项目排列")
            .font(.title3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    @ViewBuilder
    private var missingScreenRecordingPermission: some View {
        VStack {
            Text("菜单栏布局功能需要屏幕录制权限")
                .font(.title2)

            Button {
                appState.navigationState.settingsNavigationIdentifier = .advanced
            } label: {
                Text("前往高级设置")
            }
            .buttonStyle(.link)
        }
    }

    @ViewBuilder
    private func layoutBar(for section: MenuBarSection.Name) -> some View {
        if
            let section = appState.menuBarManager.section(withName: section),
            section.isEnabled
        {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(section.name.displayString)分区")
                    .font(.system(size: 14))
                    .padding(.leading, 2)

                LayoutBar(section: section)
                    .environmentObject(appState.imageCache)
            }
        }
    }
}
