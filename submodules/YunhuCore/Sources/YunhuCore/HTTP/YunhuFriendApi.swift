import Foundation
import SwiftProtobuf
import SwiftSignalKit

/// 云湖通讯录/好友 API。
///
/// 通讯录列表(address-book-list)同样支持 md5 增量。好友申请/同意/删除等接口为 JSON,
/// 见 yhchatAPI/src/api/v1/friend.md;此处提供列表入口,其余按需在适配层补充。
public final class YunhuFriendApi {
    private let httpClient: YunhuHttpClient

    public init(httpClient: YunhuHttpClient) {
        self.httpClient = httpClient
    }

    /// 获取通讯录列表(POST /v1/friend/address-book-list,protobuf)。
    /// - Parameter md5: 上次获取的 md5;一致时返回空列表。首次传空串。
    public func addressBookList(md5: String = "") -> Signal<Yh_AddressBookListResponse, YunhuError> {
        var request = Yh_AddressBookListRequest()
        request.md5 = md5
        return self.httpClient.protobuf(path: "/v1/friend/address-book-list", request: request, responseType: Yh_AddressBookListResponse.self)
        |> mapThrowing { response in
            if response.status.code != 1 {
                throw YunhuError.apiStatus(code: Int(response.status.code), msg: response.status.msg)
            }
            return response
        }
    }
}
