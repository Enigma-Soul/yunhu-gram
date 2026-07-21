import Foundation
import TelegramApi
import MtProtoKit
import SwiftSignalKit
import Postbox
#if canImport(Darwin)
import Darwin
#endif
import YunhuCore

// 云湖登录适配层:把 YunhuAuth 的登录结果转换为 TelegramCore 期望的
// Api.auth.Authorization(含 Api.User),使现有 AuthorizationSequenceController
// 的登录成功路径(state -> AuthorizedAccountState)原样工作,无需改 UI。
//
// 阶段 A 最小闭环:验证码登录(/v1/user/verification-login)+ 邮箱密码登录。

/// 全局 YunhuCore 持有(单账号单例)。由 AppDelegate 启动时创建并注入,
/// Authorization.swift 登录与 Network.swift 拦截时取用。
public let yunhuCoreAtomic = Atomic<YunhuCore?>(value: nil)

/// 安装全局 YunhuCore 实例(应用启动时调用)。
public func installYunhuCore(_ core: YunhuCore) {
    _ = yunhuCoreAtomic.swap(core)
    YunhuLog.log("YunhuCore installed")
}

/// 获取已安装的 YunhuCore(未安装返回 nil)。
public func yunhuCore() -> YunhuCore? {
    return yunhuCoreAtomic.with { $0 }
}

/// 生成云湖登录用的 deviceId。取 account basePath 末段 + 固定前缀,
/// 保证同设备稳定(TelegramCore 不能用 UIKit 的 identifierForVendor)。
public func yunhuDeviceId(basePath: String) -> String {
    let lastComponent = (basePath as NSString).lastPathComponent
    return "yh-" + lastComponent
}

/// 清洗手机号为云湖格式:纯数字,无国家码。
/// 云湖要求 11 位(中国大陆),输入可能是 "+86 155..." / "86155..." / "155...",
/// 统一输出纯数字;若以 86 开头且长度 13,去掉前导 86。
public func yunhuNormalizeMobile(_ raw: String) -> String {
    var digits = ""
    for ch in raw where ch.isNumber {
        digits.append(ch)
    }
    if digits.hasPrefix("86") && digits.count == 13 {
        digits = String(digits.dropFirst(2))
    }
    return digits
}

/// 把云湖 userId(数字字符串)转为 Int64(Telegram PeerId.Id)。
/// 必须截断到 56 位以内:PeerId.Id._internalFromInt64Value 的 assert 要求
/// rawValue == rawValue & 0x00FFFFFFFFFFFFFF(否则 debug 构建直接 assertionFailure)。
/// 非数字 ID 用 FNV-1a hash 映射到 Int64 正区间,保证稳定且唯一性足够。
public func yunhuUserIdToInt64(_ userId: String) -> Int64 {
    if let value = Int64(userId) {
        return value & 0x00FFFFFFFFFFFFFF
    }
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

/// 云湖验证码登录:用手机号+验证码调 YunhuAuth,返回 Api.auth.Authorization。
/// 供 authorizeWithCode 替换原 auth.signIn 使用。失败映射为 AuthorizationCodeVerificationError。
public func yunhuLoginWithCode(yunhuCore: YunhuCore, mobile: String, code: String, deviceId: String) -> Signal<Api.auth.Authorization, AuthorizationCodeVerificationError> {
    let normalizedMobile = yunhuNormalizeMobile(mobile)
    YunhuLog.log("loginWithCode mobile=\(normalizedMobile) deviceId=\(deviceId)")
    return yunhuCore.auth.loginWithVerificationCode(mobile: normalizedMobile, captcha: code, deviceId: deviceId)
    |> mapError { error -> AuthorizationCodeVerificationError in
        YunhuLog.error("loginWithCode failed: \(error)")
        return yunhuMapAuthError(error)
    }
    |> map { session -> Api.auth.Authorization in
        YunhuLog.log("loginWithCode success userId=\(session.userId)")
        return yunhuAuthorization(from: YunhuUserInfoSnapshot(
            userId: session.userId,
            name: session.name,
            avatarURL: "",
            phone: normalizedMobile,
            email: ""
        ), phone: normalizedMobile)
    }
}

/// 云湖邮箱密码登录:返回 Api.auth.Authorization。供邮箱登录入口使用。
public func yunhuLoginWithEmail(yunhuCore: YunhuCore, email: String, password: String, deviceId: String) -> Signal<Api.auth.Authorization, AuthorizationCodeVerificationError> {
    YunhuLog.log("loginWithEmail email=\(email) deviceId=\(deviceId)")
    return yunhuCore.auth.loginWithEmailPassword(email: email, password: password, deviceId: deviceId)
    |> mapError { error -> AuthorizationCodeVerificationError in
        YunhuLog.error("loginWithEmail failed: \(error)")
        return yunhuMapAuthError(error)
    }
    |> map { session -> Api.auth.Authorization in
        YunhuLog.log("loginWithEmail success userId=\(session.userId)")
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
    YunhuLog.log("getCaptcha")
    return core.auth.getCaptcha()
    |> map { captcha -> YunhuCaptcha in
        YunhuLog.log("getCaptcha success id=\(captcha.id)")
        return captcha
    }
}

/// 云湖发送短信验证码:调 YunhuAuth.getSmsCode。
/// 需先 yunhuGetCaptcha 获取人机验证图片,用户输入 captchaCode 后传入。
/// 成功即完成(云湖无 phoneCodeHash 概念),由调用方设置 confirmationCodeEntry 状态。
public func yunhuSendSmsCode(yunhuCore: YunhuCore, mobile: String, captchaCode: String, captchaId: String) -> Signal<Void, AuthorizationCodeRequestError> {
    let normalizedMobile = yunhuNormalizeMobile(mobile)
    YunhuLog.log("sendSmsCode mobile=\(normalizedMobile) captchaId=\(captchaId)")
    return yunhuCore.auth.getSmsCode(mobile: normalizedMobile, captchaCode: captchaCode, captchaId: captchaId)
    |> mapError { error -> AuthorizationCodeRequestError in
        YunhuLog.error("sendSmsCode failed: \(error)")
        switch error {
        case let .apiStatus(code, msg):
            return .generic(info: (code, msg))
        default:
            return .generic(info: nil)
        }
    }
    |> map { _ -> Void in
        YunhuLog.log("sendSmsCode success")
    }
}

/// 云湖 phoneCodeHash 占位符。云湖无此概念,authorizeWithCode 云湖分支不使用 hash,
/// 此值仅用于填充 confirmationCodeEntry 状态(满足 Telegram 状态机字段要求)。
public let yunhuPhoneCodeHashPlaceholder = "yunhu"

// MARK: - 内部

/// 云湖登录错误 -> AuthorizationCodeVerificationError 统一映射。
/// 验证码/密码相关错误报 invalidCode,其余报 generic。
private func yunhuMapAuthError(_ error: YunhuError) -> AuthorizationCodeVerificationError {
    switch error {
    case let .authFailed(message):
        if message.contains("验证码") || message.contains("code") || message.contains("captcha") || message.contains("密码") || message.contains("password") {
            return .invalidCode
        }
        return .generic
    case let .apiStatus(code, msg):
        if msg.contains("验证码") || msg.contains("code") || msg.contains("captcha") || msg.contains("密码") || msg.contains("password") || code == 401 {
            return .invalidCode
        }
        return .generic
    default:
        return .generic
    }
}

// MARK: - 崩溃捕获

/// 安装未捕获异常处理器 + 关键信号处理,把崩溃信息通过 YunhuLog 写入 os_log。
/// LiveContainer 下拿不到系统 crash report(.ips),这样能在设备日志看到崩溃原因与堆栈。
/// 仅用于诊断,不改变崩溃行为(记录后仍让进程终止)。
public func yunhuInstallCrashCapture() {
    NSSetUncaughtExceptionHandler { exception in
        YunhuLog.fault("CRASH: \(exception.name.rawValue) - \(exception.reason ?? "")")
        YunhuLog.fault("stack: \(exception.callStackSymbols.joined(separator: "\n"))")
    }
    let signals: [Int32] = [SIGABRT, SIGSEGV, SIGILL, SIGBUS, SIGFPE, SIGPIPE]
    for sig in signals {
        signal(sig) { sigNum in
            YunhuLog.fault("CRASH: signal \(sigNum)")
            signal(sigNum, SIG_DFL)
            raise(sigNum)
        }
    }
}
