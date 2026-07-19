import Foundation
import SwiftProtobuf
import SwiftSignalKit

/// 云湖 HTTP 客户端: 封装 JSON 与 protobuf 两种请求路径。
///
/// - token 由 `YunhuAuth` 注入,每次请求自动带 `token` 头。
/// - 媒体下载(及部分接口)需带 `Referer: http://myapp.jwznb.com` 否则 403。
/// - 异步返回 SwiftSignalKit 的 `Signal`;HTTP/编解码错误统一映射为 `YunhuError`。
///   业务层 `Status.code != 1` 不在此处理,由各资源 API 自行检查。
public final class YunhuHttpClient {
    private let session: URLSession
    private let baseURL: URL
    private let tokenAtomic = Atomic<String?>(value: nil)

    public init(baseURL: URL = YunhuConstants.httpBaseURL, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.session = session ?? YunhuHttpClient.defaultSession()
    }

    /// 由 `YunhuAuth` 调用,设置/清除鉴权 token。
    public func setToken(_ token: String?) {
        self.tokenAtomic.swap(token)
    }

    public var hasToken: Bool {
        return self.tokenAtomic.with { $0 != nil }
    }

    // MARK: - Protobuf 请求

    /// 发送 protobuf 请求: 请求体 = `request` 序列化,响应按 `Resp` 解码。
    public func protobuf<Req: Message, Resp: Message>(
        path: String,
        method: String = "POST",
        request: Req,
        responseType: Resp.Type
    ) -> Signal<Resp, YunhuError> {
        let data: Data
        do {
            data = try request.serializedData()
        } catch {
            return .fail(.protobufEncode(error))
        }
        return self.dataRequest(path: path, method: method, body: data, contentType: "application/x-protobuf")
        |> mapToSignal(Self.decodeProtobuf(Resp.self))
    }

    /// 无请求体的 protobuf 响应请求(如 `GET /v1/user/info`)。
    public func protobuf<Resp: Message>(
        path: String,
        method: String = "GET",
        responseType: Resp.Type
    ) -> Signal<Resp, YunhuError> {
        return self.dataRequest(path: path, method: method, body: nil, contentType: "application/x-protobuf")
        |> mapToSignal(Self.decodeProtobuf(Resp.self))
    }

    // MARK: - JSON 请求

    public func json<Req: Encodable, Resp: Decodable>(
        path: String,
        method: String = "POST",
        body: Req,
        responseType: Resp.Type,
        referer: String? = nil
    ) -> Signal<Resp, YunhuError> {
        let data: Data
        do {
            data = try JSONEncoder().encode(body)
        } catch {
            return .fail(.jsonEncode(error))
        }
        return self.dataRequest(path: path, method: method, body: data, contentType: "application/json", referer: referer)
        |> mapToSignal(Self.decodeJSON(Resp.self))
    }

    public func json<Resp: Decodable>(
        path: String,
        method: String = "GET",
        responseType: Resp.Type,
        referer: String? = nil
    ) -> Signal<Resp, YunhuError> {
        return self.dataRequest(path: path, method: method, body: nil, contentType: "application/json", referer: referer)
        |> mapToSignal(Self.decodeJSON(Resp.self))
    }

    // MARK: - 媒体下载

    /// 下载媒体(带 `Referer`,绕过 403)。返回原始 `Data`。
    public func download(url: URL, referer: String = YunhuConstants.mediaReferer) -> Signal<Data, YunhuError> {
        return Signal { subscriber in
            var request = URLRequest(url: url)
            request.setValue(referer, forHTTPHeaderField: "Referer")
            YunhuLog.log("GET \(url.lastPathComponent)")
            let task = self.session.dataTask(with: request) { data, response, error in
                switch Self.handleResponse(data: data, response: response, error: error) {
                case let .success(result):
                    YunhuLog.log("GET \(url.lastPathComponent) -> \(result.count) bytes")
                    subscriber.putNext(result)
                    subscriber.putCompletion()
                case let .failure(error):
                    YunhuLog.error("GET \(url.lastPathComponent) failed: \(error)")
                    subscriber.putError(error)
                }
            }
            task.resume()
            return ActionDisposable { task.cancel() }
        }
    }

    // MARK: - Core

    /// 构造并发送 URL 请求,返回原始响应 Data。
    private func dataRequest(
        path: String,
        method: String,
        body: Data?,
        contentType: String,
        referer: String? = nil
    ) -> Signal<Data, YunhuError> {
        return Signal { subscriber in
            let url = URL(string: self.baseURL.absoluteString + path)!
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            request.setValue(contentType, forHTTPHeaderField: "Accept")
            if let referer = referer {
                request.setValue(referer, forHTTPHeaderField: "Referer")
            }
            if let token = self.tokenAtomic.with({ $0 }) {
                request.setValue(token, forHTTPHeaderField: YunhuConstants.tokenHeader)
            }
            request.httpBody = body
            YunhuLog.log("HTTP \(method) \(path)")
            let task = self.session.dataTask(with: request) { data, response, error in
                switch Self.handleResponse(data: data, response: response, error: error) {
                case let .success(result):
                    YunhuLog.log("HTTP \(method) \(path) -> \(result.count) bytes")
                    subscriber.putNext(result)
                    subscriber.putCompletion()
                case let .failure(error):
                    YunhuLog.error("HTTP \(method) \(path) failed: \(error)")
                    subscriber.putError(error)
                }
            }
            task.resume()
            return ActionDisposable { task.cancel() }
        }
    }

    /// 统一的 URL 响应处理: error / 非 HTTP / 非 2xx / 空 body 分别映射为对应的 `YunhuError`,
    /// 成功返回响应 Data。供 `dataRequest` 与 `download` 共用,避免重复的四步守卫。
    private static func handleResponse(data: Data?, response: URLResponse?, error: Error?) -> Result<Data, YunhuError> {
        if let error = error {
            return .failure(.network(error))
        }
        guard let http = response as? HTTPURLResponse else {
            return .failure(.httpError(statusCode: 0, body: data))
        }
        guard (200..<300).contains(http.statusCode) else {
            return .failure(.httpError(statusCode: http.statusCode, body: data))
        }
        guard let data = data else {
            return .failure(.httpError(statusCode: http.statusCode, body: nil))
        }
        return .success(data)
    }

    /// protobuf 响应解码。
    private static func decodeProtobuf<Resp: Message>(_ type: Resp.Type) -> (Data) -> Signal<Resp, YunhuError> {
        return { data in
            do {
                return .single(try Resp(serializedBytes: data))
            } catch {
                return .fail(.protobufDecode(error))
            }
        }
    }

    /// JSON 响应解码。
    private static func decodeJSON<Resp: Decodable>(_ type: Resp.Type) -> (Data) -> Signal<Resp, YunhuError> {
        return { data in
            do {
                return .single(try JSONDecoder().decode(Resp.self, from: data))
            } catch {
                return .fail(.jsonDecode(error))
            }
        }
    }

    private static func defaultSession() -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
    }
}
