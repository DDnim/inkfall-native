# Inkfall Native AI Instructions

原生 Swift / SwiftUI 重写的 macOS 客户端。**减法版**（2026-09-23 起）：只保留
「按住说话」与「切换录音」两个快捷键功能，其余（落笔、贾维斯、问助手、截图、
笔记、本地集成 API、Claude Code 引擎）已删除。范围见 GitHub milestone「减法版」。

## 仓库结构

- `Packages/InkfallCore/` — 纯 Swift、无平台依赖。热键匹配、提交策略、静音压缩、
  本地润色、容错解码的数据模型、降级判定、加工的提示词与裁决、云端请求体。
  **与 inkfall-mobile 共用的那一半**，不许在这里 import AppKit。
- `App/` — macOS 宿主：AppKit 菜单栏 + SwiftUI 设置窗 + 系统集成。
  `App/main.swift` 是协调器：两个手势、转写 → 加工 → 粘贴、自测入口。
- `project.yml` — XcodeGen 的唯一真相源。改了它必须重新 `xcodegen generate`。

## 操作规则

- 纯逻辑一律放 InkfallCore 并**先写测试**。协调器需要活的 App 环境，测不了；
  能测的部分就必须测。
- 时间常数、提示词、keycode 一律以既有代码与单测为准，不要凭记忆写。
- **不要把砍掉的功能加回来。** 落笔 / 贾维斯 / 问助手 / 截图 / 笔记 / 集成 API
  的代码在 git 历史里（commit 1f2f8c1 之前），需要时从那里看，不要重写。

## 构建

本机 `xcode-select` 指向 CommandLineTools，所以要显式指定 Xcode：

```sh
xcodegen generate
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project InkfallNative.xcodeproj -scheme InkfallNative \
  -configuration Debug -derivedDataPath build/DerivedData build

open build/DerivedData/Build/Products/Debug/Inkfall.app
```

纯逻辑测试（不需要 Xcode 工程）：

```sh
cd Packages/InkfallCore
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

## 签名（不可省）

- 固定身份 **`Inkfall Dev Signing`**。ad-hoc 签名每次构建 CDHash 都变，
  辅助功能授权会随之失效 —— 每改一行都要重新授权，没法开发。
- 麦克风 entitlement `com.apple.security.device.audio-input` 必须在
  **`project.yml` 的 `entitlements.properties`** 里声明。XcodeGen 会重写
  entitlements 文件，手写进文件的键会被静默清空，而少了它，签名构建的麦克风
  会被 macOS 直接拒绝**且不弹任何提示**。
- 改完签名相关设置后，用 `codesign -d --entitlements -` 验证产物，别只看构建成功。

## 加工（转写之后那一步）

- 决策一律走 `PostProcessingPolicy.decide` + `PostProcessingCoordinator`，
  **两个手势共用同一个实例**。分开写过一次，结果是降级提示、缺 key 的处理、
  日志格式三处各写一遍，然后慢慢长歪 —— 而这一层的分支只在真机上看得见。
- 整理用哪一家只看 `postProcessingProvider`（算出来的：跟着转写，或单独选的）。
  别直接读 `postProcessingPick`，它可能是很久以前选的。
- 自定义地址（`.custom`）：贴进来的写法、什么时候准用 http 都在 `CustomServer`（有单测）；还差什么由 `processingGap` 说，别在视图里另判。
  放行 http 靠 `App/Info.plist` 的 `NSAllowsLocalNetworking`，它连公网 IP 也放，真正拦住的是 `CustomServer`。
  「文字留在这台 Mac 上」只在 `staysOnThisMac` 为真时说。
- 预设的提示词是 **verbatim 区块**：逐字复制，不要凭记忆重写。
- **加工失败绝不能丢文字**：一律回落本地 basic 润色。鉴权/额度问题要浮出来，
  网络/5xx 才算「降级」。
- 模型在中文里会吐半角标点，结果统一过 `CJKPunctuation.normalize` ——
  **不往 verbatim 的提示词里加话**（同 `VocabularyCorrector` 的道理）。
- 验证用 `--process-test`（可加 `--preset <名>`），不需要麦克风。

## 转写（云端与本地）

- 入口只有一个：`Transcriber`（App 侧）。两个手势都从它过，按
  `transcriptionMode` 走 OpenAI / Groq / Gemini / Cohere / OpenRouter / xAI / ElevenLabs / 本地（Cohere、xAI、ElevenLabs 只做转写；Claude、DeepSeek、Qwen、Mistral、自定义地址只做加工，没有转写模式）。**别在调用方
  自己判模式** —— 降级提示、缺 key 的处理、日志格式又会长成三份。
- 请求体与解析在 InkfallCore 的 `TranscriptionAPI` + `MultipartForm`（有单测，
  multipart 是**字节级**钉住的）；App 侧 `CloudTranscriber` 只管发出去与分类失败。
- **加一家供应商**：`CloudProvider` 加一个值（会转写的在 `TranscriptionMode` 加同名的），编译器会指出要补的 `switch`；型号写进 `ProviderModels`，再列进 `CloudProvider.transcription` / `postProcessing`（漏了有单测拦）。会加工的在 `TextGenerationAPI.wire` 选一种请求格式。
  设置不用加字段（`transcriptionModels` / `postProcessingModels` 按供应商名存）。引导里的供应商列表是手写的，编译器不会提醒。
- OpenRouter 的词表按上游分：grok、scribe 收 `keyterms[]`，qwen 收 `prompt`，送错了不是被忽略就是 400。直连 xAI 是 `keyterm`，没有 s 也没有方括号；直连 ElevenLabs 是 `keyterms`，没有方括号，另收费。
- 降级：只有网络 / 5xx 才回落本地模型，而且要求选中的本地模型**已下载**；
  鉴权 / 配额 / 没配 key 都要浮出来（本地模型在的话先顶上并提醒）。
- **录音超过 25 MB**（48 kHz 单声道约 4 分 20 秒）：`CloudTranscriber.run` 先降到 16 kHz（这样约 13 分钟以内仍是一次请求），
  还超就由 `LongAudio` 在停顿处切段，依次发、把文字接起来。没超过的仍是一次请求，字节不变。
  断线或 5xx 时那一段重发一次；还不行就整段录音照降级规则走，不会只落下一半文字。
- 验证用 `--cloud-transcribe-test <wav> [--mode …]`，不需要麦克风。

## 自动粘贴

- **绝不在后台线程上对自家进程调 AX。** AX 对跨进程目标是消息传递（后台线程
  安全），目标在本进程时请求会**就地派发** —— `kAXRaiseAction` 于是变成在
  后台队列上跑 `makeKeyAndOrderFront:`，AppKit 当场 trap，整个 App 挂掉
  （2026-08-04 实测：落笔面板开着 + 逐段自动粘贴）。
  所有 AX 助手都从 `MacAutomation.onMainIfSelf` 过一道，新加的调用别绕开它。
- 回归守卫是 `--self-paste-test`：**必须**用真实的自家窗口 + 后台队列 +
  真实的 `MacAutomation.insert`，而且目标要先掉出前台（否则走 `pasteInPlace`，
  根本碰不到出事的那条路）。

## 两个手势的共享录音器

- ⌥Space 里的那个 ⌥ **就是推杆键本身**：按下它 matcher 先发 `.overlayHoldPressed`，
  `beginHold()` 已经起录；Space 到了才发 `.toggleRecordingPressed`。所以切换录音
  的入口先 `abortSpuriousHold()` 丢掉那截，再接管录音器；松开 ⌥ 的
  `.overlayHoldReleased` 只在 `holdOwnsRecorder` 为真时才停录。
  `HotkeyMatcherTests.testToggleChordIsPrecededByHoldPress` 钉住这个顺序。

## 设置窗里的 ⌘V

- 只有菜单栏图标的 App 没有主菜单，⌘V / ⌘C / ⌘A 就到不了输入框。靠 `installEditMenu()` 补一个看不见的
  「编辑」菜单，别删。验证：`--key-paste-test`（事件只发给自己，剪贴板会还原）。

## 面向说话（实验功能，第三个手势，2026-12-22）

- **实验功能，默认关**（2026-12-23）。入口只有设置窗的「实验功能」一组（`SettingsStep.experiments`）；关着时菜单栏不出现、不读 AirPods。
  再加实验功能也放这一组，不放进 `SettingsStep.path`。
- 分三层：`FacingDetector`（朝没朝着 Mac）、`FacingGesture`（等开口 / 起录 / 收尾 / 作废）、`AutoSend`（按不按回车）
  都在 InkfallCore，有单测；`HeadTracker` 只把 AirPods 的读数喂进去。
- **回车拿不准就不按。** 它是整条管线里唯一收不回来的一步，终端里还可能变成「同意」。
- 转过来先只是等：麦克风开着，录音器只留最后 3 秒，`SpeechListener` 听到人声才起录并带上这 3 秒。
  用户没有按键，麦克风里多半是键盘声，而这一段会被自动发送，所以别跳过这一步。它只认「有人说话」，不认是谁。
- **说过的话不丢。** 说话时碰了键盘鼠标或换了 App，照样转成文字，只是不按回车；等开口时打字也不打断等待。
- 只是在等的时候，两个热键手势可以直接接管麦克风（`yieldFaceToHotkey`）。
- 我们自己合成的按键要夹在 `RealInput.beginSynthetic` / `endSynthetic` 之间，否则会被当成用户在打字。
- 验证：`--head-test`（只读 AirPods，用 `open` 起）；`--speech-check <wav>`、`--listen-test <wav>`（不要权限）；`--face-test <wav>`（要辅助功能，会占用前台约 13 秒，用 `open` 起）；
  `--page-shot facing <png>` 把设置页画成图。

## 界面

- 定稿的样子与理由在 vault 的 `Wiki/Inkfall 界面设计.md`。颜色只用 `InkTheme` 的 `Ink` / `NotchInk`，控件用 `InkControls`。
- 设置窗左边每一步的值与「坏了没有」由 `SettingsStatus.of` 决定，刘海说的话由 `OverlayNotice` 决定，都有单测；别在视图里另写。
- 改了界面先用 `--page-shot` / `--notch-shot` 画出来看。窗口不在最前时，开关和滑杆是灰的，这是 macOS 的样子。
- 改键（`ShortcutCapture`）时全局快捷键是停着的，任何离开的路都要恢复它：`--rebind-test`。

## 验证

- 纯逻辑改动：`swift test` 必须全绿。
- UI / 系统集成改动：**必须签名构建 + 装到本机真机验证**。
  TCC 权限、刘海几何、粘贴时序都不是单测能覆盖的。**不要用 open 起自测
  实例去按真实热键** —— 用户日常在跑的那个 App 也会收到合成的按键。
- 交付时说明：测试是否全绿、是否真的构建并启动过。
