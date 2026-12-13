import SwiftUI

struct BulletComposer: View {
    @ObservedObject var state: SheetState
    let video: Video
    let part: Part?
    let time: Double
    let cancel: () -> Void
    let submit: (Bullet) -> Void
    @FocusState private var focused: Bool

    private static let palette: [(Int, String)] = [
        (0xffffff, "白色"), (0xfe0302, "红色"), (0xff7204, "橙色"), (0xffaa02, "琥珀色"),
        (0xffd302, "金色"), (0xffff00, "黄色"), (0xa0ee00, "嫩绿"), (0x00cd00, "绿色"),
        (0x019899, "青色"), (0x00a1d6, "天蓝"), (0x4266be, "蓝色"), (0x89d5ff, "浅蓝"),
        (0xcc0273, "玫红"), (0xfb7299, "粉色"), (0x222222, "黑色"), (0x9b9b9b, "灰色")
    ]
    private var canSend: Bool { !state.busy && !state.clean.isEmpty && (video.live || part != nil) }
    private func send() {
        guard canSend else { return }
        submit(Bullet(start: time, text: state.clean, color: state.color, lane: state.mode == 5 ? 0 : 1,
                      mode: state.mode, fontSize: state.bulletSize))
    }
    private func swatch(_ rgb: Int) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }
    private var customColor: Binding<Color> {
        Binding(get: { swatch(state.color) }) { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
            state.color = byte(rgb.redComponent) << 16 | byte(rgb.greenComponent) << 8 | byte(rgb.blueComponent)
        }
    }
    @ViewBuilder private var palette: some View {
        ForEach(Self.palette, id: \.0) { value, name in
            Button {
                state.color = value
            } label: {
                Circle().fill(swatch(value)).frame(width: 19, height: 19)
                    .overlay(Circle().stroke(.primary.opacity(0.18), lineWidth: 1))
                    .padding(3)
                    .overlay {
                        if state.color == value { Circle().stroke(Color.bili, lineWidth: 2) }
                    }.contentShape(Circle())
            }
            .buttonStyle(.plain).help(name).accessibilityLabel(name)
            .accessibilityAddTraits(state.color == value ? .isSelected : [])
        }
    }
    private var modes: some View {
        Picker("位置", selection: $state.mode) {
            Text("滚动").tag(1)
            if !video.live { Text("逆向").tag(6) }
            Text("顶部").tag(5)
            Text("底部").tag(4)
        }.pickerStyle(.segmented)
    }
    private var sizes: some View {
        Picker("字号", selection: $state.bulletSize) {
            Text("小").tag(18)
            Text("标准").tag(25)
        }.pickerStyle(.segmented)
    }
    private var preview: some View {
        ZStack(alignment: state.mode == 5 ? .top : state.mode == 4 ? .bottom : .center) {
            RoundedRectangle(cornerRadius: 10).fill(.linearGradient(colors: [Color(white: 0.12), Color(white: 0.24)],
                                                                   startPoint: .leading, endPoint: .trailing))
            Text(verbatim: state.clean.isEmpty ? "弹幕预览" : state.clean)
                .font(.system(size: CGFloat(state.bulletSize) * 0.77, weight: .semibold))
                .foregroundStyle(swatch(state.color))
                .shadow(color: state.color < 0x333333 ? .white.opacity(0.7) : .black, radius: 1)
                .lineLimit(1).padding(.vertical, 7).padding(.horizontal, 26)
        }.frame(height: 70)
    }

    private func options(compact: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: compact ? 6 : 13) {
                HStack {
                    Text(video.title).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Label(video.live ? "直播中" : clockText(time), systemImage: video.live ? "dot.radiowaves.left.and.right" : "clock")
                        .monospacedDigit().fixedSize()
                }.foregroundStyle(.secondary).font(.callout)
                TextField("输入弹幕内容", text: $state.message)
                    .textFieldStyle(.roundedBorder).controlSize(.large).focused($focused)
                    .onSubmit(send)
                if !compact { preview }
                if video.live {
                    modes
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 18) { modes.frame(minWidth: 268); sizes.frame(minWidth: 160) }
                        VStack(alignment: .leading, spacing: compact ? 6 : 10) { modes; sizes }
                    }
                }
                HStack(spacing: 10) {
                    Text("颜色")
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 3) { palette }.fixedSize()
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 25, maximum: 32), spacing: 4),
                                                 count: 8), spacing: 6) { palette }
                    }
                    Spacer(minLength: 0)
                    ColorPicker("自定颜色", selection: customColor, supportsOpacity: false)
                        .labelsHidden().fixedSize().help("自定颜色 · " + String(format: "#%06X", state.color))
                }
            }.padding(.horizontal, 18).padding(.vertical, compact ? 6 : 14)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { size in
                options(compact: size.size.height < (size.size.width >= 500 ? 245 : 281))
            }
            Divider()
            HStack(spacing: 10) {
                Text(video.live ? "公开发送，部分样式需直播间权限" : "将以当前账号公开发送")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 0)
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                Button("发送", action: send).hoverButtons(.borderedProminent)
                    .keyboardShortcut(.defaultAction).disabled(!canSend)
            }.padding(.horizontal, 18).padding(.vertical, 12)
        }
        .disabled(state.busy).panelCloseDisabled(state.busy)
        .onAppear { focused = true }
    }
}
