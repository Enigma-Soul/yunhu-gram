import Foundation
import SwiftProtobuf

/// 云湖 protobuf 响应的状态码承载协议。
///
/// 云湖业务响应统一含 `status: Status{code,msg}` 字段,成功码为 code==1。
/// 此协议让泛型 helper(如 `YunhuGroupApi.protobufChecked`)能统一检查 Status.code,
/// 无需在每个调用点重复 `if response.status.code != 1` 守卫。
public protocol YunhuStatusedResponse: Message {
    var status: Yh_Status { get }
}

// MARK: - 生成响应类型的协议 conformance
// full.pb.swift 为生成代码不可手改,在此用 extension 补 conformance。
// 列表对应 full.proto 中所有含 `Status status = 1;` 字段的响应消息。

extension Yh_StatusResponse: YunhuStatusedResponse {}
extension Yh_AddressBookListResponse: YunhuStatusedResponse {}
extension Yh_BoardResponse: YunhuStatusedResponse {}
extension Yh_BotInfoResponse: YunhuStatusedResponse {}
extension Yh_BotListResponse: YunhuStatusedResponse {}
extension Yh_ConversationListResponse: YunhuStatusedResponse {}
extension Yh_CreateBotResponse: YunhuStatusedResponse {}
extension Yh_CreateGroupResponse: YunhuStatusedResponse {}
extension Yh_GetBotInstructionResponse: YunhuStatusedResponse {}
extension Yh_GetSelfMedal: YunhuStatusedResponse {}
extension Yh_GetUserResponse: YunhuStatusedResponse {}
extension Yh_GroupInfoResponse: YunhuStatusedResponse {}
extension Yh_InfoAddFriendResponse: YunhuStatusedResponse {}
extension Yh_JoinGroupListResponse: YunhuStatusedResponse {}
extension Yh_ListFollowerResponse: YunhuStatusedResponse {}
extension Yh_ListMemberResponse: YunhuStatusedResponse {}
extension Yh_ListMsgResponse: YunhuStatusedResponse {}
extension Yh_RequestListResponse: YunhuStatusedResponse {}
extension Yh_UserInfo: YunhuStatusedResponse {}
