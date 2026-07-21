import Foundation
import os.log

/// 云湖统一日志。
///
/// LiveContainer 下 `print` 不进 Console.app,`os_log` 能进。Console 过滤
/// subsystem `com.enigma-soul.yunhu.ios` 或直接搜 `[Yunhu]` 即可。
///
/// 消息格式统一为 `[Yunhu](HH:mm:ss.SSS) 消息`,时间戳嵌入消息体,
/// 避免 os_log 时间戳在某些查看器被截断后丢失时序信息。
///
/// 同时同步写入文件(logFile,若设置),用于 os_log buffer 丢失时的诊断。
public enum YunhuLog {
    private static let log = OSLog(subsystem: "com.enigma-soul.yunhu.ios", category: "yunhu")
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
    /// 文件日志路径(同步追加写)。由 AppDelegate 启动时设置。
    public static var logFile: String?

    /// 拼接 `[Yunhu](time) 消息`。
    private static func format(_ message: String) -> String {
        return "[Yunhu](\(timeFormatter.string(from: Date()))) \(message)"
    }

    /// 同步写文件(若 logFile 已设置)。os_log buffer 在崩溃瞬间可能丢失,
    /// 文件 O_APPEND + sync 写保证崩溃前最后几条日志落地。
    private static func writeToFile(_ formatted: String) {
        guard let path = logFile else { return }
        let line = formatted + "\n"
        if let handle = try? FileHandle(forWritingTo: URL(fileURLWithPath: path)) {
            handle.seekToEndOfFile()
            if let data = line.data(using: .utf8) {
                handle.write(data)
            }
            try? handle.synchronize()
            handle.closeFile()
        } else {
            try? line.data(using: .utf8)?.write(to: URL(fileURLWithPath: path), options: [.atomic])
        }
    }

    public static func log(_ message: String) {
        let f = format(message)
        os_log("%{public}@", log: log, type: .default, f)
        writeToFile(f)
    }

    public static func error(_ message: String) {
        let f = format(message)
        os_log("%{public}@", log: log, type: .error, f)
        writeToFile(f)
    }

    public static func fault(_ message: String) {
        let f = format(message)
        os_log("%{public}@", log: log, type: .fault, f)
        writeToFile(f)
    }
}
