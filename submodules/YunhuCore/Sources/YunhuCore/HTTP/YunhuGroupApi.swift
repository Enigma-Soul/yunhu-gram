import Foundation
import SwiftProtobuf
import SwiftSignalKit

/// 云湖群组 API:群信息、成员、创建、解散、编辑、群机器人、成员管理、推荐/发现等。
/// 详见 yhchatAPI/src/api/v1/group.md。
public final class YunhuGroupApi {
    private let httpClient: YunhuHttpClient

    public init(httpClient: YunhuHttpClient) {
        self.httpClient = httpClient
    }

    // MARK: - 群信息 / 成员

    /// 获取群信息(POST /v1/group/info,protobuf)。响应含 GroupData(含 headcount 群人数)与群内机器人。
    public func info(groupId: String) -> Signal<Yh_GroupInfoResponse, YunhuError> {
        var request = Yh_GroupInfoRequest()
        request.groupID = groupId
        return self.httpClient.protobufChecked(path: "/v1/group/info", request: request, responseType: Yh_GroupInfoResponse.self)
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
        return self.httpClient.protobufChecked(path: "/v1/group/list-member", request: request, responseType: Yh_ListMemberResponse.self)
    }

    /// 群口令搜索(POST /v1/group/info-add-friend,protobuf)。搜索群口令返回对应群信息。
    public func infoAddFriend(keyword: String) -> Signal<Yh_InfoAddFriendResponse, YunhuError> {
        var request = Yh_InfoAddFriendRequest()
        request.keyword = keyword
        return self.httpClient.protobufChecked(path: "/v1/group/info-add-friend", request: request, responseType: Yh_InfoAddFriendResponse.self)
    }

    // MARK: - 创建 / 解散 / 编辑

    /// 创建群聊(POST /v1/group/create-group,protobuf)。返回新群 ID。
    public func create(name: String, introduction: String, avatarURL: String) -> Signal<String, YunhuError> {
        var request = Yh_CreateGroupRequest()
        request.name = name
        request.introduction = introduction
        request.avatarURL = avatarURL
        return self.httpClient.protobuf(path: "/v1/group/create-group", request: request, responseType: Yh_CreateGroupResponse.self)
        |> mapThrowing { response -> String in
            if response.status.code != 1 {
                throw YunhuError.apiStatus(code: Int(response.status.code), msg: response.status.msg)
            }
            return response.groupID
        }
    }

    /// 解散群聊(POST /v1/group/dismiss-group,protobuf)。需群主 token。
    public func dismiss(groupId: String) -> Signal<Void, YunhuError> {
        var request = Yh_DismissGroupRequest()
        request.groupID = groupId
        return self.httpClient.checkStatusResponse(path: "/v1/group/dismiss-group", request: request)
    }

    /// 编辑群信息(POST /v1/group/edit-group,protobuf)。覆盖式更新,非合并。
    public func edit(_ request: Yh_EditGroupRequest) -> Signal<Void, YunhuError> {
        return self.httpClient.checkStatusResponse(path: "/v1/group/edit-group", request: request)
    }

    /// 设置我的群昵称(POST /v1/group/edit-my-group-nickname,JSON)。
    public func editMyGroupNickname(groupId: String, nickname: String) -> Signal<Void, YunhuError> {
        return self.httpClient.jsonSimpleCode(path: "/v1/group/edit-my-group-nickname", body: GroupNicknameRequest(groupId: groupId, nickname: nickname))
    }

    // MARK: - 成员管理

    /// 邀请加入群聊(POST /v1/group/invite,JSON)。被邀请对象须已是好友。
    /// - Parameters:
    ///   - chatId: 被邀请成员 ID。
    ///   - chatType: 1-用户,3-机器人。
    public func invite(groupId: String, chatId: String, chatType: Int) -> Signal<Void, YunhuError> {
        return self.httpClient.jsonSimpleCode(path: "/v1/group/invite", body: InviteRequest(groupId: groupId, chatId: chatId, chatType: chatType))
    }

    /// 踢出用户(POST /v1/group/remove-member,JSON)。需群主或管理员 token。
    public func removeMember(groupId: String, userId: String) -> Signal<Void, YunhuError> {
        return self.httpClient.jsonSimpleCode(path: "/v1/group/remove-member", body: MemberActionRequest(groupId: groupId, userId: userId))
    }

    /// 禁言用户(POST /v1/group/gag-member,JSON)。需群主或管理员 token。
    /// - Parameter gag: 禁言时长:0-取消,600-10分钟,3600-1小时,21600-6小时,43200-12小时,-1-永久。
    public func gagMember(groupId: String, userId: String, gag: Int) -> Signal<Void, YunhuError> {
        return self.httpClient.jsonSimpleCode(path: "/v1/group/gag-member", body: GagMemberRequest(groupId: groupId, userId: userId, gag: gag))
    }

    /// 同意进群申请/同意机器人进群(POST /v1/group/agree-invite,JSON)。
    /// - Parameter agree: 1-通过,2-拒绝,3-显示过期,4-显示已解散。
    public func agreeInvite(id: Int, agree: Int) -> Signal<Void, YunhuError> {
        return self.httpClient.jsonSimpleCode(path: "/v1/group/agree-invite", body: AgreeInviteRequest(id: id, agree: agree))
    }

    // MARK: - 群机器人

    /// 获取群机器人列表(POST /v1/group/bot-list,protobuf)。含机器人与指令/菜单数据。
    public func botList(groupId: String) -> Signal<Yh_BotListResponse, YunhuError> {
        var request = Yh_BotListRequest()
        request.groupID = groupId
        return self.httpClient.protobufChecked(path: "/v1/group/bot-list", request: request, responseType: Yh_BotListResponse.self)
    }

    // MARK: - 推荐 / 发现

    /// 获取群聊推荐分类(GET /v1/group/category,JSON)。
    public func category() -> Signal<GroupCategoryResponse, YunhuError> {
        return self.httpClient.json(path: "/v1/group/category", method: "GET", responseType: GroupCategoryResponse.self)
        |> mapThrowing { response -> GroupCategoryResponse in
            guard response.code == 1 else {
                throw YunhuError.apiStatus(code: response.code, msg: response.msg)
            }
            return response
        }
    }

    /// 搜索推荐群聊(POST /v1/group/recommend/list,JSON)。
    /// - Parameters:
    ///   - categoryId: 分类 ID,0 代表全部。
    ///   - keyword: 搜索关键词,留空获取全部。
    public func recommendList(categoryId: Int, keyword: String = "") -> Signal<GroupRecommendResponse, YunhuError> {
        return self.httpClient.json(
            path: "/v1/group/recommend/list",
            body: RecommendListRequest(categoryId: categoryId, keyword: keyword),
            responseType: GroupRecommendResponse.self
        )
        |> mapThrowing { response -> GroupRecommendResponse in
            guard response.code == 1 else {
                throw YunhuError.apiStatus(code: response.code, msg: response.msg)
            }
            return response
        }
    }
}

// MARK: - JSON 请求/响应模型

struct GroupNicknameRequest: Encodable {
    let groupId: String
    let nickname: String
}

struct InviteRequest: Encodable {
    let groupId: String
    let chatId: String
    let chatType: Int
}

struct MemberActionRequest: Encodable {
    let groupId: String
    let userId: String
}

struct GagMemberRequest: Encodable {
    let groupId: String
    let userId: String
    let gag: Int
}

struct AgreeInviteRequest: Encodable {
    let id: Int
    let agree: Int
}

struct RecommendListRequest: Encodable {
    let categoryId: Int
    let keyword: String
}

/// 群聊推荐分类项(GET /v1/group/category 响应内 data.category 元素)。
public struct GroupCategory: Decodable {
    public let id: Int
    public let name: String
    public let parentId: Int?
    public let subItems: [GroupCategory]?
}

/// 群聊推荐分类响应。
public struct GroupCategoryResponse: Decodable {
    public let code: Int
    public let msg: String
    public let data: CategoryData?
    public struct CategoryData: Decodable {
        public let category: [GroupCategory]
    }
}

/// 推荐群聊信息(POST /v1/group/recommend/list 响应内 data.groups 元素)。
public struct RecommendGroup: Decodable {
    public let groupId: String
    public let name: String
    public let introduction: String?
    public let avatarUrl: String?
    public let headcount: Int
    public let categoryId: Int?
    public let category: String?
}

/// 推荐群聊列表响应。
public struct GroupRecommendResponse: Decodable {
    public let code: Int
    public let msg: String
    public let data: RecommendData?
    public struct RecommendData: Decodable {
        public let groups: [RecommendGroup]
    }
}
