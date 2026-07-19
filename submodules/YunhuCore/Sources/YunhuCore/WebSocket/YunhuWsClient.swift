import Foundation
import SwiftProtobuf
import SwiftSignalKit

/// 已解码的云湖 WebSocket 帧。推送均为 protobuf `WsWrapper`,按 `info.cmd` 分发到具体消息。
public enum YunhuWsFrame: Equatable {
    /// 新消息(push_message)或编辑消息(edit_message),payload 均为 PushMessage(编辑时部分字段缺失)。
    case pushMessage(Yh_PushMessage)
    case editMessage(Yh_PushMessage)
    /// 流式消息追加(stream_message)。
    case streamMessage(Yh_StreamMessage)
    /// 草稿同步(draft_input)。
    case draftInput(Yh_MsgInput)
    /// 有人邀请我(invite_apply)。
    case inviteApply(Yh_InviteApplyResponse)
    /// 语音通话挂断(live_video_user_hang_up)。
    case liveVideoUserHangUp(Yh_LiveMessage)
    /// 机器人看板更新推送(bot_board_message)。
    case botBoardMessage(Yh_BotBoardMessage)
    /// 心跳响应。
    case heartbeatAck
    /// 登录响应(若服务端以 JSON 形式回送)。
    case loginAck(success: Bool)
    /// 未知 cmd,保留原始 Any 便于排查。
    case unknown(cmd: String, typeURL: String, value: Data)
}

/// WebSocket 连接配置。登录帧需要 userId/token/platform/deviceId 四元组。
public struct YunhuWsConfig {
    public let userId: String
    public let token: String
    public let platform: YunhuPlatform
    public let deviceId: String

    public init(userId: String, token: String, platform: YunhuPlatform = .ios, deviceId: String) {
        self.userId = userId
        self.token = token
        self.platform = platform
        self.deviceId = deviceId
    }
}

/// 云湖 WebSocket 客户端。
///
/// 连接 `wss://chat-ws-go.jwzhd.com/ws` 后:发送 JSON login 帧 -> 启动 30s 心跳 ->
/// 循环接收二进制 `WsWrapper`,按 `info.cmd` 解码并经 `frames` 分发。断线自动指数退避重连。
/// 状态变更经 `state` 分发。一个实例对应一个已登录账号。
public final class YunhuWsClient {
    private let url: URL
    private let session: URLSession
    private let queue = DispatchQueue(label: "yunhu.ws", qos: .userInitiated)

    private let configAtomic = Atomic<YunhuWsConfig?>(value: nil)
    private let statePipe = ValuePipe<YunhuWsState>()
    private let framePipe = ValuePipe<YunhuWsFrame>()

    private var socketTask: URLSessionWebSocketTask?
    private var heartbeatTimer: DispatchSourceTimer?
    private var heartbeatAckPending = false
    private var receiveDisposable: Disposable?
    private var shouldReconnect = false
    private var reconnectAttempt = 0
    private let seq = YunhuWsSeq()

    public init(url: URL = YunhuConstants.webSocketURL, session: URLSession? = nil) {
        self.url = url
        self.session = session ?? URLSession(configuration: .default)
    }

    /// 帧流(已解码的推送)。调用方订阅后获取所有推送帧。
    public func frames() -> Signal<YunhuWsFrame, NoError> {
        return self.framePipe.signal()
    }

    /// 连接状态流。
    public func state() -> Signal<YunhuWsState, NoError> {
        return self.statePipe.signal()
    }

    /// 设置登录凭据并开始连接。token/userId 由 `YunhuAuth` 登录成功后注入。
    public func start(config: YunhuWsConfig) {
        self.configAtomic.swap(config)
        self.shouldReconnect = true
        self.reconnectAttempt = 0
        self.connect()
    }

    /// 更新凭据(如 token 刷新),若已连接则重连以应用新 login 帧。
    public func update(config: YunhuWsConfig) {
        self.configAtomic.swap(config)
        if self.socketTask != nil {
            self.reconnect()
        }
    }

    /// 停止连接,不再自动重连。
    public func stop() {
        self.shouldReconnect = false
        self.teardown()
        self.emitState(.disconnected)
    }

    // MARK: - Connect / Login / Heartbeat

    private func connect() {
        guard let config = self.configAtomic.with({ $0 }) else {
            return
        }
        self.emitState(self.reconnectAttempt == 0 ? .connecting : .reconnecting(afterDelay: 0))

        var request = URLRequest(url: self.url)
        request.setValue(config.token, forHTTPHeaderField: YunhuConstants.tokenHeader)
        let task = self.session.webSocketTask(with: request)
        self.socketTask = task
        task.resume()

        // 连接建立后发送 login 帧。
        let loginFrame = YunhuWsLoginFrame.make(
            userId: config.userId,
            token: config.token,
            platform: config.platform,
            deviceId: config.deviceId,
            seq: self.seq.next()
        )
        self.sendJSON(loginFrame)
        self.emitState(.loggingIn)
        YunhuLog.log("WS connecting, sent login frame userId=\(config.userId)")

        // 登录后短暂等待即视为已连接(服务端未定义显式 login_ack);
        // 后续真正存活由 heartbeat_ack 验证。
        self.queue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self = self, self.socketTask != nil else { return }
            self.emitState(.connected)
            self.startHeartbeat()
            self.startReceiveLoop()
        }
    }

    private func startHeartbeat() {
        self.heartbeatTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: self.queue)
        timer.schedule(deadline: .now() + YunhuConstants.heartbeatInterval, repeating: YunhuConstants.heartbeatInterval)
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            if self.heartbeatAckPending {
                // 上一轮心跳未收到 ack,视为断线。
                YunhuLog.error("WS heartbeat timeout, reconnecting")
                self.reconnect()
                return
            }
            self.heartbeatAckPending = true
            self.sendJSON(YunhuWsHeartbeatFrame.make(seq: self.seq.next()))
        }
        timer.resume()
        self.heartbeatTimer = timer
    }

    private func startReceiveLoop() {
        guard let task = self.socketTask else { return }
        task.receive { [weak self] result in
            guard let self = self else { return }
            switch result {
            case let .success(message):
                switch message {
                case let .data(data):
                    self.handleBinary(data)
                case let .string(text):
                    self.handleText(text)
                @unknown default:
                    break
                }
                // 继续接收下一帧。
                self.startReceiveLoop()
            case .failure:
                self.reconnect()
            }
        }
    }

    // MARK: - Frame decode

    private func handleBinary(_ data: Data) {
        let wrapper: Yh_WsWrapper
        do {
            wrapper = try Yh_WsWrapper(serializedBytes: data)
        } catch {
            YunhuLog.error("WS binary decode failed, \(data.count) bytes dropped")
            return
        }
        let cmd = wrapper.info.cmd
        let any = wrapper.data
        // 直接从 Any.value 反序列化内层消息,绕过 typeURL(文档对其格式标注不确定)。
        switch cmd {
        case YunhuWsCmd.pushMessage:
            if let m = try? Yh_PushMessage(serializedBytes: any.value) {
                YunhuLog.log("WS frame push_message chatID=\(m.chatID) seq=\(m.msgSeq)")
                self.framePipe.putNext(.pushMessage(m))
            }
        case YunhuWsCmd.editMessage:
            if let m = try? Yh_PushMessage(serializedBytes: any.value) {
                self.framePipe.putNext(.editMessage(m))
            }
        case YunhuWsCmd.streamMessage:
            if let m = try? Yh_StreamMessage(serializedBytes: any.value) {
                self.framePipe.putNext(.streamMessage(m))
            }
        case YunhuWsCmd.draftInput:
            if let m = try? Yh_MsgInput(serializedBytes: any.value) {
                self.framePipe.putNext(.draftInput(m))
            }
        case YunhuWsCmd.inviteApply:
            if let m = try? Yh_InviteApplyResponse(serializedBytes: any.value) {
                self.framePipe.putNext(.inviteApply(m))
            }
        case YunhuWsCmd.liveVideoUserHangUp:
            if let m = try? Yh_LiveMessage(serializedBytes: any.value) {
                self.framePipe.putNext(.liveVideoUserHangUp(m))
            }
        case YunhuWsCmd.botBoardMessage:
            if let m = try? Yh_BotBoardMessage(serializedBytes: any.value) {
                self.framePipe.putNext(.botBoardMessage(m))
            }
        case YunhuWsCmd.heartbeatAck:
            self.heartbeatAckPending = false
            self.framePipe.putNext(.heartbeatAck)
        default:
            YunhuLog.log("WS frame unknown cmd=\(cmd)")
            self.framePipe.putNext(.unknown(cmd: cmd, typeURL: any.typeURL, value: any.value))
        }
    }

    private func handleText(_ text: String) {
        // 服务端可能以 JSON 形式回送 login 响应 / heartbeat_ack。尽力解析 cmd。
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        let cmd = (json["cmd"] as? String) ?? ""
        switch cmd {
        case YunhuWsCmd.heartbeatAck:
            self.heartbeatAckPending = false
            self.framePipe.putNext(.heartbeatAck)
        case YunhuWsCmd.login:
            let success = (json["code"] as? Int).map { $0 == 1 } ?? true
            self.framePipe.putNext(.loginAck(success: success))
        default:
            break
        }
    }

    // MARK: - Reconnect

    private func reconnect() {
        self.teardown()
        guard self.shouldReconnect else { return }
        self.reconnectAttempt += 1
        let delay = self.backoffDelay(for: self.reconnectAttempt)
        YunhuLog.log("WS reconnect attempt #\(self.reconnectAttempt) after \(String(format: "%.1f", delay))s")
        self.emitState(.reconnecting(afterDelay: delay))
        self.queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, self.shouldReconnect else { return }
            self.connect()
        }
    }

    private func backoffDelay(for attempt: Int) -> TimeInterval {
        let exp = YunhuConstants.reconnectBaseDelay * pow(2.0, Double(min(attempt, 5)))
        let capped = min(exp, YunhuConstants.reconnectMaxDelay)
        // 抖动: 0..50% of delay。
        let jitter = capped * Double.random(in: 0...0.5)
        return capped + jitter
    }

    private func teardown() {
        self.heartbeatTimer?.cancel()
        self.heartbeatTimer = nil
        self.heartbeatAckPending = false
        self.socketTask?.cancel(with: .goingAway, reason: nil)
        self.socketTask = nil
    }

    // MARK: - Send helpers

    private func sendJSON<T: Encodable>(_ frame: T) {
        guard let task = self.socketTask else { return }
        guard let data = try? JSONEncoder().encode(frame),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        task.send(.string(text)) { _ in }
    }

    private func emitState(_ state: YunhuWsState) {
        self.statePipe.putNext(state)
    }
}
