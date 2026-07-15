import Foundation
import SwiftSignalKit

/// 媒体上传类型 -> 对应的七牛 token 接口与消息 content 字段。
public enum YunhuMediaKind {
    case image      // /v1/misc/qiniu-token        -> MsgContent.image_url
    case audio      // /v1/misc/qiniu-token-audio  -> MsgContent.audio_url
    case file       // /v1/misc/qiniu-token2       -> MsgContent.file_url
    case video      // /v1/misc/qiniu-token-video  -> MsgContent.video_url
    case groupDisk  // /v1/misc/qiniu-token-group-disk (群网盘)

    /// 获取上传 token 的接口路径。
    var tokenPath: String {
        switch self {
        case .image:     return "/v1/misc/qiniu-token"
        case .audio:     return "/v1/misc/qiniu-token-audio"
        case .file:      return "/v1/misc/qiniu-token2"
        case .video:     return "/v1/misc/qiniu-token-video"
        case .groupDisk: return "/v1/misc/qiniu-token-group-disk"
        }
    }
}

/// 七牛上传结果:成功后返回 key(填入消息内容字段)与完整可访问 URL(下载/预览用)。
public struct YunhuUploadResult: Equatable {
    public let key: String
    public let url: URL
}

/// 媒体功能路由(configure-distribution)。
public struct YunhuMediaRoutes: Decodable, Equatable {
    public let audioUrl: String
    public let fileUrl: String
    public let imageUrl: String
    public let videoUrl: String
    public let shareUrl: String
    public let websocketUrl: String
}

struct ConfigureDistributionResponse: Decodable {
    let code: Int
    let msg: String
    let data: YunhuMediaRoutes?
}

struct QiniuTokenResponse: Decodable {
    let code: Int
    let msg: String
    let data: TokenData?
    struct TokenData: Decodable { let token: String }
}

/// 云湖文件/媒体:七牛上传 + 带 Referer 下载 + 功能路由。
public final class YunhuFileApi {
    private let httpClient: YunhuHttpClient
    /// 七牛默认直传地址。区域化上传 Host 可通过 qiniu v4/query 获取,此处用默认。
    private let qiniuUploadURL = URL(string: "https://upload.qiniu.com/")!
    private let routesAtomic = Atomic<YunhuMediaRoutes?>(value: nil)

    public init(httpClient: YunhuHttpClient) {
        self.httpClient = httpClient
    }

    /// 获取媒体功能路由(configure-distribution),并缓存。供 upload/download 拼 URL 用。
    public func fetchRoutes() -> Signal<YunhuMediaRoutes, YunhuError> {
        return self.httpClient.json(
            path: "/v1/misc/configure-distribution",
            method: "GET",
            responseType: ConfigureDistributionResponse.self
        )
        |> mapThrowing { response -> YunhuMediaRoutes in
            guard response.code == 1, let routes = response.data else {
                throw YunhuError.apiStatus(code: response.code, msg: response.msg)
            }
            let _ = self.routesAtomic.swap(routes)
            return routes
        }
    }

    /// 已缓存的路由(若 fetchRoutes 成功过)。
    public var cachedRoutes: YunhuMediaRoutes? {
        return self.routesAtomic.with { $0 }
    }

    /// 获取指定类型的七牛上传 token。
    public func getUploadToken(kind: YunhuMediaKind) -> Signal<String, YunhuError> {
        return self.httpClient.json(
            path: kind.tokenPath,
            method: "GET",
            responseType: QiniuTokenResponse.self
        )
        |> mapThrowing { response -> String in
            guard response.code == 1, let token = response.data?.token else {
                throw YunhuError.apiStatus(code: response.code, msg: response.msg)
            }
            return token
        }
    }

    /// 上传媒体到七牛。`key` 为云端文件名(建议 `<md5>.<ext>`)。
    /// 返回 key 与拼好的访问 URL(route base + key)。首次使用会自动拉取路由。
    ///
    /// 注:七牛直传为 multipart/form-data,字段 `token`/`key`/`file`。
    /// key 前缀(如 `disk/`)由服务端 put-policy 决定,客户端按 `<md5>.<ext>` 上传即可,
    /// 若服务端要求带前缀的 key,调用方在传入 key 时自行拼接。
    public func upload(data: Data, key: String, kind: YunhuMediaKind) -> Signal<YunhuUploadResult, YunhuError> {
        return self.getUploadToken(kind: kind)
        |> mapToSignal { token -> Signal<YunhuUploadResult, YunhuError> in
            return self.uploadToQiniu(token: token, key: key, data: data)
            |> mapToSignal { uploadedKey -> Signal<YunhuUploadResult, YunhuError> in
                return self.resolveURL(key: uploadedKey, kind: kind)
                |> map { url in YunhuUploadResult(key: uploadedKey, url: url) }
            }
        }
    }

    /// 下载媒体(带 Referer,绕过 403)。直接转发到 httpClient.download。
    public func download(url: URL) -> Signal<Data, YunhuError> {
        return self.httpClient.download(url: url)
    }

    // MARK: - 内部

    private func uploadToQiniu(token: String, key: String, data: Data) -> Signal<String, YunhuError> {
        return Signal { subscriber in
            let boundary = "yunhu-boundary-\(UUID().uuidString)"
            var request = URLRequest(url: self.qiniuUploadURL)
            request.httpMethod = "POST"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = self.buildMultipartBody(boundary: boundary, token: token, key: key, data: data)
            let task = URLSession.shared.dataTask(with: request) { data, response, error in
                if let error = error {
                    subscriber.putError(.network(error))
                    return
                }
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    subscriber.putError(.httpError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data))
                    return
                }
                // 七牛返回 { "hash": "...", "key": "..." }。
                if let data = data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let returnedKey = json["key"] as? String {
                    subscriber.putNext(returnedKey)
                } else {
                    // 服务端未回 key 时用本地传入的 key。
                    subscriber.putNext(key)
                }
                subscriber.putCompletion()
            }
            task.resume()
            return ActionDisposable { task.cancel() }
        }
    }

    private func buildMultipartBody(boundary: String, token: String, key: String, data: Data) -> Data {
        var body = Data()
        let crlf = "\r\n"
        func append(_ s: String) { body.append(s.data(using: .utf8)!) }
        append("--\(boundary)\(crlf)")
        append("Content-Disposition: form-data; name=\"token\"\(crlf)\(crlf)")
        append("\(token)\(crlf)")
        append("--\(boundary)\(crlf)")
        append("Content-Disposition: form-data; name=\"key\"\(crlf)\(crlf)")
        append("\(key)\(crlf)")
        append("--\(boundary)\(crlf)")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(key)\"\(crlf)")
        append("Content-Type: application/octet-stream\(crlf)\(crlf)")
        body.append(data)
        append("\(crlf)--\(boundary)--\(crlf)")
        return body
    }

    /// 拼 key 的访问 URL:route base + key。
    private func resolveURL(key: String, kind: YunhuMediaKind) -> Signal<URL, YunhuError> {
        if let routes = self.routesAtomic.with({ $0 }) {
            return .single(self.composeURL(routes: routes, kind: kind, key: key))
        }
        // 首次未拉路由,先拉再拼。
        return self.fetchRoutes()
        |> map { routes in self.composeURL(routes: routes, kind: kind, key: key) }
    }

    private func composeURL(routes: YunhuMediaRoutes, kind: YunhuMediaKind, key: String) -> URL {
        let base: String
        switch kind {
        case .image:     base = routes.imageUrl
        case .audio:     base = routes.audioUrl
        case .file:      base = routes.fileUrl
        case .video:     base = routes.videoUrl
        case .groupDisk: base = routes.fileUrl
        }
        return URL(string: base + key)!
    }
}
