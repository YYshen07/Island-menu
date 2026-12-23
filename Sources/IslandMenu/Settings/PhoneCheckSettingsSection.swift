import SwiftUI

/// Dedicated "查手机" settings tab for scheduled iPhone Mirroring WeChat checks.
struct PhoneCheckSettingsView: View {
    @EnvironmentObject private var memory: MemoryEngine
    @State private var newWatchTag = ""

    private typealias Settings = IslandMenu.MemorySettings

    var body: some View {
        Form {
            scheduleSection
            strategySection
            actionSection
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var scheduleSection: some View {
        Section {
            LabeledContent {
                Toggle("", isOn: binding(\.phoneCheckEnabled)).labelsHidden()
            } label: { Label("启用自动定时查手机", systemImage: "iphone.radiowaves.left.and.right") }

            LabeledContent {
                Picker("", selection: binding(\.phoneCheckIntervalMinutes)) {
                    ForEach(Settings.phoneIntervalOptions, id: \.self) {
                        Text(Settings.phoneIntervalShortLabel($0)).tag($0)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 260)
            } label: { Label("自动巡检间隔", systemImage: "timer") }
        } header: {
            Text("自动定时")
        } footer: {
            Text("按设定间隔通过内置 iphone-mirror-mcp 自动巡检微信，Mac 休眠或锁屏时会自动跳过；每次巡检结束后自动退出后台进程。")
        }
    }

    private var strategySection: some View {
        Section {
            LabeledContent {
                Picker("", selection: binding(\.phoneLayoutPreset)) {
                    ForEach(PhoneLayoutPreset.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 260)
            } label: { Label("机型点击布局", systemImage: "iphone.sizes") }

            LabeledContent {
                Picker("", selection: binding(\.phoneCheckScope)) {
                    ForEach(PhoneCheckScope.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 260)
            } label: { Label("点进会话范围", systemImage: "line.3.horizontal.decrease.circle") }

            watchlistEditor

            LabeledContent {
                Picker("", selection: binding(\.phoneCheckMaxChatsPerRun)) {
                    ForEach(Settings.phoneMaxChatsOptions, id: \.self) { Text("\($0) 个").tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 260)
            } label: { Label("单次最多点进会话", systemImage: "number.square") }

            LabeledContent {
                Toggle("", isOn: binding(\.phoneCheckIgnoreOfficial)).labelsHidden()
            } label: { Label("跳过订阅号与服务通知", systemImage: "bell.slash") }

            LabeledContent {
                Toggle("", isOn: binding(\.phoneCheckAutoSummarize)).labelsHidden()
            } label: { Label("查到新消息后自动归纳记忆", systemImage: "sparkles") }
        } header: {
            Text("微信检查策略")
        } footer: {
            Text("支持慢速下滑排查，遇到长时间无更新的旧会话自动停滑回顶；仅点进有新消息的会话并写入「记忆」（微信卡片以绿色边框区分）。")
        }
    }

    private var actionSection: some View {
        Section {
            HStack(spacing: 8) {
                Button(memory.isCheckingPhone ? "查手机中…" : "立即查手机") { memory.runPhoneCheckNow() }
                    .disabled(memory.isCheckingPhone)
                Button("镜像与权限自检") { memory.probePhoneMirror() }
                    .disabled(memory.isCheckingPhone)
                Button("请求系统权限") { memory.requestPhoneMirrorPermissions() }
                Spacer()
                Button("重置基线") { memory.resetWeChatBaseline() }
                    .disabled(memory.isCheckingPhone)
            }
            if memory.phoneCheckStatus != .idle {
                Text("状态：\(memory.phoneCheckStatus.label)")
                    .font(.caption)
                    .foregroundStyle(memory.phoneCheckStatus.isError ? .red : .secondary)
                    .textSelection(.enabled)
            }
            if let probe = memory.phoneProbeResult {
                Text(probe)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } header: {
            Text("操作与权限自检")
        } footer: {
            Text("首次使用请点击「请求系统权限」，在「系统设置 → 隐私与安全性」为 Island Menu 勾选屏幕录制与辅助功能，并保持 iPhone 锁屏在附近。")
        }
    }

    private var watchlistEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("", text: $newWatchTag, prompt: Text("关注联系人 / 群关键词（回车添加，优先点进）"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addWatchTag() }
                Button("添加") { addWatchTag() }
                    .disabled(newWatchTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            let tags = memory.settings.watchlistTags
            if !tags.isEmpty {
                FlowTagLayout(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        HStack(spacing: 4) {
                            Text(tag).font(.system(size: 11.5)).lineLimit(1).truncationMode(.tail)
                            Button { removeWatchTag(tag) } label: {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: 160, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(MemoryPalette.wechatAccent.opacity(0.16))
                        .clipShape(Capsule())
                        .help(tag)
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    private func binding<T>(_ keyPath: WritableKeyPath<Settings, T>) -> Binding<T> {
        Binding(
            get: { memory.settings[keyPath: keyPath] },
            set: { value in memory.updateSettings { $0[keyPath: keyPath] = value } }
        )
    }

    private func addWatchTag() {
        let clean = newWatchTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        memory.updateSettings { s in
            var tags = s.watchlistTags
            tags.append(clean)
            s.setWatchlistTags(tags)
        }
        newWatchTag = ""
    }

    private func removeWatchTag(_ tag: String) {
        memory.updateSettings { s in
            var tags = s.watchlistTags
            tags.removeAll { $0 == tag }
            s.setWatchlistTags(tags)
        }
    }
}
