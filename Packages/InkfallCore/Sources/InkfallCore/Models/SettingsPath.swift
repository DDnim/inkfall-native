import Foundation

/// 设置窗左边那一列：一句话从嘴里到光标处走过的几步，加上实验功能和权限。
public enum SettingsStep: String, CaseIterable, Sendable, Identifiable {
    case speak, transcription, processing, landing, facing, permissions

    /// 每句话都要走的路。
    public static let path: [SettingsStep] = [.speak, .transcription, .processing, .landing]
    /// 还在试的功能：默认关，关着时只在设置里看得到。
    public static let experiments: [SettingsStep] = [.facing]

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .speak: return L("说话")
        case .facing: return L("面向说话")
        case .transcription: return L("转写")
        case .processing: return L("整理")
        case .landing: return L("落字")
        case .permissions: return L("权限")
        }
    }
}

/// 侧栏上每一步写着的那半句：现在是什么样；坏了就说坏在哪儿。
public struct SettingsStatus: Equatable, Sendable {
    public var text: String
    public var broken = false

    /// 设置之外、要现看的那些事实。由 App 填。
    public struct Facts: Sendable {
        public var accessibility = true
        public var microphone = true
        /// 「运动与健身」被拒绝了。
        public var motionDenied = false
        /// 问过钥匙串、确实没有 key 的供应商。还没问到的不算，免得一打开就黄一下。
        public var missingKeys: Set<CloudProvider> = []
        public var localModelReady = true
        /// 面向说话限定的那个 App 的名字。
        public var faceAppName: String?
        public init() {}
    }

    public static func of(_ step: SettingsStep, settings: AppSettings, shortcuts: ShortcutsConfig,
                          facts: Facts) -> SettingsStatus {
        func bad(_ text: String) -> SettingsStatus { .init(text: text, broken: true) }
        switch step {
        case .speak:
            if !facts.accessibility { return bad(L("快捷键没有反应")) }
            if !facts.microphone { return bad(L("麦克风没打开")) }
            return .init(text: "\(shortcuts.overlayHold.compactLabel) · \(shortcuts.toggleRecording.compactLabel)")

        case .facing:
            guard settings.faceToTalkEnabled else { return .init(text: L("关着")) }
            if facts.motionDenied { return bad(L("读不到 AirPods 的朝向")) }
            return .init(text: settings.faceOnlyApp.isEmpty ? L("开着，任何 App")
                                                            : L("开着，只在 \(facts.faceAppName ?? L("一个 App")) 里"))

        case .transcription:
            guard let provider = settings.transcriptionMode.cloudProviderForSelfTest else {
                if !facts.localModelReady { return bad(L("模型还没下载")) }
                return .init(text: L("本机 · \(settings.transcriptionLanguageLabel)"))
            }
            if facts.missingKeys.contains(provider) { return bad(L("\(provider.label) 还没有 key")) }
            return .init(text: "\(provider.label) · \(settings.transcriptionLanguageLabel)")

        case .processing:
            guard settings.postProcessingEnabled else { return .init(text: L("关着，原样落下")) }
            let preset = settings.postProcessingPreset
            if preset.isLocal { return .init(text: L("\(preset.label) · 本机")) }
            if facts.missingKeys.contains(settings.postProcessingProvider) {
                return bad(L("\(settings.postProcessingProvider.label) 还没有 key"))
            }
            if preset == .custom, settings.customPostProcessingPrompt
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return bad(L("还没写要求")) }
            return .init(text: "\(preset.label) · \(settings.postProcessingProvider.label)")

        case .landing:
            guard settings.autoPasteEnabled else { return .init(text: L("只放进剪贴板")) }
            return facts.accessibility ? .init(text: L("粘回说话时的窗口")) : bad(L("粘不回去，只能复制"))

        case .permissions:
            switch (facts.accessibility, facts.microphone) {
            case (true, true): return .init(text: L("两项都给了"))
            case (false, true): return bad(L("还差辅助功能"))
            case (true, false): return bad(L("还差麦克风"))
            case (false, false): return bad(L("两项都还没给"))
            }
        }
    }
}

public extension AppSettings {
    /// 「说的语言」：固定的那种，或自动检测。
    var transcriptionLanguageLabel: String {
        transcriptionLanguageMode == .fixed ? fixedTranscriptionLanguage.nativeLabel : L("自动检测")
    }
}
