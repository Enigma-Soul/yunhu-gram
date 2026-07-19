import Foundation
import SwiftSignalKit

/// 云湖鉴权与账号管理。
///
/// 登录流程:
/// 1. (可选)`getCaptcha()` 拿人机验证图片 -> 用户输入校验码。
/// 2. `getSmsCode()` / `getEmailCode()` 发送短信/邮件验证码。
/// 3. `loginWithVerificationCode()` 或 `loginWithEmailPassword()` 拿到 token。
/// 4. 登录后自动 `GET /v1/user/info` 取 userId,组装 `YunhuSession` 并持久化;
///    同时把 token 注入 httpClient,供后续接口使用。
///
/// 已登录的会话可用 `restoreSession()` 恢复(跳过登录,直接注入 token)。
public final class YunhuAuth {
    private let httpClient: YunhuHttpClient
    private let store: YunhuSessionStore
    private let sessionAtomic = Atomic<YunhuSession?>(value: nil)

    public init(httpClient: YunhuHttpClient, store: YunhuSessionStore) {
        self.httpClient = httpClient
        self.store = store
        // 启动时尝试恢复已存会话。
        if let saved = store.loadSession() {
            let _ = self.sessionAtomic.swap(saved)
            self.httpClient.setToken(saved.token)
        }
    }

    /// 当前会话(已登录则非空)。
    public var session: YunhuSession? {
        return self.sessionAtomic.with { $0 }
    }

    public var isLoggedIn: Bool {
        return self.sessionAtomic.with { $0 != nil }
    }

    // MARK: - 人机验证 / 验证码

    /// 获取人机验证图片(POST /v1/user/captcha)。
    public func getCaptcha() -> Signal<YunhuCaptcha, YunhuError> {
        return self.httpClient.json(
            path: "/v1/user/captcha",
            method: "POST",
            body: EmptyBody(),
            responseType: CaptchaResponse.self
        )
        |> mapThrowing { response -> YunhuCaptcha in
            // user.md 中验证码接口 code==1 表示成功。
            guard response.code == 1, let captcha = response.data else {
                throw YunhuError.apiStatus(code: response.code, msg: response.msg)
            }
            return captcha
        }
    }

    /// 发送短信验证码(POST /v1/verification/get-verification-code)。
    public func getSmsCode(mobile: String, captchaCode: String, captchaId: String, platform: YunhuPlatform = .ios) -> Signal<Void, YunhuError> {
        let body = GetSmsCodeRequest(mobile: mobile, code: captchaCode, id: captchaId, platform: platform.rawValue)
        return self.httpClient.json(
            path: "/v1/verification/get-verification-code",
            body: body,
            responseType: VerificationCodeResponse.self
        )
        |> mapThrowing { response -> Void in
            guard response.code == 1 else {
                throw YunhuError.apiStatus(code: response.code, msg: response.msg)
            }
        }
    }

    /// 发送邮箱验证码(POST /v1/verification/get-email-verification-code)。
    /// `typ` 仅改密码时传 "forget_password",其余验证传空串。
    public func getEmailCode(email: String, captchaCode: String, captchaId: String, typ: String = "") -> Signal<Void, YunhuError> {
        let body = GetEmailCodeRequest(email: email, typ: typ, code: captchaCode, id: captchaId)
        return self.httpClient.json(
            path: "/v1/verification/get-email-verification-code",
            body: body,
            responseType: VerificationCodeResponse.self
        )
        |> mapThrowing { response -> Void in
            guard response.code == 1 else {
                throw YunhuError.apiStatus(code: response.code, msg: response.msg)
            }
        }
    }

    // MARK: - 登录

    /// 短信验证码登录(POST /v1/user/verification-login)。
    /// 成功后自动取 userId 并持久化会话。
    public func loginWithVerificationCode(mobile: String, captcha: String, deviceId: String, platform: YunhuPlatform = .ios) -> Signal<YunhuSession, YunhuError> {
        let body = VerificationLoginRequest(mobile: mobile, captcha: captcha, deviceId: deviceId, platform: platform.rawValue)
        return self.httpClient.json(
            path: "/v1/user/verification-login",
            body: body,
            responseType: LoginResponse.self
        )
        |> mapToSignal { response -> Signal<YunhuSession, YunhuError> in
            guard response.code == 1, let token = response.data?.token else {
                return .fail(.authFailed(message: response.msg))
            }
            return self.completeLogin(token: token, deviceId: deviceId, platform: platform)
        }
    }

    /// 邮箱密码登录(POST /v1/user/email-login)。
    public func loginWithEmailPassword(email: String, password: String, deviceId: String, platform: YunhuPlatform = .ios) -> Signal<YunhuSession, YunhuError> {
        let body = EmailLoginRequest(email: email, password: password, deviceId: deviceId, platform: platform.rawValue)
        return self.httpClient.json(
            path: "/v1/user/email-login",
            body: body,
            responseType: LoginResponse.self
        )
        |> mapToSignal { response -> Signal<YunhuSession, YunhuError> in
            guard response.code == 1, let token = response.data?.token else {
                return .fail(.authFailed(message: response.msg))
            }
            return self.completeLogin(token: token, deviceId: deviceId, platform: platform)
        }
    }

    /// 恢复已存会话(跳过登录)。注入 token,验证有效性(取 user/info)。
    public func restoreSession() -> Signal<YunhuSession, YunhuError> {
        guard let saved = self.sessionAtomic.with({ $0 }) else {
            return .fail(.notAuthenticated)
        }
        self.httpClient.setToken(saved.token)
        return self.fetchUserInfo()
        |> map { info -> YunhuSession in
            // 用服务端返回的最新 userId/name 校正本地会话。
            let updated = YunhuSession(userId: info.userId, token: saved.token, deviceId: saved.deviceId, platform: saved.platform, name: info.name)
            let _ = self.sessionAtomic.swap(updated)
            self.store.saveSession(updated)
            return updated
        }
    }

    /// 退出登录(POST /v1/user/logout)。成功后清除本地会话与 token。
    public func logout() -> Signal<Void, YunhuError> {
        guard let session = self.sessionAtomic.with({ $0 }) else {
            return .fail(.notAuthenticated)
        }
        let body = LogoutRequest(deviceId: session.deviceId)
        return self.httpClient.json(
            path: "/v1/user/logout",
            body: body,
            responseType: VerificationCodeResponse.self
        )
        |> mapThrowing { response -> Void in
            guard response.code == 1 else {
                throw YunhuError.apiStatus(code: response.code, msg: response.msg)
            }
            self.httpClient.setToken(nil)
            let _ = self.sessionAtomic.swap(nil)
            self.store.clearSession()
        }
    }

    // MARK: - 用户信息(供 restore / 顶层入口使用)

    /// 获取自身信息(GET /v1/user/info,protobuf)。返回简化的 userId/name。
    public func fetchUserInfo() -> Signal<YunhuUserInfoSnapshot, YunhuError> {
        return self.httpClient.protobuf(
            path: "/v1/user/info",
            method: "GET",
            responseType: Yh_UserInfo.self
        )
        |> mapThrowing { info -> YunhuUserInfoSnapshot in
            guard info.status.code == 1 else {
                throw YunhuError.apiStatus(code: Int(info.status.code), msg: info.status.msg)
            }
            return YunhuUserInfoSnapshot(
                userId: info.data.id,
                name: info.data.name,
                avatarURL: info.data.avatarURL,
                phone: info.data.phone,
                email: info.data.email
            )
        }
    }

    // MARK: - 内部

    /// 登录拿到 token 后:注入 token -> 取 userId -> 组装并持久化会话。
    private func completeLogin(token: String, deviceId: String, platform: YunhuPlatform) -> Signal<YunhuSession, YunhuError> {
        self.httpClient.setToken(token)
        // 容错:token 已拿到即视为登录成功。fetchUserInfo 失败(如 protobuf 解析、
        // status 码差异)不阻断登录,用占位 userId/name,后续可补拉。
        return self.fetchUserInfo()
        |> map { info -> YunhuSession in
            let session = YunhuSession(userId: info.userId, token: token, deviceId: deviceId, platform: platform, name: info.name)
            let _ = self.sessionAtomic.swap(session)
            self.store.saveSession(session)
            return session
        }
        |> `catch` { _ -> Signal<YunhuSession, YunhuError> in
            // fetchUserInfo 失败:用 token 派生占位 userId(token 前 8 位 hash)。
            // 登录本身已成功,不应因 user/info 拉取失败而报错。
            // 截断到 56 位:宿主侧 PeerId.Id 要求 rawValue & 0x00FFFFFFFFFFFFFF。
            let placeholderUserId = String(UInt64(Int64(token.hashValue)) & 0x00FFFFFFFFFFFFFF)
            let session = YunhuSession(userId: placeholderUserId, token: token, deviceId: deviceId, platform: platform, name: "")
            let _ = self.sessionAtomic.swap(session)
            self.store.saveSession(session)
            return .single(session)
        }
    }
}

/// 自身信息快照(从 Yh_UserInfo 简化而来,供适配层使用)。
public struct YunhuUserInfoSnapshot: Equatable {
    public let userId: String
    public let name: String
    public let avatarURL: String
    public let phone: String
    public let email: String

    public init(userId: String, name: String, avatarURL: String, phone: String, email: String) {
        self.userId = userId
        self.name = name
        self.avatarURL = avatarURL
        self.phone = phone
        self.email = email
    }
}

/// 空 JSON 请求体占位(如 captcha 接口无请求体)。
struct EmptyBody: Encodable {}
