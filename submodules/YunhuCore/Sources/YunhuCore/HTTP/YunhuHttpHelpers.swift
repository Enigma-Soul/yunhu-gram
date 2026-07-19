import Foundation
import SwiftProtobuf
import SwiftSignalKit

/// 云湖业务状态检查。多数 protobuf 响应包含 `Status{code,msg}`,
/// 云湖成功码统一为 code==1(文档各接口响应示例均为 "code": 1)。
extension YunhuHttpClient {
    /// 检查 `StatusResponse`(只含 status),成功(code==1)则完成。
    public func checkStatusResponse(path: String, request: Message) -> Signal<Void, YunhuError> {
        return self.protobufChecked(path: path, request: request, responseType: Yh_StatusResponse.self)
        |> map { _ in }
    }

    /// protobuf 请求 + Status.code==1 检查的统一封装。供各资源 API 共用,
    /// 避免每个调用点重复 `if response.status.code != 1` 守卫。
    public func protobufChecked<Req: Message, Resp: YunhuStatusedResponse>(
        path: String,
        method: String = "POST",
        request: Req,
        responseType: Resp.Type
    ) -> Signal<Resp, YunhuError> {
        return self.protobuf(path: path, method: method, request: request, responseType: responseType)
        |> mapThrowing { response in
            if response.status.code != 1 {
                throw YunhuError.apiStatus(code: Int(response.status.code), msg: response.status.msg)
            }
            return response
        }
    }

    /// 无请求体的 protobuf 请求 + Status.code==1 检查(如 `POST /v1/friend/request-list`)。
    public func protobufChecked<Resp: YunhuStatusedResponse>(
        path: String,
        method: String = "POST",
        responseType: Resp.Type
    ) -> Signal<Resp, YunhuError> {
        return self.protobuf(path: path, method: method, responseType: responseType)
        |> mapThrowing { response in
            if response.status.code != 1 {
                throw YunhuError.apiStatus(code: Int(response.status.code), msg: response.status.msg)
            }
            return response
        }
    }

    /// JSON 简单 code/msg 响应接口的统一发送。供各资源 API 共用,
    /// 避免每个调用点重复 `guard response.code == 1` 守卫。
    public func jsonSimpleCode(path: String, method: String = "POST", body: Encodable) -> Signal<Void, YunhuError> {
        return self.json(path: path, method: method, body: body, responseType: SimpleCodeResponse.self)
        |> mapThrowing { response -> Void in
            guard response.code == 1 else {
                throw YunhuError.apiStatus(code: response.code, msg: response.msg)
            }
        }
    }
}

/// 抛出 `YunhuError` 的 map:闭包内可 throw,错误自动进入 Signal 错误通道。
/// 与 SwiftSignalKit 非抛出版 `map` 区分命名,避免重载歧义。
/// 用法: `signal |> mapThrowing { value -> R in try ... }`
public func mapThrowing<T, E, R>(_ f: @escaping (T) throws -> R) -> (Signal<T, E>) -> Signal<R, YunhuError> where E == YunhuError {
    return { signal in
        return Signal<R, YunhuError> { subscriber in
            return signal.start(next: { next in
                do {
                    subscriber.putNext(try f(next))
                } catch let error as YunhuError {
                    subscriber.putError(error)
                } catch {
                    subscriber.putError(.network(error))
                }
            }, error: { error in
                subscriber.putError(error)
            }, completed: {
                subscriber.putCompletion()
            })
        }
    }
}
