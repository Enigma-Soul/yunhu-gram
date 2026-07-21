import Foundation
import TelegramApi
import MtProtoKit
import SwiftSignalKit
import Postbox
import YunhuCore

// 云湖网络拦截层:在 Network.request 入口按 FunctionDescription.name 分发到云湖 HTTP API。
// 云湖覆盖的 API 走云湖路径,把响应转成对应的 Api.* 类型返回;未覆盖的返回 nil,
// 由 Network 层记 would crash 并快速失败(单路径,不回退 MTProto)。
//
// 阶段 B 核心:UI/State manager/View tracker 全保留原样,只换数据源。

/// 主拦截入口。按 API name 分发,云湖覆盖则返回 Signal,否则返回 nil(由 Network 层记 would crash)。
func interceptWithYunhu<T>(_ data: (FunctionDescription, Buffer, DeserializeFunctionResponse<T>)) -> Signal<T, MTRpcError>? {
    guard yunhuCore() != nil else {
        return nil
    }
    let name = data.0.name
    let parser = data.2

    switch name {
    case "messages.getDialogs":
        YunhuLog.log("intercept: messages.getDialogs")
        return yunhuGetDialogs(parser: parser)
    case "messages.getHistory":
        YunhuLog.log("intercept: messages.getHistory")
        return yunhuGetHistory(parameters: data.0.parameters, parser: parser)
    case "messages.sendMessage":
        YunhuLog.log("intercept: messages.sendMessage")
        return yunhuSendMessage(parameters: data.0.parameters, parser: parser)
    case "messages.readHistory":
        YunhuLog.log("intercept: messages.readHistory")
        return yunhuReadHistory(parameters: data.0.parameters, parser: parser)
    case "updates.getState":
        return yunhuBox(Api.updates.State.state(Api.updates.State.Cons_state(pts: 0, qts: 0, date: 0, seq: 0, unreadCount: 0)), parser: parser)
    case "updates.getDifference":
        return yunhuBox(Api.updates.Difference.differenceEmpty(Api.updates.Difference.Cons_differenceEmpty(date: 0, seq: 0)), parser: parser)
    case "account.updateStatus":
        return yunhuBox(Api.Bool.boolTrue, parser: parser)
    case "messages.getPinnedDialogs":
        // 空 pinned dialogs,避免 fetchChatList 卡在 MTProto。
        let state = Api.updates.State.Cons_state(pts: 0, qts: 0, date: 0, seq: 0, unreadCount: 0)
        return yunhuBox(Api.messages.PeerDialogs.peerDialogs(Api.messages.PeerDialogs.Cons_peerDialogs(dialogs: [], messages: [], chats: [], users: [], state: Api.updates.State.state(state))), parser: parser)
    case "messages.getDialogFilters":
        // 云湖无文件夹概念。返回空 filter 列表,避免 Telegram 默认创建 Archive folder
        // 把所有会话折叠进去并反复提示 "This is Your Archive"。
        return yunhuBox(Api.messages.DialogFilters.dialogFilters(Api.messages.DialogFilters.Cons_dialogFilters(flags: 0, filters: [])), parser: parser)
    case "help.getConfig":
        // 返回最小合法 Config,让 app 启动初始化通过(ManagedConfigurationUpdates 消费)。
        // 云湖无 dc 概念,dcOptions 空;各限制用 Telegram 默认值。
        // 参数多,拆成局部变量避免编译器 type-check 超时。
        let config = Api.Config.Cons_config(
            flags: 0, date: 0, expires: 0, testMode: .boolFalse, thisDc: 1,
            dcOptions: [], dcTxtDomainName: "",
            chatSizeMax: 200, megagroupSizeMax: 200000, forwardedCountMax: 100,
            onlineUpdatePeriodMs: 120000, offlineBlurTimeoutMs: 5000, offlineIdleTimeoutMs: 30000,
            onlineCloudTimeoutMs: 300000, notifyCloudDelayMs: 30000, notifyDefaultDelayMs: 1500,
            pushChatPeriodMs: 60000, pushChatLimit: 2, editTimeLimit: 172800,
            revokeTimeLimit: 2147483647, revokePmTimeLimit: 2147483647,
            ratingEDecay: 241920, stickersRecentLimit: 200, channelsReadMediaPeriod: 86400,
            tmpSessions: nil,
            callReceiveTimeoutMs: 30000, callRingTimeoutMs: 90000,
            callConnectTimeoutMs: 30000, callPacketTimeoutMs: 10000,
            meUrlPrefix: "https://t.me/", autoupdateUrlPrefix: nil,
            gifSearchUsername: nil, venueSearchUsername: nil,
            imgSearchUsername: nil, staticMapsProvider: nil,
            captionLengthMax: 1024, messageLengthMax: 4096, webfileDcId: 1,
            suggestedLangCode: nil, langPackVersion: nil, baseLangPackVersion: nil,
            reactionsDefault: nil, autologinToken: nil
        )
        return yunhuBox(Api.Config.config(config), parser: parser)
    case "messages.getDefaultHistoryTTL":
        // 云湖无消息自动销毁,返回 period=0(永久)。
        return yunhuBox(Api.DefaultHistoryTTL.defaultHistoryTTL(Api.DefaultHistoryTTL.Cons_defaultHistoryTTL(period: 0)), parser: parser)
    default:
        return nil
    }
}

// MARK: - 参数提取工具

func paramInt64(_ parameters: [(String, ConstructorParameterDescription)], _ key: String) -> Int64? {
    for (name, desc) in parameters where name == key {
        if let value = desc.value as? Int64 {
            return value
        }
        if let value = desc.value as? Int32 {
            return Int64(value)
        }
    }
    return nil
}

func paramString(_ parameters: [(String, ConstructorParameterDescription)], _ key: String) -> String? {
    for (name, desc) in parameters where name == key {
        if let value = desc.value as? String {
            return value
        }
    }
    return nil
}

/// 从 parameters 取 InputPeer 并解析出 PeerId。
/// InputPeer 已是 Api.InputPeer 枚举,ConstructorParameterDescription.value 存的就是它。
func paramInputPeerId(_ parameters: [(String, ConstructorParameterDescription)], _ key: String) -> PeerId? {
    for (name, desc) in parameters where name == key {
        if let peer = desc.value as? Api.InputPeer {
            return yunhuPeerIdFromInputPeer(peer)
        }
    }
    return nil
}

/// Api.InputPeer -> PeerId(云湖 chatId 就是 PeerId.id)。
func yunhuPeerIdFromInputPeer(_ peer: Api.InputPeer) -> PeerId? {
    switch peer {
    case .inputPeerUser(let data):
        return PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(data.userId))
    case .inputPeerChat(let data):
        return PeerId(namespace: Namespaces.Peer.CloudGroup, id: PeerId.Id._internalFromInt64Value(data.chatId))
    case .inputPeerChannel(let data):
        return PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(data.channelId))
    case .inputPeerSelf:
        // 自己的会话:用 yunhuCore session 的 userId。
        if let session = yunhuCore()?.auth.session {
            return yunhuPeerId(chatId: session.userId, chatType: .user)
        }
        return nil
    default:
        return nil
    }
}

// MARK: - PeerId 转换

/// 云湖 chatId(数字字符串) -> PeerId。
func yunhuPeerId(chatId: String, chatType: Yh_ChatType) -> PeerId {
    let id = yunhuUserIdToInt64(chatId)
    switch chatType {
    case .group:
        return PeerId(namespace: Namespaces.Peer.CloudGroup, id: PeerId.Id._internalFromInt64Value(id))
    default:
        return PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(id))
    }
}

// MARK: - Api 装箱

/// 把一个 Api 值装进 Signal。T 就是 Api 类型本身,靠 as? T 做类型检查。
/// 类型不匹配返回 nil(调用方记 would crash)。
func yunhuBox<T>(_ value: Any, parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    guard let typed = value as? T else {
        YunhuLog.error("yunhuBox: type mismatch, expected \(T.self)")
        return nil
    }
    return .single(typed)
}
