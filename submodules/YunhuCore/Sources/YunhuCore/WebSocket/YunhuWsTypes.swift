import Foundation
import SwiftSignalKit

/// 云湖 WebSocket 命令字符串。来源: full.proto 注释 + 交接文档 §3.3。
public enum YunhuWsCmd {
    /// 客户端 -> 服务端: 登录(JSON)。
    public static let login = "login"
    /// 客户端 -> 服务端: 心跳(JSON,30s 一次)。
    public static let heartbeat = "heartbeat"
    /// 服务端 -> 客户端: 心跳响应。
    public static let heartbeatAck = "heartbeat_ack"

    /// 推送: 新消息 / 编辑消息(payload 均为 PushMessage,部分字段缺失区分)。
    public static let pushMessage = "push_message"
    public static let editMessage = "edit_message"
    /// 流式消息追加(StreamMessage)。
    public static let streamMessage = "stream_message"
    /// 草稿同步(MsgInput)。
    public static let draftInput = "draft_input"
    /// 有人邀请我(InviteApplyResponse)。
    public static let inviteApply = "invite_apply"
    /// 语音通话挂断(LiveMessage)。
    public static let liveVideoUserHangUp = "live_video_user_hang_up"
    /// 机器人看板更新推送(BotBoardMessage)。
    public static let botBoardMessage = "bot_board_message"
}

/// WebSocket 连接状态。
public enum YunhuWsState: Equatable {
    case disconnected
    case connecting
    case loggingIn
    case connected
    case reconnecting(afterDelay: TimeInterval)
}

// MARK: - JSON 控制帧

/// login 帧(连接后首帧,JSON)。platform 仅接受 YunhuPlatform 的 7 个值(大小写敏感)。
struct YunhuWsLoginFrame: Encodable {
    struct LoginData: Encodable {
        let userId: String
        let token: String
        let platform: String
        let deviceId: String
    }
    let seq: String
    let cmd: String
    let data: LoginData

    static func make(userId: String, token: String, platform: YunhuPlatform, deviceId: String, seq: String) -> YunhuWsLoginFrame {
        return YunhuWsLoginFrame(seq: seq, cmd: YunhuWsCmd.login, data: LoginData(userId: userId, token: token, platform: platform.rawValue, deviceId: deviceId))
    }
}

/// heartbeat 帧(JSON)。
struct YunhuWsHeartbeatFrame: Encodable {
    let seq: String
    let cmd: String

    static func make(seq: String) -> YunhuWsHeartbeatFrame {
        return YunhuWsHeartbeatFrame(seq: seq, cmd: YunhuWsCmd.heartbeat)
    }
}

/// 递增的请求序列号(字符串化),用于匹配控制帧请求/响应。
final class YunhuWsSeq {
    private let atomic = Atomic<Int>(value: 0)

    func next() -> String {
        return String(self.atomic.modify { $0 &+ 1 })
    }
}
