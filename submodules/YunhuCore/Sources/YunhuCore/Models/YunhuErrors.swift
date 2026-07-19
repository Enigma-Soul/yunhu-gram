import Foundation

/// YunhuCore 统一错误类型。
public enum YunhuError: Error {
    /// HTTP 层错误: 网络不可达、超时、非 2xx 状态码等。
    case httpError(statusCode: Int, body: Data?)

    /// 底层网络错误(URLError 等)。
    case network(Error)

    /// protobuf 编解码失败。
    case protobufDecode(Error)
    case protobufEncode(Error)

    /// JSON 编解码失败。
    case jsonDecode(Error)
    case jsonEncode(Error)

    /// 云湖业务状态错误: 服务端返回的 Status.code != 1,携带 code 与 msg。
    case apiStatus(code: Int, msg: String)

    /// 鉴权相关: 未登录、token 失效、登录失败等。
    case notAuthenticated
    case authFailed(message: String)

    /// WebSocket 错误。
    case webSocketClosed(code: Int, reason: String?)
    case webSocketError(Error)

    /// google.protobuf.Any 解包失败: 未知 type_url 或注册表无对应类型。
    case unknownAnyType(typeURL: String)

    /// 缺少必要参数。
    case invalidArgument(String)
}

extension YunhuError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .httpError(statusCode, body):
            if let body = body, let s = String(data: body, encoding: .utf8) {
                return "HTTP \(statusCode): \(s)"
            }
            return "HTTP \(statusCode)"
        case let .network(error):
            return "网络错误: \(error.localizedDescription)"
        case let .protobufDecode(error):
            return "protobuf 解码失败: \(error.localizedDescription)"
        case let .protobufEncode(error):
            return "protobuf 编码失败: \(error.localizedDescription)"
        case let .jsonDecode(error):
            return "JSON 解码失败: \(error.localizedDescription)"
        case let .jsonEncode(error):
            return "JSON 编码失败: \(error.localizedDescription)"
        case let .apiStatus(code, msg):
            return "云湖业务错误 [\(code)]: \(msg)"
        case .notAuthenticated:
            return "未登录"
        case let .authFailed(message):
            return "登录失败: \(message)"
        case let .webSocketClosed(code, reason):
            return "WebSocket 关闭 (code=\(code)\(reason.map { ", reason=\($0)" } ?? ""))"
        case let .webSocketError(error):
            return "WebSocket 错误: \(error.localizedDescription)"
        case let .unknownAnyType(typeURL):
            return "未知的 protobuf Any 类型: \(typeURL)"
        case let .invalidArgument(message):
            return "参数错误: \(message)"
        }
    }
}
