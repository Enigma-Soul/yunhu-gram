import Foundation
import os.log

/// 云湖统一日志。
///
/// LiveContainer 下 `print` 不进 Console.app,`os_log` 能进。Console 过滤
/// subsystem `com.enigma-soul.yunhu.ios` 或直接搜 `[Yunhu]` 即可。
///
/// 消息格式统一为 `[Yunhu](HH:mm:ss.SSS) 消息`,时间戳嵌入消息体,
/// 避免 os_log 时间戳在某些查看器被截断后丢失时序信息。
public enum YunhuLog {
    private static let log = OSLog(subsystem: "com.enigma-soul.yunhu.ios", category: "yunhu")
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    /// 拼接 `[Yunhu](time) 消息`。
    private static func format(_ message: String) -> String {
        return "[Yunhu](\(timeFormatter.string(from: Date()))) \(message)"
    }

    public static func log(_ message: String) {
        os_log("%{public}@", log: log, type: .default, format(message))
    }

    public static func error(_ message: String) {
        os_log("%{public}@", log: log, type: .error, format(message))
    }

    public static func fault(_ message: String) {
        os_log("%{public}@", log: log, type: .fault, format(message))
    }
}
