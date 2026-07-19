import Foundation
import os.log

/// 云湖统一日志。LiveContainer 下 print 不进 Console,os_log 能进。
/// Console 过滤 subsystem "com.enigma-soul.yunhu.ios" 或直接搜 "[yunhu]" 即可看到。
public enum YunhuLog {
    private static let log = OSLog(subsystem: "com.enigma-soul.yunhu.ios", category: "yunhu")

    public static func log(_ message: String) {
        os_log("%{public}@", log: log, type: .default, message)
    }

    public static func error(_ message: String) {
        os_log("%{public}@", log: log, type: .error, message)
    }

    public static func fault(_ message: String) {
        os_log("%{public}@", log: log, type: .fault, message)
    }
}
