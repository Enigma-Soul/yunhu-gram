import Foundation
import TelegramApi
import MtProtoKit
import SwiftSignalKit
import Postbox
import YunhuCore

// 云湖会话列表 / 消息历史 / 发消息的 Api.* 适配实现。
// 把云湖 HTTP 响应转成 TelegramCore 期望的 Api.messages.Dialogs / Api.messages.Messages / Api.Updates。

// MARK: - 会话列表 messages.getDialogs

func yunhuGetDialogs<T>(core: YunhuCore, parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    // 未登录(token 未设置)时返回空列表,避免 conversation/list 报"无权查看"。
    // 启动阶段 postbox 可能有残留的 AuthorizedAccountState,此时 yunhuCore 还没 token,
    // 不应拉会话;登录成功后 state manager 会重新触发拉取。
    guard core.httpClient.hasToken else {
        YunhuLog.log("[yunhu] getDialogs: no token, returning empty")
        let empty = Api.messages.Dialogs.dialogs(Api.messages.Dialogs.Cons_dialogs(dialogs: [], messages: [], chats: [], users: []))
        return yunhuBox(empty, parser: parser)
    }
    YunhuLog.log("[yunhu] getDialogs intercepted, fetching conversation list...")
    let mapped = core.conversation.list()
    |> mapError { error -> MTRpcError in
        YunhuLog.error("[yunhu] getDialogs error: \(error)")
        return MTRpcError(errorCode: 500, errorDescription: "YUNHU_DIALOGS_ERROR")
    }
    |> map { response -> Api.messages.Dialogs in
        YunhuLog.log("[yunhu] getDialogs got \(response.data.count) conversations")
        return yunhuBuildDialogs(from: response)
    }
    |> mapToSignal { result -> Signal<T, MTRpcError> in
        if let typed = result as? T {
            return .single(typed)
        }
        return .fail(MTRpcError(errorCode: 500, errorDescription: "YUNHU_TYPE_MISMATCH"))
    }

    return mapped
}

/// 云湖会话列表 -> Api.messages.Dialogs.dialogs
func yunhuBuildDialogs(from response: Yh_ConversationListResponse) -> Api.messages.Dialogs {
    var dialogs: [Api.Dialog] = []
    var messages: [Api.Message] = []
    var users: [Api.User] = []
    var chats: [Api.Chat] = []
    var seenPeers = Set<PeerId>()

    for item in response.data {
        let peerId = yunhuPeerId(chatId: item.chatID, chatType: item.chatType)
        // 会话列表无 msgSeq,用 sendTimestamp 作为 topMessage id(正 Int32,递增,不冲突)。
        // 注意:这与 getHistory 返回消息的 id(msgSeq)不一致,但 postbox 只要求 topMessage
        // id 在该 peer 的消息里存在。getHistory 首次返回最新消息,会覆盖此 topMessage。
        let topMessageId = Int32(truncatingIfNeeded: item.sendTimestamp & 0x7FFFFFFF)

        let dialog = Api.Dialog.Cons_dialog(
            flags: 0,
            peer: yunhuApiPeer(peerId: peerId),
            topMessage: topMessageId,
            readInboxMaxId: 0,
            readOutboxMaxId: 0,
            unreadCount: item.unreadMsg,
            unreadMentionsCount: 0,
            unreadReactionsCount: 0,
            unreadPollVotesCount: 0,
            notifySettings: Api.PeerNotifySettings.peerNotifySettings(Api.PeerNotifySettings.Cons_peerNotifySettings(flags: 0, showPreviews: nil, silent: nil, muteUntil: nil, iosSound: nil, androidSound: nil, otherSound: nil, storiesMuted: nil, storiesHideSender: nil, storiesIosSound: nil, storiesAndroidSound: nil, storiesOtherSound: nil)),
            pts: nil,
            draft: nil,
            folderId: nil,
            ttlPeriod: nil
        )
        dialogs.append(.dialog(dialog))

        let timestamp = Int32(item.sendTimestamp)
        let message = Api.Message.Cons_message(
            flags: 0,
            flags2: 0,
            id: topMessageId,
            fromId: nil,
            fromBoostsApplied: nil,
            fromRank: nil,
            peerId: yunhuApiPeer(peerId: peerId),
            savedPeerId: nil,
            fwdFrom: nil,
            viaBotId: nil,
            viaBusinessBotId: nil,
            guestchatViaFrom: nil,
            replyTo: nil,
            date: timestamp,
            message: item.chatContent,
            media: nil,
            replyMarkup: nil,
            entities: nil,
            views: nil,
            forwards: nil,
            replies: nil,
            editDate: nil,
            postAuthor: nil,
            groupedId: nil,
            reactions: nil,
            restrictionReason: nil,
            ttlPeriod: nil,
            quickReplyShortcutId: nil,
            effect: nil,
            factcheck: nil,
            reportDeliveryUntilDate: nil,
            paidMessageStars: nil,
            suggestedPost: nil,
            scheduleRepeatPeriod: nil,
            summaryFromLanguage: nil,
            richMessage: nil
        )
        messages.append(.message(message))

        if !seenPeers.contains(peerId) {
            seenPeers.insert(peerId)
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

func yunhuGetHistory<T>(core: YunhuCore, parameters: [(String, ConstructorParameterDescription)], parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    guard core.httpClient.hasToken else {
        return yunhuBox(Api.messages.Messages.messages(Api.messages.Messages.Cons_messages(messages: [], topics: [], chats: [], users: [])), parser: parser)
    }
    guard let peerId = paramInputPeerId(parameters, "peer") else {
        YunhuLog.error("[yunhu] getHistory: cannot parse peer")
        return nil
    }
    let limit = paramInt64(parameters, "limit") ?? 20
    let offsetId = paramInt64(parameters, "offsetId") ?? 0
    let chatId = String(peerId.id._internalGetInt64Value())
    let chatType = yunhuChatType(for: peerId)
    let peerKey = peerId.id._internalGetInt64Value()
    YunhuLog.log("[yunhu] getHistory chatId=\(chatId) type=\(chatType) offsetId=\(offsetId)")

    // 首次(offsetId>=10_000_000,是会话列表的 sendTimestamp)或 offsetId<=1:拉最新。
    // 翻页(offsetId<10_000_000):从缓存查 msgSeq->msgId(uuid),用 list(msgId:uuid) 拉更旧。
    // 缓存未命中:返回空,停止翻页(避免死循环)。
    let isFirstPage = offsetId <= 1 || offsetId >= 10_000_000
    let msgIdForPagination: String
    if isFirstPage {
        msgIdForPagination = ""
    } else {
        let cached = yunhuMsgIdCache.with { $0[peerKey]?[UInt64(offsetId)] }
        if let cached = cached {
            msgIdForPagination = cached
        } else {
            YunhuLog.log("[yunhu] getHistory: msgId cache miss for seq=\(offsetId), returning empty")
            return yunhuBox(Api.messages.Messages.messages(Api.messages.Messages.Cons_messages(messages: [], topics: [], chats: [], users: [])), parser: parser)
        }
    }

    return core.message.list(chatId: chatId, chatType: chatType, msgId: msgIdForPagination, count: UInt64(limit))
    |> mapError { error -> MTRpcError in
        YunhuLog.error("[yunhu] getHistory error: \(error)")
        return MTRpcError(errorCode: 500, errorDescription: "YUNHU_HISTORY_ERROR")
    }
    |> map { response -> Api.messages.Messages in
        YunhuLog.log("[yunhu] getHistory got \(response.data.count) messages")
        // 记录 msgSeq -> msgId 映射,供后续翻页用。
        _ = yunhuMsgIdCache.modify { cache -> [Int64: [UInt64: String]] in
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
    |> mapToSignal { result -> Signal<T, MTRpcError> in
        if let typed = result as? T {
            return .single(typed)
        }
        return .fail(MTRpcError(errorCode: 500, errorDescription: "YUNHU_TYPE_MISMATCH"))
    }
    |> `catch` { error -> Signal<T, MTRpcError> in
        // 云湖返回错误时给空消息列表,避免上层崩。
        YunhuLog.error("[yunhu] getHistory fallback to empty: \(error)")
        let empty = Api.messages.Messages.messages(Api.messages.Messages.Cons_messages(messages: [], topics: [], chats: [], users: []))
        if let typed = empty as? T {
            return .single(typed)
        }
        return .fail(error)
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

/// 云湖消息列表 -> Api.messages.Messages.messages
func yunhuBuildMessages(from response: Yh_ListMsgResponse, peerId: PeerId, accountPeerId: PeerId?) -> Api.messages.Messages {
    var messages: [Api.Message] = []
    var users: [Api.User] = []
    var chats: [Api.Chat] = []
    var seenSenders = Set<PeerId>()

    for item in response.data {
        // 云湖 msgSeq 是有序序列号,用作 Telegram Message.id(必须正 Int32 且递增)。
        // 截断到 Int32 正区间(msgSeq 通常远小于 2^31,不会溢出)。
        let msgIntId = Int32(truncatingIfNeeded: item.msgSeq & 0x7FFFFFFF)
        // 避免 id=0(postbox 不允许),取模后为 0 则用 1。
        let safeMsgId = msgIntId == 0 ? 1 : msgIntId
        let senderPeerId = yunhuPeerId(chatId: item.sender.chatID, chatType: item.sender.chatType)
        let isOutgoing = item.direction == "right"
        let fromId: Api.Peer? = isOutgoing ? (accountPeerId.map(yunhuApiPeer)) : yunhuApiPeer(peerId: senderPeerId)

        let text = item.content.text
        let timestamp = Int32(item.sendTime / 1000)
        YunhuLog.log("[yunhu] msg seq=\(item.msgSeq) id=\(safeMsgId) dir=\(item.direction) type=\(item.contentType) text=\(text.prefix(30))")

        // 云湖消息降级:text/image 支持;其余类型(markdown/html/file/audio/sticker 等)
        // 暂不支持,统一显示占位文案,避免空气泡或源码刷屏。
        let media: Api.MessageMedia?
        var displayText = text
        switch item.contentType {
        case .text:
            media = nil
            if displayText.isEmpty { displayText = "[空消息]" }
        case .image:
            let imageURL = item.content.imageURL
            if !imageURL.isEmpty {
                media = .messageMediaPhoto(Api.MessageMedia.Cons_messageMediaPhoto(
                    flags: 0,
                    photo: yunhuApiPhoto(url: imageURL),
                    ttlSeconds: nil,
                    video: nil
                ))
            } else {
                media = nil
                displayText = "[图片]"
            }
        default:
            media = nil
            displayText = "[暂不支持此消息类型]"
        }

        let message = Api.Message.Cons_message(
            flags: 0,
            flags2: 0,
            id: safeMsgId,
            fromId: fromId,
            fromBoostsApplied: nil,
            fromRank: nil,
            peerId: yunhuApiPeer(peerId: peerId),
            savedPeerId: nil,
            fwdFrom: nil,
            viaBotId: nil,
            viaBusinessBotId: nil,
            guestchatViaFrom: nil,
            replyTo: nil,
            date: timestamp,
            message: displayText,
            media: media,
            replyMarkup: nil,
            entities: nil,
            views: nil,
            forwards: nil,
            replies: nil,
            editDate: nil,
            postAuthor: nil,
            groupedId: nil,
            reactions: nil,
            restrictionReason: nil,
            ttlPeriod: nil,
            quickReplyShortcutId: nil,
            effect: nil,
            factcheck: nil,
            reportDeliveryUntilDate: nil,
            paidMessageStars: nil,
            suggestedPost: nil,
            scheduleRepeatPeriod: nil,
            summaryFromLanguage: nil,
            richMessage: nil
        )
        messages.append(.message(message))

        // 收集 sender peer 信息
        if !seenSenders.contains(senderPeerId) {
            seenSenders.insert(senderPeerId)
            if senderPeerId.namespace == Namespaces.Peer.CloudGroup {
                chats.append(yunhuApiChat(peerId: senderPeerId, name: item.sender.name, avatarURL: item.sender.avatarURL))
            } else {
                users.append(yunhuApiUser(peerId: senderPeerId, name: item.sender.name, phone: nil, avatarURL: item.sender.avatarURL))
            }
        }
    }

    return .messages(Api.messages.Messages.Cons_messages(messages: messages, topics: [], chats: chats, users: users))
}

/// 云湖 msgId(uuid 字符串) -> Int32(Telegram Message.id)。
/// 用 FNV-1a hash 映射到正 Int32,保证同一 msgId 映射一致。
func yunhuMsgIdToInt32(_ msgId: String) -> Int32 {
    var hash: UInt64 = 0xcbf29ce484222325
    for byte in msgId.utf8 {
        hash ^= UInt64(byte)
        hash &*= 0x100000001b3
    }
    return Int32(truncatingIfNeeded: hash & 0x7FFFFFFF)
}

// MARK: - 发消息 messages.sendMessage

func yunhuSendMessage<T>(core: YunhuCore, parameters: [(String, ConstructorParameterDescription)], parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    guard core.httpClient.hasToken else {
        return yunhuBox(Api.Updates.updates(Api.Updates.Cons_updates(updates: [], users: [], chats: [], date: 0, seq: 0)), parser: parser)
    }
    guard let peerId = paramInputPeerId(parameters, "peer") else {
        YunhuLog.error("[yunhu] sendMessage: cannot parse peer")
        return nil
    }
    guard let text = paramString(parameters, "message") else {
        return nil
    }
    let chatId = String(peerId.id._internalGetInt64Value())
    let chatType = yunhuChatType(for: peerId)
    YunhuLog.log("[yunhu] sendMessage chatId=\(chatId) type=\(chatType) text=\(text.prefix(30))")

    return core.message.sendText(chatId: chatId, chatType: chatType, text: text)
    |> mapError { error -> MTRpcError in
        YunhuLog.error("[yunhu] sendMessage error: \(error)")
        return MTRpcError(errorCode: 500, errorDescription: "YUNHU_SEND_ERROR")
    }
    |> map { _ -> Api.Updates in
        // 发送成功:返回空 Updates。PendingMessageManager 会把本地 pending 消息标记为已发送。
        return Api.Updates.updates(Api.Updates.Cons_updates(updates: [], users: [], chats: [], date: 0, seq: 0))
    }
    |> mapToSignal { result -> Signal<T, MTRpcError> in
        if let typed = result as? T {
            return .single(typed)
        }
        return .fail(MTRpcError(errorCode: 500, errorDescription: "YUNHU_TYPE_MISMATCH"))
    }
}

// MARK: - 已读 messages.readHistory

func yunhuReadHistory<T>(core: YunhuCore, parameters: [(String, ConstructorParameterDescription)], parser: DeserializeFunctionResponse<T>) -> Signal<T, MTRpcError>? {
    // readHistory 的 peer 也是 InputPeer,阶段 B-2 解析。先返回空 AffectedMessages。
    _ = core
    _ = parameters
    let affected = Api.messages.AffectedMessages.Cons_affectedMessages(pts: 0, ptsCount: 0)
    let result = Api.messages.AffectedMessages.affectedMessages(affected)
    return yunhuBox(result, parser: parser)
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

/// 构造 Api.User(最小字段)。
func yunhuApiUser(peerId: PeerId, name: String, phone: String?, avatarURL: String) -> Api.User {
    let userId = peerId.id._internalGetInt64Value()
    // 名字为空时显示"云湖用户",而不是裸 userId / "YunhuUser"。
    let firstName = name.isEmpty ? "云湖用户" : name
    return .user(Api.User.Cons_user(
        flags: 0,
        flags2: 0,
        id: userId,
        accessHash: nil,
        firstName: firstName,
        lastName: nil,
        username: nil,
        phone: phone,
        photo: yunhuApiUserProfilePhoto(avatarURL: avatarURL),
        status: .userStatusEmpty,
        botInfoVersion: nil,
        restrictionReason: nil,
        botInlinePlaceholder: nil,
        langCode: nil,
        emojiStatus: nil,
        usernames: nil,
        storiesMaxId: nil,
        color: nil,
        profileColor: nil,
        botActiveUsers: nil,
        botVerificationIcon: nil,
        sendPaidMessagesStars: nil
    ))
}

/// 构造 Api.Chat(group,最小字段)。
func yunhuApiChat(peerId: PeerId, name: String, avatarURL: String) -> Api.Chat {
    let chatId = peerId.id._internalGetInt64Value()
    return .chat(Api.Chat.Cons_chat(
        flags: 0,
        id: chatId,
        title: name,
        photo: yunhuApiChatPhoto(avatarURL: avatarURL),
        participantsCount: 0,
        date: 0,
        version: 0,
        migratedTo: nil,
        adminRights: nil,
        defaultBannedRights: nil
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
    let urlData = Buffer(data: url.data(using: .utf8) ?? Data())
    let size = Api.PhotoSize.photoSize(Api.PhotoSize.Cons_photoSize(
        type: "y",
        w: 512,
        h: 512,
        size: 0
    ))
    return .photo(Api.Photo.Cons_photo(
        flags: 0,
        id: Int64(bitPattern: UInt64(url.hashValue & 0x7FFFFFFFFFFFFFFF)),
        accessHash: 0,
        fileReference: urlData,
        date: 0,
        sizes: [size],
        videoSizes: nil,
        dcId: -1
    ))
}

