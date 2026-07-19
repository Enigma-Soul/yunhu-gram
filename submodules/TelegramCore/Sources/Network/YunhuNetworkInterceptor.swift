import Foundation
import TelegramApi
import MtProtoKit
import SwiftSignalKit
import Postbox
import YunhuCore

// 云湖网络拦截层:在 Network.request 入口按 FunctionDescription.name 分发到云湖 HTTP API。
// 云湖覆盖的 API 走云湖路径,把响应转成对应的 Api.* 类型返回;未覆盖的返回 nil 交回 MTProto。
//
// 这是阶段 B 的核心:UI/State manager/View tracker 全部保留原样,只是数据源从 MTProto
// 换成云湖 HTTP + WebSocket。UI 完全不动。

/// 拦截结果:云湖覆盖该 API 时返回 .handled(携带 Signal),否则 .passthrough 走 MTProto。
enum YunhuInterceptResult<T> {
    case handled(Signal<T, MTRpcError>)
    case passthrough
}

/// 主拦截入口。按 API name 分发。
func interceptWithYunhu<T>(_ data: (FunctionDescription, Buffer, DeserializeFunctionResponse<T>)) -> YunhuInterceptResult<T> {
    guard let core = yunhuCore() else {
        return .passthrough
    }
    let name = data.0.name

    switch name {
    case "messages.getDialogs":
        YunhuLog.log("[yunhu] intercept: messages.getDialogs")
        if let signal = yunhuGetDialogs(core: core, parser: data.2) {
            return .handled(signal)
        }
        return .passthrough
    case "messages.getHistory":
        YunhuLog.log("[yunhu] intercept: messages.getHistory")
        if let signal = yunhuGetHistory(core: core, parameters: data.0.parameters, parser: data.2) {
            return .handled(signal)
        }
        return .passthrough
    case "messages.sendMessage":
        YunhuLog.log("[yunhu] intercept: messages.sendMessage")
        if let signal = yunhuSendMessage(core: core, parameters: data.0.parameters, parser: data.2) {
            return .handled(signal)
        }
        return .passthrough
    case "updates.getState":
        if let signal = yunhuEmptyUpdatesState(parser: data.2) {
            return .handled(signal)
        }
        return .passthrough
    case "updates.getDifference":
        if let signal = yunhuEmptyUpdatesDifference(parser: data.2) {
            return .handled(signal)
        }
        return .passthrough
    case "account.updateStatus":
        if let signal = yunhuBoolTrue(parser: data.2) {
            return .handled(signal)
        }
        return .passthrough
    case "messages.readHistory":
        if let signal = yunhuReadHistory(core: core, parameters: data.0.parameters, parser: data.2) {
            return .handled(signal)
        }
        return .passthrough
    case "messages.getPinnedDialogs":
        // 空 pinned dialogs,避免 fetchChatList 卡在 MTProto。
        if let signal = yunhuEmptyPinnedDialogs(parser: data.2) {
            return .handled(signal)
        }
        return .passthrough
    case "messages.getDialogFilters":
        // 云湖无文件夹概念。返回空 filter 列表,避免 Telegram 默认创建 Archive folder
        // 把所有会话折叠进去并反复提示 "This is Your Archive"。
        if let signal = yunhuEmptyDialogFilters(parser: data.2) {
            return .handled(signal)
        }
        return .passthrough
    default:
        // 云湖未覆盖的 API 暂时走 MTProto 原路径(会连不上 datacenter 但不崩)。
        // 阶段 B-2 逐步补拦截后改为快速失败。
        return .passthrough
    }
}

// MARK: - 参数提取工具

func paramInt64(_ parameters: [(String, ConstructorParameterDescription)], _ key: String) -> Int64? {
    for (name, desc) in parameters {
        if name == key, let value = desc.value as? Int64 {
            return value
        }
        if name == key, let value = desc.value as? Int32 {
            return Int64(value)
        }
    }
    return nil
}

func paramString(_ parameters: [(String, ConstructorParameterDescription)], _ key: String) -> String? {
    for (name, desc) in parameters {
        if name == key, let value = desc.value as? String {
            return value
        }
    }
    return nil
}

/// 从 parameters 取 InputPeer 并解析出 PeerId。
/// InputPeer 已是 Api.InputPeer 枚举,ConstructorParameterDescription.value 存的就是它。
func paramInputPeerId(_ parameters: [(String, ConstructorParameterDescription)], _ key: String) -> PeerId? {
    for (name, desc) in parameters {
        if name == key {
            if let peer = desc.value as? Api.InputPeer {
                return yunhuPeerIdFromInputPeer(peer)
            }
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

// MARK: - 空 Api 响应(避免 state manager 卡在等待)

func yunhuEmptyUpdatesState<T>(parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    let state = Api.updates.State.Cons_state(pts: 0, qts: 0, date: 0, seq: 0, unreadCount: 0)
    return yunhuBox(Api.updates.State.state(state), parser: parser)
}

func yunhuEmptyUpdatesDifference<T>(parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    let empty = Api.updates.Difference.Cons_differenceEmpty(date: 0, seq: 0)
    return yunhuBox(Api.updates.Difference.differenceEmpty(empty), parser: parser)
}

func yunhuBoolTrue<T>(parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    return yunhuBox(Api.Bool.boolTrue, parser: parser)
}

/// messages.getPinnedDialogs -> 空 PeerDialogs(无置顶会话)。
func yunhuEmptyPinnedDialogs<T>(parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    let emptyState = Api.updates.State.Cons_state(pts: 0, qts: 0, date: 0, seq: 0, unreadCount: 0)
    let result = Api.messages.PeerDialogs.peerDialogs(Api.messages.PeerDialogs.Cons_peerDialogs(
        dialogs: [],
        messages: [],
        chats: [],
        users: [],
        state: Api.updates.State.state(emptyState)
    ))
    return yunhuBox(result, parser: parser)
}

/// messages.getDialogFilters -> 空 filter 列表(云湖无文件夹概念)。
func yunhuEmptyDialogFilters<T>(parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    return yunhuBox(Api.messages.DialogFilters.dialogFilters(Api.messages.DialogFilters.Cons_dialogFilters(flags: 0, filters: [])), parser: parser)
}

/// 把一个 Api 值装进 Signal。T 就是 Api 类型本身,靠 as? T 做类型检查。
func yunhuBox<T>(_ value: Any, parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    if let typed = value as? T {
        return .single(typed)
    }
    return nil
}
