import Foundation
import SwiftProtobuf
import SwiftSignalKit

/// 云湖消息 API。
///
/// 发送/编辑共用 `Yh_SendMsgRequest`(编辑时 msg_id 填要编辑的消息 ID)。
/// msg_id 为客户端生成的 uuid hex。content_type 决定 MsgContent 取哪些字段
/// (文本用 text,图片用 imageURL,文件用 fileURL,视频用 videoURL,语音用 audioURL 等;
/// 字段名以 full.proto 为准,文档里的 file_key/video/audio 为口语化称呼)。
public final class YunhuMessageApi {
    private let httpClient: YunhuHttpClient

    public init(httpClient: YunhuHttpClient) {
        self.httpClient = httpClient
    }

    /// 生成消息 ID(uuid hex)。
    public static func generateMsgId() -> String {
        return UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    // MARK: - 发送 / 编辑

    /// 发送消息(POST /v1/msg/send-message)。成功完成。
    public func send(_ request: Yh_SendMsgRequest) -> Signal<Void, YunhuError> {
        return self.httpClient.checkStatusResponse(path: "/v1/msg/send-message", request: request)
    }

    /// 编辑消息(POST /v1/msg/edit-message)。复用 SendMsgRequest,msg_id 填要编辑的消息。
    public func edit(_ request: Yh_SendMsgRequest) -> Signal<Void, YunhuError> {
        return self.httpClient.checkStatusResponse(path: "/v1/msg/edit-message", request: request)
    }

    /// 便捷构造并发送文本消息。
    public func sendText(chatId: String, chatType: Yh_ChatType, text: String, quoteMsgId: String? = nil, mentionedIds: [String] = []) -> Signal<Void, YunhuError> {
        var content = Yh_MsgContent()
        content.text = text
        content.mentionedID = mentionedIds
        var request = Yh_SendMsgRequest()
        request.msgID = Self.generateMsgId()
        request.chatID = chatId
        request.chatType = chatType
        request.content = content
        request.contentType = .text
        if let quoteMsgId = quoteMsgId {
            request.quoteMsgID = quoteMsgId
        }
        return self.send(request)
    }

    // MARK: - 列表

    /// 列出消息(POST /v1/msg/list-message)。列出指定 msg_id 之前的消息。
    public func list(chatId: String, chatType: Yh_ChatType, msgId: String, count: UInt64) -> Signal<Yh_ListMsgResponse, YunhuError> {
        var request = Yh_ListMsgRequest()
        request.msgCount = count
        request.msgID = msgId
        request.chatType = chatType
        request.chatID = chatId
        return self.httpClient.protobuf(path: "/v1/msg/list-message", request: request, responseType: Yh_ListMsgResponse.self)
        |> mapThrowing { response in
            if response.status.code != 0 {
                throw YunhuError.apiStatus(code: Int(response.status.code), msg: response.status.msg)
            }
            return response
        }
    }

    /// 按消息序列列出(POST /v1/msg/list-message-by-seq,不含指定序列消息)。
    public func listBySeq(chatId: String, chatType: Yh_ChatType, msgStart: UInt64) -> Signal<Yh_ListMsgResponse, YunhuError> {
        var request = Yh_ListMsgBySeqRequest()
        request.msgStart = msgStart
        request.chatType = chatType
        request.chatID = chatId
        return self.httpClient.protobuf(path: "/v1/msg/list-message-by-seq", request: request, responseType: Yh_ListMsgResponse.self)
        |> mapThrowing { response in
            if response.status.code != 0 {
                throw YunhuError.apiStatus(code: Int(response.status.code), msg: response.status.msg)
            }
            return response
        }
    }

    /// 按 mid-seq 列出(POST /v1/msg/list-message-by-mid-seq,包含指定消息,实际返回 count+1)。
    public func listByMidSeq(chatId: String, chatType: Yh_ChatType, msgSeq: UInt64, msgId: String, count: UInt64) -> Signal<Yh_ListMsgResponse, YunhuError> {
        var request = Yh_ListMsgByMidSeqRequest()
        request.msgSeq = msgSeq
        request.chatType = chatType
        request.chatID = chatId
        request.msgCount = count
        request.msgID = msgId
        return self.httpClient.protobuf(path: "/v1/msg/list-message-by-mid-seq", request: request, responseType: Yh_ListMsgResponse.self)
        |> mapThrowing { response in
            if response.status.code != 0 {
                throw YunhuError.apiStatus(code: Int(response.status.code), msg: response.status.msg)
            }
            return response
        }
    }

    // MARK: - 撤回 / 删除 / 转发

    /// 撤回消息(POST /v1/msg/recall-msg)。
    public func recall(msgIds: [String], chatId: String, chatType: Yh_ChatType) -> Signal<Void, YunhuError> {
        var request = Yh_RecallMsg()
        request.msgID = msgIds
        request.chatID = chatId
        request.chatType = chatType
        return self.httpClient.checkStatusResponse(path: "/v1/msg/recall-msg", request: request)
    }

    /// 批量撤回(POST /v1/msg/recall-msg-batch),请求体同 RecallMsg。
    public func recallBatch(msgIds: [String], chatId: String, chatType: Yh_ChatType) -> Signal<Void, YunhuError> {
        var request = Yh_RecallMsg()
        request.msgID = msgIds
        request.chatID = chatId
        request.chatType = chatType
        return self.httpClient.checkStatusResponse(path: "/v1/msg/recall-msg-batch", request: request)
    }

    /// 删除消息(POST /v1/msg/delete,JSON)。这是长按删除,非撤回。
    public func delete(chatId: String, msgId: String, chatType: Int) -> Signal<Void, YunhuError> {
        let body = DeleteMsgRequest(chatId: chatId, msgId: msgId, chatType: chatType)
        return self.httpClient.json(path: "/v1/msg/delete", body: body, responseType: SimpleCodeResponse.self)
        |> mapThrowing { response -> Void in
            guard response.code == 1 else {
                throw YunhuError.apiStatus(code: response.code, msg: response.msg)
            }
        }
    }

    /// 转发消息(POST /v1/msg/msg-forward,JSON)。
    public func forward(msgId: String, fromChatType: Int, to: [(chatId: String, chatType: Int)]) -> Signal<Void, YunhuError> {
        let body = ForwardMsgRequest(
            msgId: msgId,
            chatType: fromChatType,
            receive: to.map { ForwardMsgRequest.Target(chatId: $0.chatId, chatType: $0.chatType) }
        )
        return self.httpClient.json(path: "/v1/msg/msg-forward", body: body, responseType: SimpleCodeResponse.self)
        |> mapThrowing { response -> Void in
            guard response.code == 1 else {
                throw YunhuError.apiStatus(code: response.code, msg: response.msg)
            }
        }
    }

    /// 按钮点击事件(POST /v1/msg/button-report,protobuf)。
    public func buttonReport(msgId: String, chatType: Yh_ChatType, chatId: String, userId: String, buttonValue: String) -> Signal<Void, YunhuError> {
        var request = Yh_ButtonReportRequest()
        request.msgID = msgId
        request.chatType = chatType
        request.chatID = chatId
        request.userID = userId
        request.buttonValue = buttonValue
        return self.httpClient.checkStatusResponse(path: "/v1/msg/button-report", request: request)
    }
}

// MARK: - JSON 请求/响应模型(删除/转发)

struct DeleteMsgRequest: Encodable {
    let chatId: String
    let msgId: String
    let chatType: Int
}

struct ForwardMsgRequest: Encodable {
    let msgId: String
    let chatType: Int
    let receive: [Target]
    struct Target: Encodable {
        let chatId: String
        let chatType: Int
    }
}

struct SimpleCodeResponse: Decodable {
    let code: Int
    let msg: String
}
