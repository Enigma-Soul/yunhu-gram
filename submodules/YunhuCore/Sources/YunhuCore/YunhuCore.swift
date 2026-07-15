import Foundation
import SwiftSignalKit

/// 云湖后端 SDK 顶层入口。
///
/// 一个 `YunhuCore` 实例对应一个云湖账号,聚合 HTTP 客户端、WebSocket 推送、
/// 鉴权与各资源 API(user/msg/conversation/friend/group/file)。
///
/// 典型用法:
/// ```
/// let core = YunhuCore(store: myKeychainStore)
/// // 登录(成功后自动启动 WS 推送):
/// (core.auth.loginWithVerificationCode(...)).start(next: { session in ... })
/// // 监听推送:
/// core.ws.frames().start(next: { frame in ... })
/// // 恢复已存会话:
/// core.auth.restoreSession().start(...)
/// ```
public final class YunhuCore {
    /// 共享 HTTP 客户端(注入 token、带 Referer 下载)。
    public let httpClient: YunhuHttpClient
    /// 鉴权与账号管理。
    public let auth: YunhuAuth
    /// WebSocket 推送客户端。
    public let ws: YunhuWsClient

    public let message: YunhuMessageApi
    public let conversation: YunhuConversationApi
    public let friend: YunhuFriendApi
    public let group: YunhuGroupApi
    public let file: YunhuFileApi

    private var wsStarted = false

    public init(store: YunhuSessionStore, httpClient: YunhuHttpClient? = nil, wsClient: YunhuWsClient? = nil) {
        let httpClient = httpClient ?? YunhuHttpClient()
        self.httpClient = httpClient
        self.auth = YunhuAuth(httpClient: httpClient, store: store)
        self.ws = wsClient ?? YunhuWsClient()
        self.message = YunhuMessageApi(httpClient: httpClient)
        self.conversation = YunhuConversationApi(httpClient: httpClient)
        self.friend = YunhuFriendApi(httpClient: httpClient)
        self.group = YunhuGroupApi(httpClient: httpClient)
        self.file = YunhuFileApi(httpClient: httpClient)

        // 若构造时已有存会话,自动恢复 token 并启动 WS。
        if let session = self.auth.session {
            self.startWebSocket(with: session)
        }
    }

    /// 登录成功后启动 WebSocket(用会话凭据建立 login 帧)。
    /// 通常由 `auth.loginWithVerificationCode` / `restoreSession` 的调用方在拿到 session 后调用;
    /// 若构造时已有会话则已在 init 中启动。
    public func startWebSocket(with session: YunhuSession) {
        guard !self.wsStarted else { return }
        self.wsStarted = true
        let config = YunhuWsConfig(
            userId: session.userId,
            token: session.token,
            platform: session.platform,
            deviceId: session.deviceId
        )
        self.ws.start(config: config)
    }

    /// 停止 WebSocket(登出时调用)。
    public func stopWebSocket() {
        self.wsStarted = false
        self.ws.stop()
    }
}
