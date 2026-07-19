import Foundation
import SwiftProtobuf
import SwiftSignalKit

/// 云湖会话列表 API。
///
/// 会话列表(list)为 protobuf,支持 md5 增量;已读/删除/排序等接口为 JSON,
/// 见 yhchatAPI/src/api/v1/conversation.md。
public final class YunhuConversationApi {
    private let httpClient: YunhuHttpClient

    public init(httpClient: YunhuHttpClient) {
        self.httpClient = httpClient
    }

    /// 获取对话列表(POST /v1/conversation/list,protobuf)。
    /// - Parameter md5: 上次获取的 md5;与服务端一致时返回空列表。首次传空串。
    public func list(md5: String = "") -> Signal<Yh_ConversationListResponse, YunhuError> {
        var request = Yh_ConversationListRequest()
        request.md5 = md5
        return self.httpClient.protobufChecked(path: "/v1/conversation/list", request: request, responseType: Yh_ConversationListResponse.self)
    }

    /// 将对话设为已读/清除未读(POST /v1/conversation/dismiss-notification,JSON)。
    public func dismissNotification(chatId: String) -> Signal<Void, YunhuError> {
        return self.httpClient.jsonSimpleCode(path: "/v1/conversation/dismiss-notification", body: ConversationChatIdRequest(chatId: chatId))
    }

    /// 删除对话(POST /v1/conversation/remove,JSON)。
    public func remove(chatId: String) -> Signal<Void, YunhuError> {
        return self.httpClient.jsonSimpleCode(path: "/v1/conversation/remove", body: ConversationChatIdRequest(chatId: chatId))
    }

    /// 更改对话排序(置顶,POST /v1/conversation/sort-change,JSON)。
    public func sortChange(userId: String) -> Signal<Void, YunhuError> {
        return self.httpClient.jsonSimpleCode(path: "/v1/conversation/sort-change", body: SortChangeRequest(userId: userId))
    }
}

// MARK: - JSON 请求模型

struct ConversationChatIdRequest: Encodable {
    let chatId: String
}

struct SortChangeRequest: Encodable {
    let userId: String
}
