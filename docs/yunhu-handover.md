# 云湖客户端改造接手文档

> **第一件事:阅读 `~/.claude/skills/code-simplification/SKILL.md`，严格按其注释规则工作。**
> 中文注释，说"为什么"不说"是什么"，不写显而易见的注释；新增代码默认只简化本 session 改动的，不碰无关代码。

本仓库把 Telegram-iOS 改造成云湖（Yunhu）IM 客户端。本文档记录改造现状、所有改动位置、坑点、未完成项与后续原则。接手前请通读，再动代码。

---

## 1. 总体架构与改造策略

- **保留**: Telegram 的 UI 层（TelegramUI/ChatListUI/AuthorizationUI 等）、Postbox 本地存储、SwiftSignalKit 信号体系、整个 UI/State/View tracker 链路。包名 `com.enigma-soul.yunhu.ios`、URL scheme `yunhu` 保留不动。
- **替换**: MTProto 后端 → 云湖 HTTP + WebSocket。在 `Network.request` 入口拦截，按 `FunctionDescription.name` 分发到 YunhuCore 的 HTTP API，把响应转成 `Api.*` 类型返回。
- **新增**: `submodules/YunhuCore`（云湖后端 SDK，HTTP/WS/protobuf/auth）、`TelegramCore/Sources/Network/Yunhu*.swift`（适配层 + 拦截器 + 日志）、`submodules/TelegramCore/Sources/YunhuAuthAdapter.swift`（登录适配）。
- **构建**: 无证书 ad-hoc，`scripts/yunhu-build.sh`（绕开 Make.py 的 SHA 校验 bug），产物 ad-hoc 签名 IPA 供 LiveContainer 侧载。

### 改造阶段（用户的总策略，原话）

> 1. MTProto 加崩溃日志（would crash）后，**所有入口接入新 API**，不保留旧 MTProto + 新云湖双路径
> 2. 批量替换 `Telegram` → `Yunhu`（如 `TelegramUI` → `YunhuUI`），但保留包名和编译方式
> 3. 不支持的消息类型（html/markdown 等）先显示"不支持"
> 4. UI 除语言包能不动不动；云湖没有的功能直接删；TG 没有但云湖有的，优先用云湖已有能力，其次 SwiftUI，**禁止自定义 UI**
> 5. 最后删死代码

---

## 2. 构建与运行

### 构建（无证书 ad-hoc）

```sh
source ~/.zshrc 2>/dev/null   # 取 TELEGRAM_CODESIGNING_GIT_PASSWORD（其实无证书用不到，但脚本兜底）
scripts/yunhu-build.sh debug_arm64
```

- 配置: `debug_arm64`（设备）/ `debug_sim_arm64`（模拟器）/ `release_arm64`
- 产物: `bazel-bin/Telegram/Telegram.ipa`，自动拷到桌面 + SMB `/Volumes/MacDebug/ipa/`
- 缓存: `~/telegram-bazel-cache`（保留，增量复用）
- 清理产物: `scripts/yunhu-clean.sh`（只删 `bazel-bin/out/testlogs` + `configuration-repository`，**不删缓存**）

### 侧载

LiveContainer（host bundle `com.kdt.livecontainer.MH3CPS75T5`）重签侧载。数据在 app group container，**app 卸载重装数据仍在**——调试时若要清登录态，需手动删 app group 里的 `telegram-data` 或清 UserDefaults `yunhu_session`。

### 日志

- 云湖日志走 `os_log`（`submodules/TelegramCore/Sources/Network/YunhuLog.swift`，subsystem `com.enigma-soul.yunhu.ios`，category `yunhu`），**`print` 在 LiveContainer Console 不显示，必须用 os_log**。
- 设备日志: `smb://192.168.0.107/MacDebug/logs`，取最新文件，grep `[yunhu]`。
- SMB 偶尔掉挂载，掉了他会说"挂载了"或自己挂。

### 全量编译（重置后第一件事）

```sh
scripts/yunhu-clean.sh && scripts/yunhu-build.sh debug_arm64
```

`--continueOnError` 透传给 bazel 的 `--keep_going`，验证多文件改动时一次看全错误。

---

## 3. YunhuCore 现状（`submodules/YunhuCore/Sources/YunhuCore/`）

云湖后端 SDK，独立 framework，被 TelegramCore/TelegramUI/AuthorizationUI 依赖。

### 结构

- `YunhuCore.swift` — 入口，持有 `httpClient/auth/conversation/message/friend/group/file` 各 API。
- `Auth/YunhuAuth.swift` — 登录/验证码/人机验证/user-info。
- `Auth/YunhuSession.swift` — `YunhuSession{userId,token,deviceId,platform,name}` + 存储协议 + `YunhuUserDefaultsSessionStore`（key `yunhu_session`）。
- `HTTP/YunhuHttpClient.swift` — `protobuf`/`json`/`download` 三个请求方法 + `setToken`/`hasToken`。
- `HTTP/Yunhu{Conversation,Friend,Group,Message,File}Api.swift` — 各业务 API。
- `HTTP/YunhuHttpHelpers.swift` — `checkStatusResponse` 等辅助。
- `WebSocket/YunhuWsClient.swift` — WS 客户端，`frames()` 推送 `YunhuWsFrame`（pushMessage/editMessage/streamMessage 等），`start(config:)`/`stop()`，自动重连。**已实现但尚未接入主流程**（实时新消息推送是待办）。
- `Proto/full.pb.swift` — SwiftProtobuf 生成的云湖消息定义。
- `Models/YunhuConstants.swift` — 常量（WS 地址 `wss://chat-ws-go.jwzhd.com/ws`、重连参数、mediaReferer 等）。
- `Models/YunhuErrors.swift` — `YunhuError` 枚举。

### API 清单（已实现）

| 模块 | 方法 |
|---|---|
| Auth | `getCaptcha` / `getSmsCode` / `getEmailCode` / `loginWithVerificationCode` / `loginWithEmailPassword` / `restoreSession` / `logout` / `fetchUserInfo` |
| Conversation | `list(md5:)`（支持 md5 增量） |
| Friend | `addressBookList(md5:)` |
| Group | `info(groupId:)` / `listMembers(groupId:page:size:keywords:)` / `create` / `dismiss` / `edit` / `botList` |
| Message | `send` / `edit` / `sendText` / `list(msgId:count:)` / `listBySeq(msgStart:)` / `listByMidSeq(msgSeq:msgId:count:)` / `recall` / `recallBatch` / `delete` / `forward` / `buttonReport` |
| File | 见 `YunhuFileApi.swift` |

### 关键约定（坑点）

1. **云湖 protobuf 成功码是 `status.code == 1`，不是 0**。所有 API 的 `mapThrowing` 都判 `code != 1` 抛错。JSON 接口同样 `code == 1` 成功。
2. **msgSeq 是连续序列号**，用作 Telegram `Message.id`（Int32）。云湖 `msgId` 是 uuid hex 字符串，不能直接当 Telegram id。
3. **PeerId 56 位约束**: `PeerId.Id._internalGetInt64Value` 要求 `rawValue & 0x00FFFFFFFFFFFFFF == rawValue`，debug 构建会 `assertionFailure`。云湖 userId 转 Int64 必须截断: `yunhuUserIdToInt64` 用 `& 0x00FFFFFFFFFFFFFF`。
4. **deviceId** 由 account basePath 末段派生（`yh-<lastComponent>`），不能用 UIKit 的 `identifierForVendor`（TelegramCore 不能 import UIKit）。
5. **登录容错**: `completeLogin` 拿到 token 即视为成功，`fetchUserInfo` 失败不阻断登录（用 token hash 派生占位 userId）。占位 userId 也截断 56 位。

---

## 4. 改动位置（按文件，含坑点）

### 已提交的 4 个 commit（基础设施，质量 OK）

1. `5d469c6` chore: 修复 .gitmodules 相对 URL + 引入云湖 API 文档子模块
2. `495a910` feat: 新建 YunhuCore 云湖后端替换层 SDK（含 SwiftProtobuf 整个库、full.pb.swift、各 API、WS 客户端）
3. `d8fd848` chore: 改为云湖客户端标识（bundle_id + url_scheme）
4. `a2e95e9` feat: app 名改为云湖 + 精简语言包为英文+简中

### 未提交改动（28 文件，最近 bug 修复尝试，**质量参差，是重置主因**）

#### A. 拦截/适配层（TelegramCore/Sources/Network/）— 核心逻辑

- **`YunhuNetworkInterceptor.swift`**（新建）— `interceptWithYunhu(data)` 按 `data.0.name` 分发。已覆盖: `messages.getDialogs`/`getHistory`/`sendMessage`/`readHistory`/`getPinnedDialogs`/`getDialogFilters`(空)/`updates.getState`(空)/`updates.getDifference`(空)/`account.updateStatus`(true)。未覆盖的返回 `.passthrough`，由 `Network.swift` 记 `would crash` 并快速失败。参数提取: `paramInt64`/`paramString`/`paramInputPeerId`。
  - **坑**: `getDialogFilters` 返回空 filter 列表避免 Archive folder。但 Archive intro 弹窗仍每次出现（见 §5 待办）。
- **`YunhuNetworkAdapter.swift`**（新建）— 把云湖响应转 `Api.*`。`yunhuGetDialogs`/`yunhuBuildDialogs`/`yunhuGetHistory`/`yunhuBuildMessages`/`yunhuSendMessage`/`yunhuReadHistory` + `yunhuApiPeer`/`yunhuApiUser`/`yunhuApiChat`/`yunhuApiPhoto`/`yunhuApiUserProfilePhoto`/`yunhuApiChatPhoto`/`yunhuStripHTML`。
  - **坑1（翻页死循环，已修但未验证）**: getHistory 翻页用 `list(msgId:uuid)` + `yunhuMsgIdCache`（`Atomic<[Int64: [UInt64: String]]>`，peerKey→msgSeq→msgId）。首次（offsetId≥10_000_000 或 ≤1）`msgId=""` 拉最新；翻页从缓存查 uuid，未命中返回空停止。阈值 10_000_000 区分 sendTimestamp（会话列表 topMessage id）与真实 msgSeq。**msgSeq 超 1000 万后阈值失效，长期隐患**。
  - **坑2（头像/图片，已实现未验证）**: 头像和图片消息用 `dcId == -1` 标记云湖 HTTP 资源。`Api.Photo.fileReference`(消息图片) 或 `UserProfilePhoto`/`ChatPhoto.strippedThumb`(头像) 存 URL 的 UTF8 字节。转换层识别 dcId=-1 后改用 `HttpReferenceMediaResource`（`Fetch.swift` 已支持 HTTP 加载）。**group 头像 `Api.Chat.photo` 是 `Api.ChatPhoto`，只有 photoId/strippedThumb/dcId，没内嵌 Api.Photo**——别构造错。
  - **坑3（图片消息）**: `yunhuBuildMessages` 对 `.image` 类型构造 `messageMediaPhoto`；`.html` strip 标签显示纯文本；`.markdown` 保留源码；空文本非文本消息补占位（`[图片]`/`[消息]`）。**html/markdown 富文本渲染未做，用户要求"不支持的消息先显示不支持"——需改**。
  - **坑4（群人数）**: `yunhuApiChat` 写死 `participantsCount: 0`（`Cons_chat.participantsCount` 是 Int32 非 optional，不能 nil）。真实人数要调 `group.info` 拿 `headcount`，会话列表项没有此字段。**待办**。
- **`YunhuLog.swift`**（新建）— `public enum YunhuLog`，`log`/`error`/`fault` 用 `OSLog`。`log` 属性必须 private（不能 `@inlinable` 访问 private，会编译错）。
- **`Network.swift`**（改）— `request`/`requestWithAdditionalInfo`: 有 YunhuCore 时先 `interceptWithYunhu`，命中走云湖，未命中记 `would crash` + `.fail(YUNHU_MTPROTO_NOT_SUPPORTED)`。`connectionStatus` getter 强制返回 online（绕 MTProto 连接状态，否则 UI 永远 "Connecting"）。`initializedNetwork` 设 `mockConnectionStatus = .online`。`retryRequest`/`retryRequestIfNotFrozen`: `YUNHU_MTPROTO_NOT_SUPPORTED` 不重试（否则刷屏卡死）。
  - **坑**: 按用户最新要求，**MTProto 入口应改为"记 would crash 后接新 API"，而非保留旧 MTProto + 新云湖双路径**。当前实现是双路径（有 YunhuCore 走云湖，无 YunhuCore 走 MTProto），阶段 C 要删 MTProto。

#### B. 登录适配（TelegramCore/Sources/）

- **`YunhuAuthAdapter.swift`**（新建）— `yunhuCoreAtomic`/`installYunhuCore`/`yunhuCore()` 全局单例；`yunhuDeviceId`/`yunhuNormalizeMobile`/`yunhuUserIdToInt64`（56 位截断）；`yunhuAuthorization`(构造 Api.auth.Authorization)；`yunhuLoginWithCode`/`yunhuLoginWithEmail`（调 YunhuAuth，错误映射）；`yunhuGetCaptcha`/`yunhuSendSmsCode`/`yunhuPhoneCodeHashPlaceholder`。
- **`Authorization.swift`**（改）— `sendAuthorizationCode` 加 `yunhuCaptcha` 参数，有 YunhuCore 走 `yunhuSendSmsCode`；`authorizeWithCode` 的 `.authorization` case 有 YunhuCore 走 `yunhuLoginWithCode` 并 `updatePeersInternal([user])`（避免 self peer 不在 postbox 崩）；新增 `authorizeYunhuWithEmail`（邮箱登录，castError 串联 postbox→accountManager→switchToAuthorizedAccount）。
  - **坑1**: 邮箱登录曾因 `postbox.transaction` 闭包返回 `.complete()` 不发 next 导致 switchToAuthorizedAccount 永不执行卡死。修复: 闭包返回 `Void`，`castError(AuthorizationCodeVerificationError.self)` 提升 error 类型后 `mapToSignal` 串。**这是 signal 链常见坑，NoError 的 signal 要接有 error 的下游必须 castError，不能 mapError（无 error 可 map）**。
  - **坑2**: `switchToAuthorizedAccount` 后 `accountManager.transaction` 闭包里调 `ApplicationSpecificNotice.setArchiveIntroDismissed` 编译失败——`ApplicationSpecificNotice` 在 TelegramNotices，TelegramCore 没依赖。**Archive 弹窗待办，要在 AppDelegate（有 sharedContext）或加 TelegramNotices 依赖**。

#### C. UI 层（AuthorizationUI/）

- **`AuthorizationSequenceController.swift`**（改）— `loginWithNumber` 闭包加云湖 captcha 流程（先 `yunhuGetCaptcha` → `presentYunhuCaptchaInput` UIAlertController 带图片 leftView → 用户输入后 sendAuthorizationCode）。`switchToEmailLogin` 闭包跳 `pushYunhuEmailEntryController`（TG 原生邮箱输入页）→ `presentYunhuPasswordLogin`（密码 alert）→ `authorizeYunhuWithEmail`。`.generic(info)` 错误直接显示云湖 msg。新增 4 个 fileprivate 方法。
  - **坑**: captcha UI 用户明确拒绝自定义 UIViewController（"UI不符合设计理念 不要自定义UI"），必须用 UIAlertController。图片放 leftView。
- **`AuthorizationSequencePhoneEntryController.swift`**（改）— 加 `switchToEmailLogin`；左上角"邮箱登录"按钮（无 otherAccounts 时）；`nextPressed` 加 11 位手机号校验；删 PhoneConfirmationController（直接 loginWithNumber）。
- **`AuthorizationSequencePhoneEntryControllerNode.swift`**（改）— 手机号输入框字体/边距调整。隐藏国家区号 UI（countryButton/countryButtonArrow 置零高度，countryCodeField 置零宽度，仅留纯号码输入）。号码框从左 28pt 开始。
  - **坑**: 用户反复调整手机号框大小（先 1.25x 放大，后改回原大小只右移）。当前是原大小 + 右移 28pt。

#### D. 图片/头像转换（TelegramCore/Sources/ApiUtils/）— dcId=-1 机制

- **`TelegramMediaImage.swift`**（改）— `telegramMediaImageRepresentationsFromApiSizes` 开头加 dcId==-1 分支，从 fileReference 解码 URL，用 `HttpReferenceMediaResource`。
- **`TelegramUser.swift`**（改）— `parsedTelegramProfilePhoto` 加 dcId==-1 分支，从 strippedThumb 解码 URL。
- **`ApiGroupOrChannel.swift`**（改）— `imageRepresentationsForApiChatPhoto` 同样加 dcId==-1 分支。
  - **坑**: 这三处是 TG 原有转换函数，改动侵入核心。dcId=-1 是约定标记，云湖专用，TG 正常 photo 不会用 -1（dcId 是正整数）。

#### E. 启动（TelegramUI/Sources/）

- **`AppDelegate.swift`**（改）— `didFinishLaunching` 里 `installYunhuCore(YunhuCore(store: YunhuUserDefaultsSessionStore()))`；appGroup 解析后若 `yunhuCore` 无 token 删 `rootPathForBasePath(appGroupUrl.path)`（清残留 postbox，否则跳过登录直接进 Chat 页但所有请求失败）。
- **`TelegramUI/BUILD`**（改）— 加 `//submodules/YunhuCore:YunhuCore` 依赖。

#### F. 构建/配置

- **`Telegram/BUILD`** — 加 `zh-Hans.lproj/Localizable.strings` 到 filegroup。
- **`TelegramCore/BUILD`** — 加 `MurMurHash32` + `YunhuCore` 依赖。
- **`AuthorizationUI/BUILD`** — 加 YunhuCore 依赖。
- **`MtProtoKit/BUILD`** — 加 `-Wno-deprecated-declarations`（SCNetworkReachability deprecated，MTProto 短期不删）。
- **`build-system/appstore-configuration.json`** — `enable_siri`/`enable_icloud` 改 false。
- **`Localizable.strings`**（en + zh-Hans）— `Login.PhonePlaceholder` 改 `000 0000 0000`。
- **`build-system/bazel-rules/rules_apple`**（submodule pointer）— 改了指针。

---

## 5. 已知问题与待办（按优先级）

### 高（影响基本可用）

1. **MTProto 双路径 → 单路径**: 当前 `Network.request` 有 YunhuCore 走云湖、无则走 MTProto。用户要求改为 MTProto 入口统一记 `would crash` 后接新 API，删旧 MTProto 路径。阶段 C 任务。
2. **不支持的消息显示"不支持"**: 当前 html strip 成纯文本、markdown 显示源码。用户要求统一显示"暂不支持的消息类型"。改 `yunhuBuildMessages` 的 `.html`/`.markdown`/`.file`/`.audio`/`.sticker` 等分支。
3. **Archive intro 弹窗每次出现**: `setArchiveIntroDismissed` 在 TelegramNotices，TelegramCore 没依赖。方案: AppDelegate 启动时（有 sharedContext.accountManager）调，或给 TelegramCore 加 TelegramNotices 依赖。
4. **群人数显示 0**: 需在会话列表拉取后批量调 `group.info` 拿 `headcount`，或进群时单独拉。
5. **"群名当用户/消息带前缀"**: 群消息渲染时 sender 显示异常。需查云湖群消息 text 格式（疑似带"发送者名:"前缀）+ fromId/peerId 逻辑。日志显示所有消息 `dir=left`（自己发的也被当对方）——但偶见 `dir=right`，direction 字段可靠性待确认，可能改用 `sender.chatID == session.userId` 判断 outgoing。

### 中

6. **实时新消息（自动刷新）**: YunhuWsClient 已实现未接入。需启动 WS、订阅 `frames()`、收到 `pushMessage` 写 postbox 触发 UI 更新。
7. **翻页 msgSeq 阈值 10_000_000**: 长期失效隐患。根治: 会话列表 topMessage id 改用固定占位（如 0），但 topMessage=0 可能导致 Telegram 跳过首次 getHistory。需验证。
8. **批量替换 Telegram → Yunhu**: `TelegramUI`→`YunhuUI` 等模块/类名。保留包名 `com.enigma-soul.yunhu.ios` 和编译方式。大范围重命名，建议脚本化（sed/codemod）。

### 低

9. **dock 栏改造**（记忆记录）: 删 Contacts/Calls，加社区/发现 tab。待实现。
10. **html/markdown 富文本真正渲染**: 走 InstantPage V2（见 `docs/instantpage-richtext.md`），工作量大，暂缓。

---

## 6. UI 原则（用户明确要求，务必遵守）

1. **UI 除语言包能不动不动**。TG 已有的界面直接用，不重画。
2. **禁止自定义 UI**。需要新界面时: 优先用云湖已有能力；其次 SwiftUI；不要自己用 UIKit/ASDisplayNode 画。用户原话: "UI不符合设计理念 不要自定义UI"。
3. **语言包层面修复 UI 文案**，不改编译后的 UI 结构。
4. **云湖没有的功能直接删**；TG 没有但云湖有的，用云湖 API + TG 优先/SwiftUI 实现。
5. captcha/密码框等弹窗一律用 `UIAlertController`，不要自定义 UIViewController。

---

## 7. 重置后的启动步骤

1. `scripts/yunhu-clean.sh`（清产物，留缓存）
2. `scripts/yunhu-build.sh debug_arm64`（全量编译验证）
3. 编译通过后，按 §5 优先级逐项处理
4. 每次改完编译 + 拷 IPA 到 SMB + 用户侧载测试 + 看日志（`[yunhu]` grep）

### Git 分支结构

- 远端 `origin`（https://github.com/Enigma-Soul/yunhu-gram.git）。
- **`main`** - 原始 Telegram-iOS 基线（仅 4 个云湖改造起始 commit）。
- **`back/shit`** - 重置前的完整改动备份（含本接手文档 + 全部 bug 修复尝试）。**仅允许 AI 查阅参考，禁止复制代码到新分支**。代码质量低，是重置的原因，不是参考实现。
- **`develop`** - 新工作分支，从 `main` 起，按本接手文档从头推进。所有新改动在此进行。

### 重置操作（已执行）

1. 当前所有改动（接手文档 + 28 文件改动 + 6 未跟踪文件）提交到 `back/shit` 并推送 -- 保存备份。
2. 新建 `develop` 分支（基于 `main`）。
3. 本地切到 `develop`，`git reset --hard origin/develop` + 清未跟踪文件 -- 干净起点。
4. 全量编译验证（重建缓存）。

后续工作: 在 `develop` 上，按 §5 优先级，**重新实现**而非复制 `back/shit` 的代码（按 code-simplification 规则写干净代码）。
