load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

# SwiftProtobuf 运行时 (vendored 自 apple/swift-protobuf)。
# 仅运行时库 Sources/SwiftProtobuf/*.swift;proto 代码生成在本地用 protoc + protoc-gen-swift
# 预生成后提交进 submodules/YunhuCore/Sources/YunhuCore/Proto/,构建时不调用 protoc。
swift_library(
    name = "SwiftProtobuf",
    module_name = "SwiftProtobuf",
    srcs = glob([
        "Sources/SwiftProtobuf/**/*.swift",
    ]),
    copts = [
        # SwiftProtobuf 1.x 运行时大量使用 `package` 访问级别,需要 -package-name 标志;
        # 否则 package 类型退化为 fileprivate,跨文件引用全部失败(800+ 错误)。
        "-package-name",
        "SwiftProtobuf",
    ],
    visibility = [
        "//visibility:public",
    ],
)
