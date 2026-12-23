import AppKit

extension MemoryEngine {
    func performPhoneCheck(isManual: Bool) async {
        if #available(macOS 27.3, *) { (phoneActivity as? PhoneLiveActivity)?.showCheck() }
        phoneCheckStatus = .checking("正在启动查手机…")
        defer {
            if #available(macOS 27.3, *) { (phoneActivity as? PhoneLiveActivity)?.dismiss() }
            isCheckingPhone = false
            resetNextPhoneCheck()
        }
        do {
            let outcome = try await WeChatPhoneChecker.runCheck(
                settings: settings, store: store, isManualRun: isManual
            ) { [weak self] step in
                Task { @MainActor in
                    guard let self, self.isCheckingPhone, case .checking = self.phoneCheckStatus else { return }
                    self.phoneCheckStatus = .checking(step)
                    if #available(macOS 27.3, *) { (self.phoneActivity as? PhoneLiveActivity)?.showCheck(step) }
                }
            }
            let hm = Self.hmString(outcome.checkedAt)
            let added = ingestPayloads(outcome.payloads, filterCopyEcho: false)
            if added > 0 {
                phoneCheckStatus = .updated(added, hm)
                flashToast("查手机捕获 \(added) 个微信会话更新")
                if settings.phoneCheckAutoSummarize && !isBusy {
                    activeSummaryTask = Task { await performSummary() }
                }
            } else {
                phoneCheckStatus = .upToDate(hm)
                if isManual { flashToast("微信暂无新消息更新") }
            }
        } catch is CancellationError {
            phoneCheckStatus = .idle
        } catch PhoneMirrorError.macLocked where !isManual {
            phoneCheckStatus = .idle
        } catch {
            phoneCheckStatus = .error(error.localizedDescription)
            if isManual { lastError = error.localizedDescription }
        }
    }
}
