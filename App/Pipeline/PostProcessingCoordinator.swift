import Foundation
import InkfallCore

/// 「转写完了 → 该输出什么文字」这一步的唯一入口。
///
/// 按住说话与切换录音两条路共用它。分开写过一次，结果是降级提示、key 缺失的
/// 处理、日志格式三处各写一遍，然后慢慢长歪 —— 而这一层的每个分支都只在真机上
/// 才看得见，走歪了没人会发现。
@MainActor
final class PostProcessingCoordinator {

    struct Outcome {
        /// 最终要落进文档/笔记的文字。
        var text: String
        /// 实际走了哪条路（日志与自测用）。
        var route: String
        /// 要不要跟用户说一句。降级、没配 key、鉴权失败都算。
        var notice: String?
        /// 这条提示是「有问题」还是只是「顺带一提」。
        var isProblem = false
    }

    private let store: SettingsStore
    private let keys = APIKeyStore.shared

    /// 「没配 key」这句话一次运行只说一次。每说一句话就弹一次，比静默还烦人。
    private var missingKeyAnnounced: Set<String> = []

    init(store: SettingsStore) {
        self.store = store
    }

    /// 启动时预热这份配置真会用到的 key。绝不在「用户刚说完话」的路径上
    /// 现 fork 一个 `security`。
    func preloadKeys() {
        keys.preload(store.settings.activeCloudProviders)
    }

    /// 跑一次加工。**不加工**的分支也从这里走 —— 调用方不需要知道有几种情况。
    ///
    /// - `onRemoteStart`: 真要发出去时才回调（刘海显示「整理」）。
    func process(_ transcript: String,
                 settings: AppSettings,
                 durationMs: UInt64,
                 onRemoteStart: ((PostProcessingPreset) -> Void)? = nil) async -> Outcome {

        let decision = PostProcessingPolicy.decide(settings: settings, durationMs: durationMs,
                                                   transcript: transcript)
        switch decision {
        case .raw(let reason):
            return Outcome(text: transcript, route: "raw(\(reason.rawValue))")

        case .local(let reason):
            return Outcome(text: BasicPolisher.polish(transcript),
                           route: "basic(\(reason.rawValue))")

        case .cloud(let preset, let provider, let model):
            guard let instructions = buildInstructions(preset: preset, settings: settings) else {
                return customPromptMissing(transcript)
            }
            if let gap = settings.processingGap(missingKeys: []) { return notConfigured(transcript, gap) }
            let key = await keys.resolve(provider)
            if key == nil, provider.needsKey { return notConfigured(transcript, .missingKey(provider)) }
            guard let url = TextGenerationAPI.endpoint(provider: provider, model: model, settings: settings) else {
                return notConfigured(transcript, .noAddress)
            }
            onRemoteStart?(preset)
            return await send(.init(instructions: instructions,
                                    input: PostProcessingPrompt.userBody(transcript: transcript),
                                    route: .cloud(provider: provider, model: model, key: key ?? "", url: url)),
                              transcript: transcript,
                              label: "\(provider.label)/\(model)",
                              settings: settings)
        }
    }

    // MARK: - 发出去

    private func send(_ request: PostProcessor.Request,
                      transcript: String,
                      label: String,
                      settings: AppSettings) async -> Outcome {
        Log.write("process: 送 \(label)（\(transcript.count) 字）")
        let result = await PostProcessor.run(request)

        switch result {
        case .success(let success):
            let cost = success.costUSD.map { String(format: " $%.4f", $0) } ?? ""
            Log.write(String(format: "process: %@ %.2fs → %d 字%@",
                             label, success.elapsed, success.text.count, cost))
            // 模型在中文里经常吐半角的 `,` `?`，而加工的卖点之一就是补标点。
            // 确定性替换，不写进提示词（提示词是 verbatim 区块）。
            return Outcome(text: CJKPunctuation.normalize(success.text), route: label)

        case .failure(let failure):
            Log.write("process: \(label) 失败（\(failure.kind)）\(failure.message)")
            // A15：只有网络中断和服务端故障才算「云端做不了这活儿」。
            // 鉴权/额度问题必须浮出来 —— 静默重试会掩盖用户必须处理的事。
            let eligible = FallbackPolicy.shouldFallbackPostProcessing(
                autoLocalFallbackEnabled: settings.autoLocalFallbackEnabled, kind: failure.kind)
            // ⚠️ 无论哪种失败，**文字都不能丢**（spec/05：非合并路径下加工失败
            // 回落到转写原文并保持 Done）。区别只在提示说什么。
            return Outcome(text: BasicPolisher.polish(transcript),
                           route: "basic(fallback)",
                           notice: eligible ? L("\(label.prefix { $0 != "/" }) 没连上，用基础整理的") : failure.message,
                           isProblem: !eligible)
        }
    }

    // MARK: - 提示词与失败

    private func buildInstructions(preset: PostProcessingPreset,
                                   settings: AppSettings) -> String? {
        try? PostProcessingPrompt.instructions(
            preset: preset,
            customPrompt: settings.customPostProcessingPrompt,
            memoryContext: settings.processingMemoryContext)
    }

    private func customPromptMissing(_ transcript: String) -> Outcome {
        Outcome(text: BasicPolisher.polish(transcript), route: "basic(no-prompt)",
                notice: L("自定义的要求还没写，用基础整理的"), isProblem: true)
    }

    /// 没配 key（或自定义地址没填好）：**静默降级到本地润色**，只在这次运行里提醒一次。
    /// 每一句话都弹一次「你没配 key」，比不提醒还让人想砸键盘。
    private func notConfigured(_ transcript: String, _ gap: ProcessingGap) -> Outcome {
        let first = missingKeyAnnounced.insert(gap.label).inserted
        Log.write("process: \(gap.label)，回落本地整理")
        let notice: String
        if case .missingKey(let provider) = gap {
            notice = L("还没配 \(provider.label) 的 key，用基础整理的")
        } else {
            notice = L("自定义地址还没填好，用基础整理的")
        }
        return Outcome(text: BasicPolisher.polish(transcript),
                       route: "basic(no-key)",
                       notice: first ? notice : nil)
    }
}
