import Foundation
import TelegramApi
import MtProtoKit
import SwiftSignalKit
import Postbox
import YunhuCore

// 云湖会话列表 / 消息历史 / 发消息 / 已读的 Api.* 适配实现。
// 把云湖 HTTP 响应转成 TelegramCore 期望的 Api.messages.Dialogs / Api.messages.Messages /
// Api.Updates / Api.messages.AffectedMessages。

// MARK: - 会话列表 messages.getDialogs

func yunhuGetDialogs<T>(parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    guard let core = yunhuCore() else { return nil }
    // 未登录(token 未设置)时返回空列表,避免 conversation/list 报"无权查看"。
    // 启动阶段 postbox 可能有残留 AuthorizedAccountState,此时 yunhuCore 还没 token,
    // 不应拉会话;登录成功后 state manager 会重新触发拉取。
    guard core.httpClient.hasToken else {
        YunhuLog.log("getDialogs: no token, returning empty")
        return yunhuBox(.dialogs(Api.messages.Dialogs.Cons_dialogs(dialogs: [], messages: [], chats: [], users: [])) as Api.messages.Dialogs, parser: parser)
    }
    YunhuLog.log("getDialogs: fetching conversation list")
    return core.conversation.list()
    |> mapError { error -> MTRpcError in
        YunhuLog.error("getDialogs failed: \(error)")
        return MTRpcError(errorCode: 500, errorDescription: "YUNHU_DIALOGS_ERROR")
    }
    |> map { response -> Api.messages.Dialogs in
        YunhuLog.log("getDialogs: got \(response.data.count) conversations")
        return yunhuBuildDialogs(from: response)
    }
    |> yunhuCast(parser: parser)
}

/// 云湖会话列表 -> Api.messages.Dialogs.dialogs。
/// 会话列表无 msgSeq,用 sendTimestamp 作为 topMessage id(正 Int32,递增,不冲突)。
/// getHistory 首次返回最新消息,会覆盖此 topMessage。
func yunhuBuildDialogs(from response: Yh_ConversationListResponse) -> Api.messages.Dialogs {
    var dialogs: [Api.Dialog] = []
    var messages: [Api.Message] = []
    var users: [Api.User] = []
    var chats: [Api.Chat] = []
    var seenPeers = Set<PeerId>()

    for item in response.data {
        let peerId = yunhuPeerId(chatId: item.chatID, chatType: item.chatType)
        let topMessageId = Int32(truncatingIfNeeded: item.sendTimestamp & 0x7FFFFFFF)
        let timestamp = Int32(item.sendTimestamp)

        dialogs.append(.dialog(Api.Dialog.Cons_dialog(
            flags: 0,
            peer: yunhuApiPeer(peerId: peerId),
            topMessage: topMessageId,
            readInboxMaxId: 0,
            readOutboxMaxId: 0,
            unreadCount: item.unreadMsg,
            unreadMentionsCount: 0,
            unreadReactionsCount: 0,
            unreadPollVotesCount: 0,
            notifySettings: .peerNotifySettings(Api.PeerNotifySettings.Cons_peerNotifySettings(flags: 0, showPreviews: nil, silent: nil, muteUntil: nil, iosSound: nil, androidSound: nil, otherSound: nil, storiesMuted: nil, storiesHideSender: nil, storiesIosSound: nil, storiesAndroidSound: nil, storiesOtherSound: nil)),
            pts: nil,
            draft: nil,
            folderId: nil,
            ttlPeriod: nil
        )))
        messages.append(.message(Api.Message.Cons_message(
            flags: 0, flags2: 0,
            id: topMessageId,
            fromId: nil, fromBoostsApplied: nil, fromRank: nil,
            peerId: yunhuApiPeer(peerId: peerId),
            savedPeerId: nil, fwdFrom: nil, viaBotId: nil, viaBusinessBotId: nil, guestchatViaFrom: nil, replyTo: nil,
            date: timestamp,
            message: item.chatContent,
            media: nil, replyMarkup: nil, entities: nil, views: nil, forwards: nil, replies: nil,
            editDate: nil, postAuthor: nil, groupedId: nil, reactions: nil, restrictionReason: nil,
            ttlPeriod: nil, quickReplyShortcutId: nil, effect: nil, factcheck: nil,
            reportDeliveryUntilDate: nil, paidMessageStars: nil, suggestedPost: nil, scheduleRepeatPeriod: nil,
            summaryFromLanguage: nil, richMessage: nil
        )))

        if seenPeers.insert(peerId).inserted {
            switch item.chatType {
            case .group:
                chats.append(yunhuApiChat(peerId: peerId, name: item.name, avatarURL: item.avatarURL))
            default:
                users.append(yunhuApiUser(peerId: peerId, name: item.name, phone: nil, avatarURL: item.avatarURL))
            }
        }
    }
    return .dialogs(Api.messages.Dialogs.Cons_dialogs(dialogs: dialogs, messages: messages, chats: chats, users: users))
}

// MARK: - 消息历史 messages.getHistory

/// msgSeq -> msgId(uuid) 缓存,翻页时用 offsetId(msgSeq) 反查 msgId 调云湖 list(msgId:)。
/// key 为 peerId 的 int64 值。进程内有效,重启后丢(重启后 postbox 也会重新拉首次)。
private let yunhuMsgIdCache = Atomic<[Int64: [UInt64: String]]>(value: [:])

func yunhuGetHistory<T>(parameters: [(String, ConstructorParameterDescription)], parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    guard let core = yunhuCore(), core.httpClient.hasToken else {
        return yunhuBox(.messages(Api.messages.Messages.Cons_messages(messages: [], topics: [], chats: [], users: [])) as Api.messages.Messages, parser: parser)
    }
    guard let peerId = paramInputPeerId(parameters, "peer") else {
        YunhuLog.error("getHistory: cannot parse peer")
        return nil
    }
    let limit = paramInt64(parameters, "limit") ?? 20
    let offsetId = paramInt64(parameters, "offsetId") ?? 0
    let chatId = String(peerId.id._internalGetInt64Value())
    let chatType = yunhuChatType(for: peerId)
    let peerKey = peerId.id._internalGetInt64Value()
    YunhuLog.log("getHistory chatId=\(chatId) type=\(chatType) offsetId=\(offsetId)")

    // 翻页逻辑:首次(offsetId>=10_000_000,是会话列表的 sendTimestamp;或 offsetId<=1)
    // 拉最新(msgId="");翻页(offsetId<10_000_000)从缓存查 msgSeq->msgId(uuid) 拉更旧,
    // 缓存未命中返回空停止翻页防死循环。
    // 阈值 10_000_000 区分 sendTimestamp(秒级,~1.7e9)与 msgSeq(从 1 递增)。
    // 注:单会话消息数超 1000 万后 msgSeq 可能越过阈值,此阈值方案失效。实际会话极少达到,
    // 真正根治需让 Telegram 用 msgSeq 作 topMessage(需改会话列表拉取后回填逻辑),暂缓。
    let isFirstPage = offsetId <= 1 || offsetId >= 10_000_000
    let msgIdForPagination: String
    if isFirstPage {
        msgIdForPagination = ""
    } else {
        guard let cached = yunhuMsgIdCache.with({ $0[peerKey]?[UInt64(offsetId)] }) else {
            YunhuLog.log("getHistory: msgId cache miss for seq=\(offsetId), returning empty")
            return yunhuBox(.messages(Api.messages.Messages.Cons_messages(messages: [], topics: [], chats: [], users: [])) as Api.messages.Messages, parser: parser)
        }
        msgIdForPagination = cached
    }

    return core.message.list(chatId: chatId, chatType: chatType, msgId: msgIdForPagination, count: UInt64(limit))
    |> mapError { error -> MTRpcError in
        YunhuLog.error("getHistory failed: \(error)")
        return MTRpcError(errorCode: 500, errorDescription: "YUNHU_HISTORY_ERROR")
    }
    |> map { response -> Api.messages.Messages in
        YunhuLog.log("getHistory: got \(response.data.count) messages")
        // 记录 msgSeq -> msgId 映射,供后续翻页用。
        _ = yunhuMsgIdCache.modify { cache in
            var updated = cache
            var peerMap = updated[peerKey] ?? [:]
            for item in response.data {
                peerMap[item.msgSeq] = item.msgID
            }
            updated[peerKey] = peerMap
            return updated
        }
        return yunhuBuildMessages(from: response, peerId: peerId, accountPeerId: yunhuAccountPeerId(core: core))
    }
    |> yunhuCast(parser: parser)
    |> `catch` { error -> Signal<T, MTRpcError> in
        // 云湖返回错误时给空消息列表,避免上层崩。
        YunhuLog.error("getHistory fallback to empty: \(error)")
        return yunhuBox(.messages(Api.messages.Messages.Cons_messages(messages: [], topics: [], chats: [], users: [])) as Api.messages.Messages, parser: parser) ?? .fail(error)
    }
}

/// PeerId namespace -> Yh_ChatType。
func yunhuChatType(for peerId: PeerId) -> Yh_ChatType {
    switch peerId.namespace {
    case Namespaces.Peer.CloudGroup:
        return .group
    default:
        return .user
    }
}

/// 当前账号的 PeerId(从 yunhuCore session 取)。
func yunhuAccountPeerId(core: YunhuCore) -> PeerId? {
    guard let session = core.auth.session else { return nil }
    return yunhuPeerId(chatId: session.userId, chatType: .user)
}

/// 云湖消息列表 -> Api.messages.Messages.messages。
/// 云湖消息降级:text/image 支持;其余类型(markdown/html/file/audio/sticker 等)
/// 暂显示占位文案,避免空气泡或源码刷屏。富文本渲染走 InstantPage V2(后续)。
func yunhuBuildMessages(from response: Yh_ListMsgResponse, peerId: PeerId, accountPeerId: PeerId?) -> Api.messages.Messages {
    var messages: [Api.Message] = []
    var users: [Api.User] = []
    var chats: [Api.Chat] = []
    var seenSenders = Set<PeerId>()

    for item in response.data {
        // 云湖 msgSeq 是有序序列号,用作 Telegram Message.id(必须正 Int32 且递增)。
        let msgIntId = Int32(truncatingIfNeeded: item.msgSeq & 0x7FFFFFFF)
        let safeMsgId = msgIntId == 0 ? 1 : msgIntId
        let senderPeerId = yunhuPeerId(chatId: item.sender.chatID, chatType: item.sender.chatType)
        // 用 senderPeerId == accountPeerId 判断 outgoing,不依赖云湖 direction 字段
        // (direction 可靠性待确认,见 §5.5;sender.chatID == 自己 userId 更可靠)。
        let isOutgoing = accountPeerId == senderPeerId
        let fromId: Api.Peer? = isOutgoing ? accountPeerId.map(yunhuApiPeer) : yunhuApiPeer(peerId: senderPeerId)
        let timestamp = Int32(item.sendTime / 1000)
        YunhuLog.log("msg seq=\(item.msgSeq) id=\(safeMsgId) outgoing=\(isOutgoing) dir=\(item.direction) type=\(item.contentType) text=\(item.content.text.prefix(30))")

        // 云湖消息降级:text/image 支持;其余类型(markdown/html/file/audio/sticker 等)
        // 暂显示占位文案,避免空气泡或源码刷屏。
        let media: Api.MessageMedia?
        var displayText = item.content.text
        switch item.contentType {
        case .text:
            media = nil
            if displayText.isEmpty { displayText = "[空消息]" }
        case .image:
            let imageURL = item.content.imageURL
            if !imageURL.isEmpty {
                media = .messageMediaPhoto(Api.MessageMedia.Cons_messageMediaPhoto(flags: 0, photo: yunhuApiPhoto(url: imageURL), ttlSeconds: nil, video: nil))
            } else {
                media = nil
                displayText = "[图片]"
            }
        default:
            media = nil
            displayText = "[暂不支持此消息类型]"
        }

        messages.append(.message(Api.Message.Cons_message(
            flags: 0, flags2: 0,
            id: safeMsgId,
            fromId: fromId, fromBoostsApplied: nil, fromRank: nil,
            peerId: yunhuApiPeer(peerId: peerId),
            savedPeerId: nil, fwdFrom: nil, viaBotId: nil, viaBusinessBotId: nil, guestchatViaFrom: nil, replyTo: nil,
            date: timestamp,
            message: displayText,
            media: media, replyMarkup: nil, entities: nil, views: nil, forwards: nil, replies: nil,
            editDate: nil, postAuthor: nil, groupedId: nil, reactions: nil, restrictionReason: nil,
            ttlPeriod: nil, quickReplyShortcutId: nil, effect: nil, factcheck: nil,
            reportDeliveryUntilDate: nil, paidMessageStars: nil, suggestedPost: nil, scheduleRepeatPeriod: nil,
            summaryFromLanguage: nil, richMessage: nil
        )))

        if seenSenders.insert(senderPeerId).inserted {
            if senderPeerId.namespace == Namespaces.Peer.CloudGroup {
                chats.append(yunhuApiChat(peerId: senderPeerId, name: item.sender.name, avatarURL: item.sender.avatarURL))
            } else {
                users.append(yunhuApiUser(peerId: senderPeerId, name: item.sender.name, phone: nil, avatarURL: item.sender.avatarURL))
            }
        }
    }
    return .messages(Api.messages.Messages.Cons_messages(messages: messages, topics: [], chats: chats, users: users))
}

// MARK: - 发消息 messages.sendMessage

func yunhuSendMessage<T>(parameters: [(String, ConstructorParameterDescription)], parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    guard let core = yunhuCore(), core.httpClient.hasToken else {
        return yunhuBox(.updates(Api.Updates.Cons_updates(updates: [], users: [], chats: [], date: 0, seq: 0)) as Api.Updates, parser: parser)
    }
    guard let peerId = paramInputPeerId(parameters, "peer"), let text = paramString(parameters, "message") else {
        YunhuLog.error("sendMessage: cannot parse peer/message")
        return nil
    }
    let chatId = String(peerId.id._internalGetInt64Value())
    let chatType = yunhuChatType(for: peerId)
    YunhuLog.log("sendMessage chatId=\(chatId) type=\(chatType) text=\(text.prefix(30))")

    return core.message.sendText(chatId: chatId, chatType: chatType, text: text)
    |> mapError { error -> MTRpcError in
        YunhuLog.error("sendMessage failed: \(error)")
        return MTRpcError(errorCode: 500, errorDescription: "YUNHU_SEND_ERROR")
    }
    |> map { _ -> Api.Updates in
        // 发送成功:返回空 Updates。PendingMessageManager 会把本地 pending 消息标记为已发送。
        return .updates(Api.Updates.Cons_updates(updates: [], users: [], chats: [], date: 0, seq: 0))
    }
    |> yunhuCast(parser: parser)
}

// MARK: - 已读 messages.readHistory

func yunhuReadHistory<T>(parameters: [(String, ConstructorParameterDescription)], parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    guard let core = yunhuCore() else { return nil }
    // 云湖按会话已读(无 maxId 概念),调 conversation.dismissNotification 清未读。
    // 未登录或 peer 解析失败时返回空 AffectedMessages,不阻断 UI。
    let affected = Api.messages.AffectedMessages.affectedMessages(Api.messages.AffectedMessages.Cons_affectedMessages(pts: 0, ptsCount: 0))
    guard core.httpClient.hasToken, let peerId = paramInputPeerId(parameters, "peer") else {
        return yunhuBox(affected, parser: parser)
    }
    let chatId = String(peerId.id._internalGetInt64Value())
    YunhuLog.log("readHistory chatId=\(chatId)")
    return core.conversation.dismissNotification(chatId: chatId)
    |> mapError { error -> MTRpcError in
        YunhuLog.error("readHistory failed: \(error)")
        return MTRpcError(errorCode: 500, errorDescription: "YUNHU_READ_ERROR")
    }
    |> map { _ -> Api.messages.AffectedMessages in
        return affected
    }
    |> yunhuCast(parser: parser)
}

// MARK: - Api 类型构造辅助

/// PeerId -> Api.Peer
func yunhuApiPeer(peerId: PeerId) -> Api.Peer {
    switch peerId.namespace {
    case Namespaces.Peer.CloudGroup:
        return .peerChat(Api.Peer.Cons_peerChat(chatId: peerId.id._internalGetInt64Value()))
    default:
        return .peerUser(Api.Peer.Cons_peerUser(userId: peerId.id._internalGetInt64Value()))
    }
}

/// 构造 Api.User(最小字段)。名字为空时显示"云湖用户"。
func yunhuApiUser(peerId: PeerId, name: String, phone: String?, avatarURL: String) -> Api.User {
    return .user(Api.User.Cons_user(
        flags: 0, flags2: 0,
        id: peerId.id._internalGetInt64Value(),
        accessHash: nil,
        firstName: name.isEmpty ? "云湖用户" : name,
        lastName: nil, username: nil, phone: phone,
        photo: yunhuApiUserProfilePhoto(avatarURL: avatarURL),
        status: .userStatusEmpty,
        botInfoVersion: nil, restrictionReason: nil, botInlinePlaceholder: nil, langCode: nil, emojiStatus: nil,
        usernames: nil, storiesMaxId: nil, color: nil, profileColor: nil, botActiveUsers: nil, botVerificationIcon: nil,
        sendPaidMessagesStars: nil
    ))
}

/// 构造 Api.Chat(group,最小字段)。participantsCount 写 0(非 optional,会话列表无 headcount)。
func yunhuApiChat(peerId: PeerId, name: String, avatarURL: String) -> Api.Chat {
    return .chat(Api.Chat.Cons_chat(
        flags: 0,
        id: peerId.id._internalGetInt64Value(),
        title: name,
        photo: yunhuApiChatPhoto(avatarURL: avatarURL),
        participantsCount: 0,
        date: 0, version: 0, migratedTo: nil, adminRights: nil, defaultBannedRights: nil
    ))
}

/// 从云湖 avatarURL 构造 Api.UserProfilePhoto。
/// dcId=-1 标记云湖 HTTP 头像,strippedThumb 存 URL(UTF8),
/// parsedTelegramProfilePhoto 识别后用 HttpReferenceMediaResource 加载。URL 为空返回 empty。
func yunhuApiUserProfilePhoto(avatarURL: String) -> Api.UserProfilePhoto {
    guard !avatarURL.isEmpty else {
        return .userProfilePhotoEmpty
    }
    return .userProfilePhoto(Api.UserProfilePhoto.Cons_userProfilePhoto(
        flags: 0,
        photoId: Int64(bitPattern: UInt64(avatarURL.hashValue & 0x7FFFFFFFFFFFFFFF)),
        strippedThumb: Buffer(data: avatarURL.data(using: .utf8) ?? Data()),
        dcId: -1
    ))
}

/// 从云湖 avatarURL 构造 Api.ChatPhoto(群头像)。dcId=-1 + strippedThumb=URL。
func yunhuApiChatPhoto(avatarURL: String) -> Api.ChatPhoto {
    guard !avatarURL.isEmpty else {
        return .chatPhotoEmpty
    }
    return .chatPhoto(Api.ChatPhoto.Cons_chatPhoto(
        flags: 0,
        photoId: Int64(bitPattern: UInt64(avatarURL.hashValue & 0x7FFFFFFFFFFFFFFF)),
        strippedThumb: Buffer(data: avatarURL.data(using: .utf8) ?? Data()),
        dcId: -1
    ))
}

/// 从云湖图片 URL 构造 Api.Photo(消息内图片)。
/// dcId=-1 标记云湖 HTTP 图片,fileReference 存 URL(UTF8),
/// telegramMediaImageRepresentationsFromApiSizes 识别后用 HttpReferenceMediaResource 加载。
func yunhuApiPhoto(url: String) -> Api.Photo {
    guard !url.isEmpty else {
        return .photoEmpty(Api.Photo.Cons_photoEmpty(id: 0))
    }
    return .photo(Api.Photo.Cons_photo(
        flags: 0,
        id: Int64(bitPattern: UInt64(url.hashValue & 0x7FFFFFFFFFFFFFFF)),
        accessHash: 0,
        fileReference: Buffer(data: url.data(using: .utf8) ?? Data()),
        date: 0,
        sizes: [Api.PhotoSize.photoSize(Api.PhotoSize.Cons_photoSize(type: "y", w: 512, h: 512, size: 0))],
        videoSizes: nil,
        dcId: -1
    ))
}

// MARK: - Signal 类型转换

/// 把 `Signal<ApiX, MTRpcError>` 的 ApiX 装箱为 T。
/// mapToSignal 的封装:与各适配函数配合,消除重复的 `if let typed = result as? T` 闭包。
func yunhuCast<T, ApiX>(parser: DeserializeFunctionResponse<T>) -> (Signal<ApiX, MTRpcError>) -> Signal<T, MTRpcError> {
    return { signal in
        return signal
        |> mapToSignal { result -> Signal<T, MTRpcError> in
            if let typed = result as? T {
                return .single(typed)
            }
            YunhuLog.error("yunhuCast: type mismatch, expected \(T.self)")
            return .fail(MTRpcError(errorCode: 500, errorDescription: "YUNHU_TYPE_MISMATCH"))
        }
    }
}
