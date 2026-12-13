import SwiftUI

struct MemorySettingsView: View {
    @EnvironmentObject private var memory: MemoryEngine
    @State private var portText = ""
    @State private var newRuleTag = ""
    @State private var confirmClear = false

    private typealias Settings = IslandMenu.MemorySettings

    var body: some View {
        Form {
            captureSection
            modelSection
            privacySection
            calendarSection
            toolsSection
        }
        .formStyle(.grouped)
        .frame(height: 560)
        .onAppear { portText = String(memory.settings.apiPort) }
        .onChange(of: memory.settings.apiPort) { _, port in
            let str = String(port)
            if portText != str { portText = str }
        }
        .confirmationDialog("确定清空全部剪贴板采集与摘要历史吗？此操作不可撤销。", isPresented: $confirmClear) {
            Button("清空全部历史", role: .destructive) { memory.clearAllHistory() }
            Button("取消", role: .cancel) {}
        }
    }

    private var captureSection: some View {
        Section("采集与总结") {
            LabeledContent {
                Toggle("", isOn: Binding(get: { memory.isRunning }, set: { $0 ? memory.startCapture() : memory.pauseCapture() }))
                    .labelsHidden()
            } label: { Label("启用剪贴板采集", systemImage: "doc.on.clipboard") }

            LabeledContent {
                Toggle("", isOn: binding(\.autoResume)).labelsHidden()
            } label: { Label("重启后恢复上次采集状态", systemImage: "arrow.clockwise") }

            LabeledContent {
                Picker("", selection: binding(\.intervalMinutes)) {
                    ForEach(Settings.intervalOptions, id: \.self) { Text("\($0) 分钟").tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            } label: { Label("自动总结频率", systemImage: "clock") }

            LabeledContent {
                Picker("", selection: binding(\.warmIdleMinutes)) {
                    ForEach(Settings.warmIdleOptions, id: \.self) { m in
                        Text(m == 0 ? "用完释放" : "\(m) 分钟").tag(m)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            } label: { Label("热驻留时长", systemImage: "flame") }

            LabeledContent {
                Toggle("", isOn: binding(\.onlySummarizeOnACPower)).labelsHidden()
            } label: { Label("仅在电源供电时自动总结", systemImage: "powerplug") }

            LabeledContent {
                Picker("", selection: binding(\.summaryStyle)) {
                    ForEach(SummaryStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            } label: { Label("总结风格", systemImage: "text.justify.left") }

            LabeledContent {
                Picker("", selection: binding(\.longClipStrategy)) {
                    ForEach(LongClipStrategy.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            } label: { Label("单条超上限处理", systemImage: "scissors") }
        }
    }

    private var modelSection: some View {
        Section {
            LabeledContent {
                TextField("", text: binding(\.modelName), prompt: Text("如 qwen3-vl 或 ~/Models/qwen4-4bit"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
            } label: { Label("模型名称 / 路径", systemImage: "cpu") }

            LabeledContent {
                TextField("", text: binding(\.apiBaseURL), prompt: Text("http://127.0.0.1:\(String(memory.settings.apiPort))"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
            } label: { Label("服务地址", systemImage: "link") }

            LabeledContent {
                HStack(spacing: 8) {
                    TextField("", text: $portText, prompt: Text("18764"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 84)
                        .disabled(memory.settings.portLocked)
                        .onSubmit { commitPort() }
                    Toggle("锁定", isOn: binding(\.portLocked))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            } label: { Label("默认本地端口", systemImage: "network") }

            LabeledContent {
                TextField("", text: binding(\.enginePythonPath), prompt: Text("可选：mlx_vlm Python 路径"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
            } label: { Label("MLX 启动器", systemImage: "terminal") }

            LabeledContent {
                Toggle("", isOn: binding(\.strictLocalOnly)).labelsHidden()
            } label: { Label("仅限本机回环地址", systemImage: "lock.shield") }

            LabeledContent {
                Picker("", selection: binding(\.contextLength)) {
                    ForEach(Settings.contextOptions, id: \.self) { ctx in Text("\(ctx / 1024)K").tag(ctx) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            } label: { Label("上下文长度", systemImage: "text.alignleft") }

            LabeledContent {
                Picker("", selection: binding(\.maxOutputTokens)) {
                    ForEach(Settings.maxOutputOptions, id: \.self) { out in Text(String(out)).tag(out) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            } label: { Label("最大输出", systemImage: "arrow.up.right.square") }

            LabeledContent {
                Toggle("", isOn: binding(\.enableThinking)).labelsHidden()
            } label: { Label("Thinking 深度思考", systemImage: "brain") }
        } header: {
            Text("模型与推理引擎（OpenAI 兼容）")
        } footer: {
            Text("兼容 Ollama、LM Studio、llama.cpp、vLLM 与 MLX-VLM。开启「仅限本机回环地址」可禁止向非本机地址发送数据并拒绝 HTTP 重定向。")
        }
    }

    private var privacySection: some View {
        Section {
            LabeledContent {
                Toggle("", isOn: binding(\.preCaptureRedaction)).labelsHidden()
            } label: { Label("写盘前本地脱敏", systemImage: "eye.slash") }

            LabeledContent {
                Toggle("", isOn: binding(\.privacyModelEnabled)).labelsHidden()
            } label: { Label("模型摘要二次脱敏", systemImage: "shield.lefthalf.filled") }

            if memory.settings.preCaptureRedaction || memory.settings.privacyModelEnabled {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 125), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(SensitiveCategory.allCases, id: \.self) { cat in
                        let selected = memory.settings.sensitiveCategories.contains(cat)
                        Button { toggleCategory(cat) } label: {
                            HStack(spacing: 5) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.system(size: 11))
                                Text(cat.title).font(.system(size: 11.5)).lineLimit(1)
                            }
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(selected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.08))
                            .foregroundStyle(selected ? Color.accentColor : .primary)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)

                customTagsEditor
            }
        } header: {
            Text("隐私与敏感脱敏")
        } footer: {
            Text("写盘前脱敏在本地按规则替换密钥、验证码、证件、银行卡、常见病历标识及自定义屏蔽词（图片 OCR 命中时跳过原图存盘）；语义级病历隐私由模型二次脱敏。")
        }
    }

    private var customTagsEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("", text: $newRuleTag, prompt: Text("输入屏蔽词后回车添加"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addRuleTag() }
                Button("添加") { addRuleTag() }
                    .disabled(newRuleTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            let tags = memory.settings.customRuleTags
            if !tags.isEmpty {
                FlowTagLayout(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        HStack(spacing: 4) {
                            Text(tag).font(.system(size: 11.5)).lineLimit(1).truncationMode(.tail)
                            Button { removeRuleTag(tag) } label: {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: 160, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.14))
                        .clipShape(Capsule())
                        .help(tag)
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    private var calendarSection: some View {
        Section("Apple 日历") {
            LabeledContent {
                Picker("", selection: binding(\.appleCalendarMode)) {
                    ForEach(AppleCalendarMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            } label: { Label("写入方式", systemImage: "square.and.arrow.down") }

            if memory.settings.appleCalendarMode == .eventkit {
                LabeledContent {
                    if memory.settings.appleCalendarEnabled {
                        HStack(spacing: 8) {
                            Button("刷新") { memory.connectAppleCalendar() }
                            Button("断开", role: .destructive) { memory.disconnectAppleCalendar() }
                        }
                    } else {
                        Button("授权并连接") { memory.connectAppleCalendar() }
                    }
                } label: { Label("EventKit 权限", systemImage: "calendar") }

                if memory.settings.appleCalendarEnabled && !memory.appleCalendars.isEmpty {
                    LabeledContent {
                        Picker("", selection: calendarIdBinding) {
                            ForEach(memory.appleCalendars) { cal in Text(cal.title).tag(cal.id) }
                        }
                        .labelsHidden().frame(width: 200)
                    } label: { Label("目标日历", systemImage: "list.bullet") }

                    LabeledContent {
                        Toggle("", isOn: binding(\.appleCalendarAuto)).labelsHidden()
                    } label: { Label("总结后自动写入日历", systemImage: "sparkles") }
                }
            }
        }
    }

    private var toolsSection: some View {
        Section("自检与数据管理") {
            HStack(spacing: 10) {
                Button(memory.isBusy ? "执行中…" : "图文 + OCR 自检") { memory.runProbe() }
                    .disabled(memory.isBusy)
                Button("释放模型") { memory.unloadModel() }
                    .disabled(memory.isBusy)
                Spacer()
                Button("导出 Markdown…") { memory.exportMarkdownToDisk() }
                Button("清空历史", role: .destructive) { confirmClear = true }
                    .disabled(memory.isBusy)
            }
            if let probe = memory.probeResult {
                Text(probe).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let err = memory.lastError {
                Text(err).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<Settings, T>) -> Binding<T> {
        Binding(
            get: { memory.settings[keyPath: keyPath] },
            set: { value in memory.updateSettings { $0[keyPath: keyPath] = value } }
        )
    }

    private var calendarIdBinding: Binding<String> {
        Binding(
            get: { memory.settings.appleCalendarId },
            set: { newId in
                let title = memory.appleCalendars.first(where: { $0.id == newId })?.title ?? ""
                memory.updateSettings { $0.appleCalendarId = newId; $0.appleCalendarName = title }
            }
        )
    }

    private func commitPort() {
        guard !memory.settings.portLocked, let val = Int(portText), (1024...65535).contains(val) else {
            portText = String(memory.settings.apiPort)
            return
        }
        memory.updateSettings { $0.apiPort = val }
    }

    private func toggleCategory(_ cat: SensitiveCategory) {
        memory.updateSettings { s in
            if s.sensitiveCategories.contains(cat) { s.sensitiveCategories.removeAll { $0 == cat } }
            else { s.sensitiveCategories.append(cat) }
        }
    }

    private func addRuleTag() {
        let clean = newRuleTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        memory.updateSettings { s in
            var tags = s.customRuleTags
            tags.append(clean)
            s.setCustomRuleTags(tags)
        }
        newRuleTag = ""
    }

    private func removeRuleTag(_ tag: String) {
        memory.updateSettings { s in
            var tags = s.customRuleTags
            tags.removeAll { $0 == tag }
            s.setCustomRuleTags(tags)
        }
    }
}

private struct FlowTagLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 420
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for sub in subviews {
            let sz = sub.sizeThatFits(.unspecified)
            if x + sz.width > maxW, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
        return CGSize(width: maxW, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for sub in subviews {
            let sz = sub.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}
