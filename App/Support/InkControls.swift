import SwiftUI
import InkfallCore

/// 设置窗和引导共用的控件。尺寸与设计稿的 `shared.css` 一致。

struct InkButtonStyle: ButtonStyle {
    var primary = false
    var big = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: big ? 14 : 13, weight: primary ? .semibold : .regular))
            .foregroundStyle(primary ? .white : Ink.text)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, big ? 20 : 12)
            .frame(height: big ? 36 : 28)
            .background(primary ? Ink.accentFill : Ink.field, in: RoundedRectangle(cornerRadius: big ? 9 : 7))
            .overlay(RoundedRectangle(cornerRadius: big ? 9 : 7).stroke(primary ? .clear : Ink.line))
            .brightness(configuration.isPressed ? -0.06 : 0)
            .opacity(enabled ? 1 : 0.42)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == InkButtonStyle {
    static var ink: InkButtonStyle { .init() }
    static var inkPrimary: InkButtonStyle { .init(primary: true) }
    static var inkBig: InkButtonStyle { .init(primary: true, big: true) }
}

/// 键帽。
struct KeyCap: View {
    let text: String
    var lit = false
    /// 正在等用户按新的键。
    var waiting = false

    var body: some View {
        Text(text)
            .font(.system(size: waiting ? 13 : 15, weight: waiting ? .medium : .semibold))
            .foregroundStyle(lit ? .white : waiting ? Ink.accent : Ink.text)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minWidth: text == "Space" ? 92 : 46, minHeight: 44)
            .background(lit ? Ink.accentFill : Ink.field, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9)
                .strokeBorder(waiting ? Ink.accent : Ink.line, style: StrokeStyle(lineWidth: 1, dash: waiting ? [4, 3] : [])))
            .background(RoundedRectangle(cornerRadius: 9).fill(Ink.line).offset(y: waiting ? 0 : 2))
    }
}

/// 一行设置：左边是名字和说明，右边是控件。
struct SettingRow<Control: View>: View {
    let title: String
    var note: String?
    var noteColor = Ink.text2
    /// 和上一行之间的线。
    var ruled = true
    var minHeight: CGFloat = 46
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13)).foregroundStyle(Ink.text)
                if let note { NoteText(note, color: noteColor) }
            }
            Spacer(minLength: 0)
            control.layoutPriority(1)
        }
        .padding(.vertical, 8)
        .frame(minHeight: minHeight)
        .overlay(alignment: .top) { if ruled { Rectangle().fill(Ink.line).frame(height: 1) } }
    }
}

struct NoteText: View {
    let text: String
    var color: Color
    init(_ text: String, color: Color = Ink.text2) { self.text = text; self.color = color }
    var body: some View {
        Text(text).font(.system(size: 12)).lineSpacing(2).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.text2)
            .padding(.top, 20).padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

struct InkSwitch: View {
    let label: String
    @Binding var isOn: Bool
    var body: some View {
        Toggle(label, isOn: $isOn).labelsHidden().toggleStyle(.switch).tint(Ink.accentFill)
    }
}

/// 两三个选项的切换。系统的分段控件不能换选中的颜色。
struct InkSegments<Value: Hashable>: View {
    let options: [(Value, String)]
    let selection: Value
    let pick: (Value) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, title in
                let on = value == selection
                Button { pick(value) } label: {
                    Text(title).font(.system(size: 13, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? .white : Ink.text2)
                        .padding(.horizontal, 16).frame(height: 26)
                        .background(on ? Ink.accentFill : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Ink.card, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Ink.line))
    }
}

/// 单选列表外面的框。里面放 `ChoiceRow`。
struct ChoiceList<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .background(Ink.card)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Ink.line))
    }
}

/// 单选的一行：整行都能点，右边可以再放状态或按钮。
struct ChoiceRow<Trailing: View>: View {
    let title: String
    var note: String?
    let isOn: Bool
    var first = false
    var minHeight: CGFloat = 42
    let pick: () -> Void
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 11) {
            Button(action: pick) {
                HStack(spacing: 11) {
                    Circle().strokeBorder(isOn ? Ink.accentFill : Ink.text3, lineWidth: isOn ? 5 : 1.5)
                        .background(Circle().fill(isOn ? .white : .clear))
                        .frame(width: 15, height: 15)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.system(size: 13, weight: isOn ? .semibold : .regular)).foregroundStyle(Ink.text)
                        if let note { NoteText(note) }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, note == nil ? 0 : 9)
                .frame(minHeight: minHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isOn ? .isSelected : [])
            trailing
        }
        .padding(.horizontal, 14)
        .overlay(alignment: .top) { if !first { Rectangle().fill(Ink.line).frame(height: 1) } }
    }
}

extension ChoiceRow where Trailing == EmptyView {
    init(title: String, note: String? = nil, isOn: Bool, first: Bool = false, minHeight: CGFloat = 42,
         pick: @escaping () -> Void) {
        self.init(title: title, note: note, isOn: isOn, first: first, minHeight: minHeight, pick: pick) { EmptyView() }
    }
}

extension View {
    /// 输入框的样子。
    func inkField(height: CGFloat = 28) -> some View {
        textFieldStyle(.plain).padding(.horizontal, 10).frame(minHeight: height)
            .background(Ink.field, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Ink.line))
    }
}

/// 选界面语言的菜单，设置窗和引导共用。每种语言用它自己的名字写，看不懂现在的界面也选得到。
struct LanguageMenu<Content: View>: View {
    @Binding var selection: AppLanguage
    @ViewBuilder let label: Content

    var body: some View {
        Menu {
            Picker(L("界面语言"), selection: $selection) {
                Text(L("跟随系统")).tag(AppLanguage.system)
                Text(verbatim: UILanguage.zh.name).tag(AppLanguage.zh)
                Text(verbatim: UILanguage.en.name).tag(AppLanguage.en)
                Text(verbatim: UILanguage.ja.name).tag(AppLanguage.ja)
            }
            .pickerStyle(.inline).labelsHidden()
        } label: { label }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel(L("界面语言"))
    }
}

/// 一把 API key：存好了就只说存好了，没有就给输入框。
///
/// 设置页会被截图、会被投屏，所以 key 的哪一段都不显示。
/// 单独抽出来是为了 `@State` —— 每敲一个字不该把整份设置写一次盘。
struct KeyEntry: View {
    let provider: CloudProvider

    @State private var input = ""
    @State private var error: String?
    @State private var replacing = KeyEntry.opensField
    @FocusState private var focused: Bool
    /// 自测与取证用：已经有 key 时也直接露出输入框。
    @MainActor static var opensField = false
    private var keys: APIKeyStore { .shared }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 8) {
                if keys.isFromEnvironment(provider) {
                    // 环境变量给的 key 不在钥匙串里，这里换不了也删不掉。
                    Text(APIKeyNormalization.environmentVariableName(provider))
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.text2)
                } else if keys.isConfigured(provider), !replacing {
                    Text(verbatim: "••••••••••••").font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.ok)
                        .accessibilityLabel(L("已存好"))
                    Button(L("换一个")) { replacing = true }.buttonStyle(.ink)
                } else {
                    SecureField(provider.needsKey ? L("粘贴 key") : L("可以不填"), text: $input)
                        .font(.system(size: 12, design: .monospaced))
                        .inkField().frame(width: 170)
                        .focused($focused)
                        // 点了「换一个」就是要粘，光标直接放进去。
                        .onAppear { if replacing { focused = true } }
                        .onSubmit(commit)
                    Button(L("保存"), action: commit).buttonStyle(.ink)
                        .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                    if replacing {
                        Button(L("删除")) { keys.clear(provider); done() }.buttonStyle(.ink)
                        Button(L("取消"), action: done).buttonStyle(.ink)
                    }
                }
            }
            if let error { NoteText(error, color: Ink.warn) }
        }
        .onChange(of: provider) { done() }
    }

    private func commit() {
        do {
            try keys.save(input, for: provider)
            done()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func done() {
        // 明文一秒都不多留在内存里。
        input = ""
        error = nil
        replacing = false
    }
}
