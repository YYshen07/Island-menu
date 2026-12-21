import AppKit
import SwiftUI

struct PrivacySettings: View {
    @EnvironmentObject private var preferences: Preferences
    @ObservedObject private var blocker = PrivacyIndicatorBlocker.shared

    var body: some View {
        Form {
            if blocker.isSupported {
                mainSection
                accessSection
                clientsSection
            } else {
                Text("当前系统不支持隐藏隐私权限常驻提示（需要 macOS 27.3 及以上版本）。")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { blocker.refreshStatus() }
    }

    private var mainSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { preferences.hidePrivacyIndicator },
                set: { blocker.setEnabled($0) }
            )) {
                Label("遮蔽隐私与权限常驻提示", systemImage: "eye.slash")
            }
            if preferences.hidePrivacyIndicator {
                LabeledContent {
                    Picker("", selection: Binding(
                        get: { preferences.privacyHideMode },
                        set: { blocker.setHideMode($0) }
                    )) {
                        Text("全部应用").tag(PrivacyHideMode.all)
                        Text("仅选定应用").tag(PrivacyHideMode.selected)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 180)
                } label: {
                    Label("遮蔽范围", systemImage: "checklist")
                }
                Toggle(isOn: Binding(
                    get: { preferences.hidePrivacyMenuBarIcon },
                    set: { blocker.setHideMenuBarIcon($0) }
                )) {
                    Label("同时隐藏菜单栏回退图标", systemImage: "menubar.rectangle")
                }
            }
        } footer: {
            Text("隐藏 macOS 27.3 在灵动岛弹出的「正在访问键盘和鼠标 / 辅助功能」常驻实时活动，以及隐藏后回退到菜单栏的小图标。关闭开关时会自动还原系统原始设置。")
        }
    }

    private var accessSection: some View {
        Section("文件授权") {
            statusRow(title: "灵动岛隐藏列表 (universalaccess)", granted: blocker.canWriteUniversalAccess)
            if preferences.hidePrivacyMenuBarIcon {
                statusRow(title: "菜单栏回退图标 (controlcenter)", granted: blocker.canReadControlCenter)
            }
            HStack {
                if !blocker.missingLocations.isEmpty {
                    Button("一键授权缺失项") { blocker.requestMissingAccess() }
                }
                if preferences.hidePrivacyIndicator {
                    Button("立即重新应用") { blocker.applyNow(forceRestart: true) }
                        .disabled(blocker.isWorking)
                }
                Spacer()
                Button("刷新状态") { blocker.refreshStatus() }
                    .disabled(blocker.isWorking)
            }
            if let error = blocker.statusError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private var clientsSection: some View {
        Section {
            if blocker.clients.isEmpty {
                Text("暂未检测到触发隐私权限提示的应用。")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(blocker.clients) { client in
                            clientRow(client)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 180)
            }
        } header: {
            Text("已检测到的应用（\(blocker.clients.count)）")
        } footer: {
            Text(preferences.privacyHideMode == .all
                 ? "「全部应用」模式下会自动隐藏所有检测到的应用；切换到「仅选定应用」可单独控制。"
                 : "勾选需要隐藏灵动岛提示的应用。")
        }
    }

    private func statusRow(title: String, granted: Bool) -> some View {
        LabeledContent(title) {
            Label(granted ? "已授权" : "未授权", systemImage: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
                .font(.callout)
        }
    }

    private func clientRow(_ client: PrivacyClient) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: icon(for: client))
                .resizable()
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(client.displayName).lineLimit(1)
                Text(client.id).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if preferences.hidePrivacyIndicator && preferences.privacyHideMode == .selected {
                Toggle("", isOn: Binding(
                    get: { client.isHidden },
                    set: { blocker.setClientHidden($0, clientID: client.id) }
                ))
                .labelsHidden()
                .disabled(blocker.isWorking || !blocker.canWriteUniversalAccess)
            } else {
                Text(client.isHidden ? "已隐藏" : "显示中")
                    .font(.caption)
                    .foregroundStyle(client.isHidden ? .secondary : .primary)
            }
        }
    }

    private func icon(for client: PrivacyClient) -> NSImage {
        if let path = client.bundlePath, FileManager.default.fileExists(atPath: path) {
            return NSWorkspace.shared.icon(forFile: path)
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: client.id) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }
}
