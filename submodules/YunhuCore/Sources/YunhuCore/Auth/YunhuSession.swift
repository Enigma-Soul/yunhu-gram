import Foundation
import SwiftSignalKit

/// 云湖登录会话。一个实例对应一个已登录账号。
/// token 由登录接口返回;userId/name 通过登录后 `GET /v1/user/info` 获取(登录响应仅含 token)。
public struct YunhuSession: Codable, Equatable {
    public let userId: String
    public let token: String
    public let deviceId: String
    public let platform: YunhuPlatform
    public let name: String

    public init(userId: String, token: String, deviceId: String, platform: YunhuPlatform, name: String = "") {
        self.userId = userId
        self.token = token
        self.deviceId = deviceId
        self.platform = platform
        self.name = name
    }
}

/// 会话持久化抽象。由宿主 app 提供(Keychain / UserDefaults 等)。
/// YunhuCore 不内置具体存储实现,保持与 UI 层解耦。
public protocol YunhuSessionStore: AnyObject {
    func loadSession() -> YunhuSession?
    func saveSession(_ session: YunhuSession)
    func clearSession()
}

/// 内存版会话存储(测试 / 临时使用)。
public final class YunhuMemorySessionStore: YunhuSessionStore {
    private let atomic = Atomic<YunhuSession?>(value: nil)

    public init() {}

    public func loadSession() -> YunhuSession? {
        return self.atomic.with { $0 }
    }

    public func saveSession(_ session: YunhuSession) {
        let _ = self.atomic.swap(session)
    }

    public func clearSession() {
        let _ = self.atomic.swap(nil)
    }
}

/// UserDefaults 持久化版会话存储。
/// LiveContainer 下 UserDefaults 跨重启保留,app 重启后能恢复 token。
/// key 为 "yunhu_session",存 JSON 编码的 YunhuSession。
public final class YunhuUserDefaultsSessionStore: YunhuSessionStore {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "yunhu_session") {
        self.defaults = defaults
        self.key = key
    }

    public func loadSession() -> YunhuSession? {
        guard let data = defaults.data(forKey: key) else {
            return nil
        }
        return try? JSONDecoder().decode(YunhuSession.self, from: data)
    }

    public func saveSession(_ session: YunhuSession) {
        if let data = try? JSONEncoder().encode(session) {
            defaults.set(data, forKey: key)
        }
    }

    public func clearSession() {
        defaults.removeObject(forKey: key)
    }
}

// MARK: - 登录请求/响应 JSON 模型

/// 短信验证码登录请求(POST /v1/user/verification-login,JSON)。
struct VerificationLoginRequest: Encodable {
    let mobile: String
    let captcha: String
    let deviceId: String
    let platform: String
}

/// 邮箱密码登录请求(POST /v1/user/email-login,JSON)。
struct EmailLoginRequest: Encodable {
    let email: String
    let password: String
    let deviceId: String
    let platform: String
}

/// 退出登录请求(POST /v1/user/logout,JSON)。注意字段名为连字符 `device-id`。
struct LogoutRequest: Encodable {
    let deviceId: String

    enum CodingKeys: String, CodingKey {
        case deviceId = "device-id"
    }
}

/// 登录响应(verification-login / email-login 通用)。
struct LoginResponse: Decodable {
    let code: Int
    let msg: String
    let data: LoginData?

    struct LoginData: Decodable {
        let token: String
    }
}

/// 获取短信/邮箱验证码的通用响应(verification.md)。
struct VerificationCodeResponse: Decodable {
    let code: Int
    let msg: String
}

/// 人机验证图片(POST /v1/user/captcha)。
public struct YunhuCaptcha: Decodable {
    public let b64s: String   // 人机验证图片 Base64
    public let id: String     // 人机验证 ID
}

struct CaptchaResponse: Decodable {
    let code: Int
    let msg: String
    let data: YunhuCaptcha?
}

/// 获取短信验证码请求(POST /v1/verification/get-verification-code)。
struct GetSmsCodeRequest: Encodable {
    let mobile: String
    let code: String    // 人机验证校验码
    let id: String      // 人机验证 ID
    let platform: String
}

/// 获取邮箱验证码请求(POST /v1/verification/get-email-verification-code)。
struct GetEmailCodeRequest: Encodable {
    let email: String
    let typ: String     // forget_password-改密码;其他验证为空
    let code: String
    let id: String
}
