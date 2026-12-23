import ActivityKit

/// Only expose a fixed progress label to the system, never OCR or conversation names.
@available(macOS 27.3, *)
public struct PhoneCheckActivityAttributes: ActivityAttributes {
    public enum ContentState: String, Codable, Hashable, Sendable {
        case connecting, scanning, reading, history, returning

        public var detail: String {
            switch self {
            case .connecting: "正在连接 iPhone 镜像"
            case .scanning: "正在检查微信会话列表"
            case .reading: "正在核对更新会话"
            case .history: "正在回看聊天记录"
            case .returning: "正在返回会话列表顶部"
            }
        }
    }

    public init() {}
}
