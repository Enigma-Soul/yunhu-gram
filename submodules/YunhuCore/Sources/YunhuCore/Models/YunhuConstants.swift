import Foundation

// 云湖后端协议常量。来源: yhchatAPI 文档 (交接文档 §3.1)。

public enum YunhuConstants {
    /// HTTP API 基础域名。
    public static let httpBaseURL = URL(string: "https://chat-go.jwzhd.com")!

    /// WebSocket 推送地址。
    public static let webSocketURL = URL(string: "wss://chat-ws-go.jwzhd.com/ws")!

    /// 鉴权请求头名: 登录拿到 token 后,后续请求带 `token` 头。
    public static let tokenHeader = "token"

    /// 媒体下载 Referer。部分媒体路由(chat-file.* / chat-img* / chat-video1.* / chat-audio1.*)
    /// 缺少该 Referer 会返回 403。
    public static let mediaReferer = "http://myapp.jwznb.com"

    /// WebSocket 心跳间隔(秒)。文档要求 30s 一次,收到 heartbeat_ack 视为存活。
    public static let heartbeatInterval: TimeInterval = 30.0

    /// 心跳超时: 发出心跳后多久没收到 ack 即视为断线。
    public static let heartbeatTimeout: TimeInterval = 15.0

    /// 重连基础退避(秒),实际退避会指数增长并加上抖动。
    public static let reconnectBaseDelay: TimeInterval = 1.0

    /// 重连最大退避上限(秒)。
    public static let reconnectMaxDelay: TimeInterval = 30.0
}

/// 云湖 WebSocket 登录/心跳使用的 platform 值(大小写敏感)。
/// 仅这 7 个值被服务端接受。
public enum YunhuPlatform: String, Codable {
    case windows
    case macos
    case android
    case linux
    case ios
    case fuchsia
    case web = "Web"
}
