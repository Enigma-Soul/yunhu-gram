import Foundation
import TelegramApi
import MtProtoKit
import SwiftSignalKit
import Postbox
import YunhuCore

// 云湖登录适配层:把 YunhuAuth 的登录结果转换为 TelegramCore 期望的
// Api.auth.Authorization(含 Api.User),使现有 AuthorizationSequenceController
// 的登录成功路径(state -> AuthorizedAccountState)原样工作,无需改 UI。
//
// 阶段 A 最小闭环:验证码登录(/v1/user/verification-login)。
// MTProto 的 auth.signIn 代码保留注释,待阶段 C 统一移除。

/// 全局 YunhuCore 持有(多账号场景用字典按 accountId 索引)。
/// 阶段 A 暂用单账号单例:云湖一个设备通常一个账号。
/// 由 AppDelegate/应用启动时创建并注入,Authorization.swift 登录时取用。
public let yunhuCoreAtomic = Atomic<YunhuCore?>(value: nil)

/// 安装全局 YunhuCore 实例(应用启动时调用)。
public func installYunhuCore(_ core: YunhuCore) {
    let _ = yunhuCoreAtomic.swap(core)
}

/// 获取已安装的 YunhuCore(未安装则 fatal,提示启动流程遗漏注入)。
public func yunhuCore() -> YunhuCore? {
    return yunhuCoreAtomic.with { $0 }
}

/// 生成云湖登录用的 deviceId。云湖 deviceId 可自定义,此处用 account basePath
/// 派生稳定值(TelegramCore 不能用 UIKit 的 identifierForVendor)。
public func yunhuDeviceId(basePath: String) -> String {
    // 取 basePath 末段 + 固定前缀,保证同设备稳定。
    let lastComponent = (basePath as NSString).lastPathComponent
    return "yh-" + lastComponent
}

/// 清洗手机号为云湖格式:纯数字,无国家码。
/// 云湖要求手机号不带 +86 前缀,仅 11 位(中国大陆)。
/// 输入可能是 "+86 155 3218 7192" 或 "8615532187192" 或 "15532187192",
/// 统一输出纯数字;若以 86 开头且长度 13,去掉前导 86。
public func yunhuNormalizeMobile(_ raw: String) -> String {
    // 去所有非数字字符。
    var digits = ""
    for ch in raw {
        if ch.isNumber {
            digits.append(ch)
        }
    }
    // 中国大陆:86 + 11 位 = 13 位,去掉前导 86。
    if digits.hasPrefix("86") && digits.count == 13 {
        digits = String(digits.dropFirst(2))
    }
    return digits
}

/// 把云湖 userId(数字字符串)转为 Int64(Telegram PeerId.Id)。
/// 云湖 userId 为纯数字字符串,直接解析;非数字时回退到稳定 hash,保证同 userId 映射一致。
/// 必须截断到 56 位以内:PeerId.Id._internalFromInt64Value 的 assert 要求
/// rawValue == rawValue & 0x00FFFFFFFFFFFFFF(否则 debug 构建直接 assertionFailure 崩溃)。
public func yunhuUserIdToInt64(_ userId: String) -> Int64 {
    if let value = Int64(userId) {
        return value & 0x00FFFFFFFFFFFFFF
    }
    // 非数字 ID:用 FNV-1a hash 映射到 Int64 正区间,保证稳定且唯一性足够。
    var hash: UInt64 = 0xcbf29ce484222325
    for byte in userId.utf8 {
        hash ^= UInt64(byte)
        hash &*= 0x100000001b3
    }
    return Int64(bitPattern: hash & 0x00FFFFFFFFFFFFFF)
}

/// 用云湖登录会话构造一个最小合法的 Api.auth.Authorization。
/// 字段从 YunhuUserInfoSnapshot 填充,其余置空/默认。
public func yunhuAuthorization(from info: YunhuUserInfoSnapshot, phone: String?) -> Api.auth.Authorization {
    let userId = yunhuUserIdToInt64(info.userId)
    let user = Api.User.user(.init(
        flags: 0,
        flags2: 0,
        id: userId,
        accessHash: nil,
        firstName: info.name.isEmpty ? "云湖用户" : info.name,
        lastName: nil,
        username: nil,
        phone: phone,
        photo: .userProfilePhotoEmpty,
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
    return .authorization(.init(
        flags: 0,
        otherwiseReloginDays: nil,
        tmpSessions: nil,
        futureAuthToken: nil,
        user: user
    ))
}

/// 云湖验证码登录:用手机号+验证码调 YunhuAuth,返回伪造的 Api.auth.Authorization。
/// 供 authorizeWithCode 替换原 account.network.request(auth.signIn) 使用。
///
/// - Parameters:
///   - yunhuCore: 已创建的 YunhuCore 实例(由 Account 持有)。
///   - mobile: 手机号(含国家码)。
///   - code: 短信验证码。
///   - deviceId: 设备唯一标识。
/// - Returns: 成功返回 Api.auth.Authorization;失败映射为 AuthorizationCodeVerificationError。
public func yunhuLoginWithCode(yunhuCore: YunhuCore, mobile: String, code: String, deviceId: String) -> Signal<Api.auth.Authorization, AuthorizationCodeVerificationError> {
    let normalizedMobile = yunhuNormalizeMobile(mobile)
    YunhuLog.log("[yunhu] yunhuLoginWithCode start mobile=\(normalizedMobile) deviceId=\(deviceId)")
    return yunhuCore.auth.loginWithVerificationCode(mobile: normalizedMobile, captcha: code, deviceId: deviceId)
    |> mapError { error -> AuthorizationCodeVerificationError in
        YunhuLog.error("[yunhu] yunhuLoginWithCode error: \(error)")
        switch error {
        case let .authFailed(message):
            // 云湖登录失败,按错误信息精确映射。
            if message.contains("验证码") || message.contains("code") || message.contains("captcha") {
                return .invalidCode
            }
            return .generic
        case let .apiStatus(statusCode, msg):
            // 仅验证码相关错误才报 invalidCode,其余(apiStatus 但登录后 user/info 失败等)报 generic。
            if msg.contains("验证码") || msg.contains("code") || msg.contains("captcha") || statusCode == 401 {
                return .invalidCode
            }
            return .generic
        default:
            return .generic
        }
    }
    |> map { session -> Api.auth.Authorization in
        // 登录成功后 YunhuAuth 已自动 fetchUserInfo,name 存入 session。
        YunhuLog.log("[yunhu] yunhuLoginWithCode success userId=\(session.userId) name=\(session.name)")
        return yunhuAuthorization(from: YunhuUserInfoSnapshot(
            userId: session.userId,
            name: session.name,
            avatarURL: "",
            phone: normalizedMobile,
            email: ""
        ), phone: normalizedMobile)
    }
}

/// 云湖邮箱密码登录:返回伪造的 Api.auth.Authorization。
/// 供邮箱登录入口使用(阶段 A 后续接入 AuthorizationUI 邮箱分支)。
public func yunhuLoginWithEmail(yunhuCore: YunhuCore, email: String, password: String, deviceId: String) -> Signal<Api.auth.Authorization, AuthorizationCodeVerificationError> {
    YunhuLog.log("[yunhu] yunhuLoginWithEmail start email=\(email) deviceId=\(deviceId)")
    return yunhuCore.auth.loginWithEmailPassword(email: email, password: password, deviceId: deviceId)
    |> mapError { error -> AuthorizationCodeVerificationError in
        YunhuLog.error("[yunhu] yunhuLoginWithEmail error: \(error)")
        switch error {
        case let .authFailed(message):
            if message.contains("密码") || message.contains("password") {
                return .invalidCode
            }
            return .generic
        default:
            return .generic
        }
    }
    |> map { session -> Api.auth.Authorization in
        YunhuLog.log("[yunhu] yunhuLoginWithEmail success userId=\(session.userId) name=\(session.name)")
        return yunhuAuthorization(from: YunhuUserInfoSnapshot(
            userId: session.userId,
            name: session.name,
            avatarURL: "",
            phone: "",
            email: email
        ), phone: nil)
    }
}

/// 云湖获取人机验证图片(POST /v1/user/captcha)。返回 base64 图片与 id。
/// 供 phone 页发码前显示,用户输入 captcha 后随 getSmsCode 一起提交。
public func yunhuGetCaptcha() -> Signal<YunhuCaptcha, YunhuError> {
    guard let core = yunhuCore() else {
        return .fail(.notAuthenticated)
    }
    YunhuLog.log("[yunhu] getCaptcha start")
    return core.auth.getCaptcha()
    |> mapError { error -> YunhuError in
        YunhuLog.error("[yunhu] getCaptcha error: \(error)")
        return error
    }
    |> map { captcha -> YunhuCaptcha in
        YunhuLog.log("[yunhu] getCaptcha success id=\(captcha.id) b64s_len=\(captcha.b64s.count)")
        return captcha
    }
}

/// 云湖发送短信验证码:调 YunhuAuth.getSmsCode。
/// 需要先 yunhuGetCaptcha 获取人机验证图片,用户输入 captchaCode 后传入。
/// 成功即完成(云湖无 phoneCodeHash 概念)。
/// 返回 Void,由调用方设置 confirmationCodeEntry 状态(hash 占位)。
public func yunhuSendSmsCode(yunhuCore: YunhuCore, mobile: String, captchaCode: String, captchaId: String) -> Signal<Void, AuthorizationCodeRequestError> {
    let normalizedMobile = yunhuNormalizeMobile(mobile)
    YunhuLog.log("[yunhu] sendSmsCode mobile=\(normalizedMobile) captchaId=\(captchaId) captchaCode=\(captchaCode)")
    return yunhuCore.auth.getSmsCode(mobile: normalizedMobile, captchaCode: captchaCode, captchaId: captchaId)
    |> mapError { error -> AuthorizationCodeRequestError in
        YunhuLog.error("[yunhu] sendSmsCode error: \(error)")
        switch error {
        case let .apiStatus(code, msg):
            return .generic(info: (code, msg))
        default:
            return .generic(info: nil)
        }
    }
    |> map { _ -> Void in
        YunhuLog.log("[yunhu] sendSmsCode success")
    }
}

/// 云湖 phoneCodeHash 占位符。云湖无此概念,authorizeWithCode 云湖分支不使用 hash,
/// 此值仅用于填充 confirmationCodeEntry 状态(满足 Telegram 状态机字段要求)。
public let yunhuPhoneCodeHashPlaceholder = "yunhu"
