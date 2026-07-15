load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

# YunhuCore: 云湖后端替换层 SDK。
# 纯增量,独立于 MTProto。提供 HTTP(REST + protobuf) / WebSocket(protobuf 推送) /
# 文件上传(七牛)/下载(带 Referer) / token 鉴权,顶层 YunhuCore 聚合一个账号的完整会话。
# 异步用 SwiftSignalKit 的 Signal<T,E>;proto 类型来自预生成的 *.pb.swift。
swift_library(
    name = "YunhuCore",
    module_name = "YunhuCore",
    srcs = glob([
        "Sources/YunhuCore/**/*.swift",
    ]),
    deps = [
        "//third-party/SwiftProtobuf:SwiftProtobuf",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
    ],
    visibility = [
        "//visibility:public",
    ],
)
