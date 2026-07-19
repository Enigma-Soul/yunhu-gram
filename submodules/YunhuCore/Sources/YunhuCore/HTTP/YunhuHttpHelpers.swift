import Foundation
import SwiftProtobuf
import SwiftSignalKit

/// 云湖业务状态检查。多数 protobuf 响应包含 `Status{code,msg}`,
/// 文档约定 code==0 为成功(个别接口 code==1,见各资源 API 注释,需自行判定)。
extension YunhuHttpClient {
    /// 检查 `StatusResponse`(只含 status),成功(code==0)则完成。
    public func checkStatusResponse(path: String, request: Message) -> Signal<Void, YunhuError> {
        return self.protobuf(path: path, request: request, responseType: Yh_StatusResponse.self)
        |> mapThrowing { response -> Void in
            if response.status.code != 1 {
                throw YunhuError.apiStatus(code: Int(response.status.code), msg: response.status.msg)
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
