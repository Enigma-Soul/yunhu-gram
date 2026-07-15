import Foundation
import SwiftProtobuf
import SwiftSignalKit

/// 云湖群组 API:群信息、成员、创建、解散、编辑、群机器人列表。
public final class YunhuGroupApi {
    private let httpClient: YunhuHttpClient

    public init(httpClient: YunhuHttpClient) {
        self.httpClient = httpClient
    }

    /// 获取群信息(POST /v1/group/info,protobuf)。响应含 GroupData 与群内机器人。
    public func info(groupId: String) -> Signal<Yh_GroupInfoResponse, YunhuError> {
        var request = Yh_GroupInfoRequest()
        request.groupID = groupId
        return self.httpClient.protobuf(path: "/v1/group/info", request: request, responseType: Yh_GroupInfoResponse.self)
        |> mapThrowing { response in
            if response.status.code != 0 {
                throw YunhuError.apiStatus(code: Int(response.status.code), msg: response.status.msg)
            }
            return response
        }
    }

    /// 获取群成员(POST /v1/group/list-member,protobuf)。
    public func listMembers(groupId: String, page: Int32, size: Int32, keywords: String = "") -> Signal<Yh_ListMemberResponse, YunhuError> {
        var request = Yh_ListMemberRequest()
        var data = Yh_ListMemberRequest.DataMessage()
        data.size = size
        data.page = page
        request.data = data
        request.groupID = groupId
        request.keywords = keywords
        return self.httpClient.protobuf(path: "/v1/group/list-member", request: request, responseType: Yh_ListMemberResponse.self)
        |> mapThrowing { response in
            if response.status.code != 0 {
                throw YunhuError.apiStatus(code: Int(response.status.code), msg: response.status.msg)
            }
            return response
        }
    }

    /// 创建群聊(POST /v1/group/create-group,protobuf)。返回新群 ID。
    public func create(name: String, introduction: String, avatarURL: String) -> Signal<String, YunhuError> {
        var request = Yh_CreateGroupRequest()
        request.name = name
        request.introduction = introduction
        request.avatarURL = avatarURL
        return self.httpClient.protobuf(path: "/v1/group/create-group", request: request, responseType: Yh_CreateGroupResponse.self)
        |> mapThrowing { response -> String in
            if response.status.code != 0 {
                throw YunhuError.apiStatus(code: Int(response.status.code), msg: response.status.msg)
            }
            return response.groupID
        }
    }

    /// 解散群聊(POST /v1/group/dismiss-group,protobuf)。
    public func dismiss(groupId: String) -> Signal<Void, YunhuError> {
        var request = Yh_DismissGroupRequest()
        request.groupID = groupId
        return self.httpClient.checkStatusResponse(path: "/v1/group/dismiss-group", request: request)
    }

    /// 编辑群信息(POST /v1/group/edit-group,protobuf)。只设置 request 中非默认字段。
    public func edit(_ request: Yh_EditGroupRequest) -> Signal<Void, YunhuError> {
        return self.httpClient.checkStatusResponse(path: "/v1/group/edit-group", request: request)
    }

    /// 获取群机器人列表(POST /v1/group/bot-list,protobuf)。含机器人与指令/菜单数据。
    public func botList(groupId: String) -> Signal<Yh_BotListResponse, YunhuError> {
        var request = Yh_BotListRequest()
        request.groupID = groupId
        return self.httpClient.protobuf(path: "/v1/group/bot-list", request: request, responseType: Yh_BotListResponse.self)
        |> mapThrowing { response in
            if response.status.code != 0 {
                throw YunhuError.apiStatus(code: Int(response.status.code), msg: response.status.msg)
            }
            return response
        }
    }
}
