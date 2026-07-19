import Foundation
import SwiftProtobuf
import SwiftSignalKit

/// 云湖会话列表 API。
///
/// 会话列表支持 md5 增量:传入上次获取的 md5,若与服务端一致则返回空列表。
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
        return self.httpClient.protobuf(path: "/v1/conversation/list", request: request, responseType: Yh_ConversationListResponse.self)
        |> mapThrowing { response in
            if response.status.code != 1 {
                throw YunhuError.apiStatus(code: Int(response.status.code), msg: response.status.msg)
            }
            return response
        }
    }
}
