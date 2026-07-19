import Foundation
import SwiftProtobuf
import SwiftSignalKit

/// 云湖通讯录/好友 API。
///
/// 通讯录列表(address-book-list)为 protobuf,支持 md5 增量;
/// 申请/同意/删除/免打扰等接口为 JSON,见 yhchatAPI/src/api/v1/friend.md。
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
        return self.httpClient.protobufChecked(path: "/v1/friend/address-book-list", request: request, responseType: Yh_AddressBookListResponse.self)
    }

    /// 获取申请/邀请列表(POST /v1/friend/request-list,protobuf,无请求体)。
    public func requestList() -> Signal<Yh_RequestListResponse, YunhuError> {
        return self.httpClient.protobufChecked(path: "/v1/friend/request-list", responseType: Yh_RequestListResponse.self)
    }

    /// 添加用户/群聊/机器人(POST /v1/friend/apply,JSON)。
    /// - Parameters:
    ///   - chatId: 目标对象 ID。
    ///   - chatType: 1-用户,2-群聊,3-机器人。
    ///   - remark: 申请简介。
    public func apply(chatId: String, chatType: Int, remark: String) -> Signal<Void, YunhuError> {
        return self.httpClient.jsonSimpleCode(path: "/v1/friend/apply", body: FriendApplyRequest(chatId: chatId, chatType: chatType, remark: remark))
    }

    /// 处理添加申请(POST /v1/friend/agree-apply,JSON)。
    /// - Parameters:
    ///   - id: 申请 ID。
    ///   - agree: 1-通过,2-拒绝,3-显示过期,4-显示已解散。
    public func agreeApply(id: Int, agree: Int) -> Signal<Void, YunhuError> {
        return self.httpClient.jsonSimpleCode(path: "/v1/friend/agree-apply", body: ApplyActionRequest(id: id, agree: agree))
    }

    /// 忽略申请(POST /v1/friend/ignore-apply,JSON)。
    public func ignoreApply(id: Int) -> Signal<Void, YunhuError> {
        return self.httpClient.jsonSimpleCode(path: "/v1/friend/ignore-apply", body: IgnoreApplyRequest(id: id, ignore: 1))
    }

    /// 删除好友/群聊/机器人(POST /v1/friend/delete-friend,JSON)。
    public func deleteFriend(chatId: String, chatType: Int) -> Signal<Void, YunhuError> {
        return self.httpClient.jsonSimpleCode(path: "/v1/friend/delete-friend", body: FriendTargetRequest(chatId: chatId, chatType: chatType))
    }

    /// 设置会话免打扰(POST /v1/friend/no-notify,JSON)。
    /// - Parameter noNotify: 0-取消免打扰,1-设置免打扰。
    public func setNoNotify(chatId: String, noNotify: Int) -> Signal<Void, YunhuError> {
        return self.httpClient.jsonSimpleCode(path: "/v1/friend/no-notify", body: NoNotifyRequest(chatId: chatId, noNotify: noNotify))
    }

    /// 删除好友/邀请请求(POST /v1/friend/delete-request,JSON)。
    public func deleteRequest(id: Int) -> Signal<Void, YunhuError> {
        return self.httpClient.jsonSimpleCode(path: "/v1/friend/delete-request", body: DeleteRequestRequest(id: id))
    }
}

// MARK: - JSON 请求模型

struct FriendApplyRequest: Encodable {
    let chatId: String
    let chatType: Int
    let remark: String
}

struct ApplyActionRequest: Encodable {
    let id: Int
    let agree: Int
}

struct IgnoreApplyRequest: Encodable {
    let id: Int
    let ignore: Int
}

struct FriendTargetRequest: Encodable {
    let chatId: String
    let chatType: Int
}

struct NoNotifyRequest: Encodable {
    let chatId: String
    let noNotify: Int
}

struct DeleteRequestRequest: Encodable {
    let id: Int
}
