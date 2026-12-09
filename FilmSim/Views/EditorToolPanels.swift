import SwiftUI

@MainActor
struct EditorToolPanels: View {
    @Bindable var session: MobileSession
    let tool: EditGroup
    @State private var curveChannel: CurveChannel = .rgb

    private var selectedFilm: MobileStock? { session.catalog.first { $0.id == session.edit.filmStock } }
    private var paperStocks: [MobileStock] {
        session.catalog.filter { !$0.isFilm && $0.isMonochrome == (selectedFilm?.isMonochrome ?? false) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                switch tool {
                case .film: filmPanel
                case .input: inputPanel
                case .print: printPanel
                case .edge: MobileFilmEdgePanel(session: session)
                case .date: datePanel
                case .light: lightPanel
                case .color: colorPanel
                case .curves: curvesPanel
                case .crop: MobileCropFrameToolPanel(session: session, cropContent: AnyView(cropPanel))
                case .effects: effectsPanel
                }
            }
            .padding(.horizontal, 21).padding(.top, 7).padding(.bottom, 25)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .id(tool.rawValue)
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<MobileEdit, Value>) -> Binding<Value> {
        Binding(get: { session.edit[keyPath: keyPath] }, set: { value in session.updateEdit { $0[keyPath: keyPath] = value } })
    }

    private func slider(_ title: String, _ key: WritableKeyPath<MobileEdit, Double>, range: ClosedRange<Double>, decimals: Int = 0, suffix: String = "", scale: Double = 1, helpText: String? = nil) -> some View {
        MobileAdjustmentSlider(title: title, value: binding(key), range: range, defaultValue: MobileEdit()[keyPath: key], decimals: decimals, suffix: suffix, displayScale: scale, helpText: helpText) { editing in
            if editing { session.beginGesture() } else { session.endGesture() }
        }
    }

    private func panelLabel(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(MobileTheme.text)
    }

    private var filmPanel: some View {
        Group {
            MobileFilmPickerPanel(session: session)
            HStack {
                Text("胶片画幅").font(.system(size: 11))
                Spacer()
                Picker("胶片画幅", selection: binding(\.filmFormatMM)) {
                    Text("35 mm").tag(35.0)
                    Text("中画幅 · 56 mm").tag(56.0)
                }
                .pickerStyle(.menu).font(.system(size: 11))
            }
            featureToggle("胶片颗粒", key: \.grainActive)
            if session.edit.grainActive { slider("颗粒强度", \.grainAmount, range: 0...2, decimals: 0, scale: 100) }
            featureToggle("光晕", key: \.halationActive)
            if session.edit.halationActive { slider("光晕强度", \.halationAmount, range: 0...4, decimals: 0, scale: 100) }
        }
    }

    private var inputPanel: some View {
        Group {
            slider("胶片曝光补偿", \.filmExposure, range: -8...8, decimals: 2, suffix: " EV", helpText: """
                在推荐曝光的基础上调整模拟胶片的曝光量。+1 EV 翻倍，−1 EV 减半，影响影调、色彩和颗粒。

                使用相纸印相时会自动补偿亮度，+1 EV 不一定让成片亮一档。调整成片明暗，优先使用“显影前 → 印相 → 印相曝光”，保留相纸的影调响应。

                后期微调或反转片直扫，可用“显影后 → 光线 → 曝光”。
                """)
            featureToggle("使用原片白平衡", key: \.cameraAsShot)
            if !session.edit.cameraAsShot {
                slider("输入色温", \.cameraTemperature, range: 2000...10000, suffix: " K")
                slider("输入色调", \.cameraTint, range: -100...100)
            }
        }
    }

    private var printPanel: some View {
        Group {
            if selectedFilm?.isPositive == true {
                panelLabel("反转片直扫")
            } else {
                HStack {
                    Text("相纸").font(.system(size: 11))
                    Spacer()
                    let paperName = paperStocks.first { $0.id == session.edit.printStock }?.name ?? session.edit.printStock
                    Menu {
                        Picker("相纸", selection: binding(\.printStock)) {
                            ForEach(paperStocks) { stock in Text(stock.name).tag(stock.id) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(paperName).lineLimit(1).truncationMode(.tail)
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9))
                        }
                    }
                    .font(.system(size: 11))
                    .accessibilityLabel("相纸").accessibilityValue(paperName)
                }
                slider("印相曝光", \.printExposureEV, range: -3...3, decimals: 2, suffix: " EV")
                if selectedFilm?.isMonochrome != true {
                    slider("黄滤镜", \.filterY, range: -1...1, scale: 100)
                    slider("品红滤镜", \.filterM, range: -1...1, scale: 100)
                }
                featureToggle("相纸辉光", key: \.glareActive)
                if session.edit.glareActive { slider("辉光强度", \.glareAmount, range: 0...30, decimals: 1) }
            }
        }
    }

    private var datePanel: some View {
        Group {
            Toggle(isOn: Binding(get: { session.edit.dateEnabled }, set: { enabled in
                session.updateEdit {
                    $0.dateEnabled = enabled
                    if session.currentPhoto?.capturedAt == nil { $0.dateUseShot = false }
                }
            })) { Text("日期后背").font(.system(size: 12, weight: .medium)) }
                .tint(MobileTheme.accent).controlSize(.mini)
            if session.edit.dateEnabled {
                Toggle("使用拍摄日期", isOn: binding(\.dateUseShot))
                    .font(.system(size: 11)).tint(MobileTheme.accent).controlSize(.mini)
                    .disabled(session.currentPhoto?.capturedAt == nil)
                if session.currentPhoto?.capturedAt == nil {
                    Text("无拍摄日期")
                        .font(.system(size: 10)).foregroundStyle(MobileTheme.secondary)
                }
                if !session.edit.dateUseShot {
                    DatePicker("自定义日期", selection: binding(\.dateDate), displayedComponents: .date)
                        .font(.system(size: 11)).datePickerStyle(.compact)
                }
                HStack {
                    Text("样式").font(.system(size: 11))
                    Spacer()
                    Picker("日期样式", selection: binding(\.dateStyle)) {
                        Text("年 / 月 / 日").tag("ymd")
                        Text("日 / 月 / 年").tag("dmy")
                        Text("点阵日期").tag("dots")
                    }
                    .pickerStyle(.menu).font(.system(size: 11))
                }
                Picker("日期位置", selection: binding(\.dateLeft)) {
                    Text("左下角").tag(true)
                    Text("右下角").tag(false)
                }
                .pickerStyle(.segmented)
                slider("日期大小", \.dateSize, range: 0.012...0.09, decimals: 1, suffix: "%", scale: 100)
            }
        }
    }

    private var lightPanel: some View {
        Group {
            slider("曝光", \.postExposure, range: -3...3, decimals: 2, suffix: " EV")
            slider("对比度", \.contrast, range: -1...1, scale: 100)
            slider("高光", \.highlights, range: -1...1, scale: 100)
            slider("阴影", \.shadows, range: -1...1, scale: 100)
        }
    }

    private var colorPanel: some View {
        Group {
            slider("色温", \.temperature, range: -1...1, scale: 100)
            slider("色调", \.tint, range: -1...1, scale: 100)
            slider("自然饱和度", \.vibrance, range: -1...1, scale: 100)
            slider("饱和度", \.saturation, range: -1...1, scale: 100)
        }
    }

    private var cropPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("裁切与几何")
                .font(.system(size: 13, weight: .semibold))
            Text("自由或固定比例裁切、任意角度与 90° 旋转、水平/垂直翻转。确认后写入这张照片的编辑，原图不变。")
                .font(.system(size: 10))
                .foregroundStyle(MobileTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                session.beginCropEditing()
            } label: {
                Label("打开裁切编辑器", systemImage: "crop.rotate")
                    .frame(maxWidth: .infinity, minHeight: 46)
            }
            .buttonStyle(MobilePrimaryButtonStyle())
            .accessibilityIdentifier("crop-open-editor")
        }
    }

    private var curvesPanel: some View {
        VStack(spacing: 13) {
            HStack(spacing: 8) {
                ForEach(CurveChannel.allCases) { channel in
                    Button { curveChannel = channel } label: {
                        Text(channel == .rgb ? "RGB" : String(channel.rawValue.prefix(1)).uppercased())
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .frame(width: channel == .rgb ? 42 : 30, height: 25)
                            .foregroundStyle(curveChannel == channel ? channelColor(channel) : MobileTheme.secondary)
                            .background(curveChannel == channel ? channelColor(channel).opacity(0.12) : .clear, in: Capsule())
                            .overlay(Capsule().strokeBorder(curveChannel == channel ? channelColor(channel).opacity(0.6) : MobileTheme.line))
                    }
                }
                Spacer(minLength: 0)
                Menu {
                    Button("线性") { setCurve(ToneCurves.identity.rgb) }
                    Button("柔和 S 曲线") { setCurve(ToneCurves.soft.rgb) }
                    Button("褪色") { setCurve(ToneCurves.fade.rgb) }
                } label: {
                    Text("预设").font(.system(size: 10))
                    Image(systemName: "chevron.down").font(.system(size: 8))
                }
                Button { setCurve(ToneCurves.identity.rgb) } label: {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 12)).frame(width: 27, height: 27)
                }
                .accessibilityLabel("重置当前通道曲线")
            }
            MobileToneCurveEditor(points: Binding(get: { session.edit.curves[curveChannel] }, set: { next in
                session.updateEdit { $0.curves[curveChannel] = next }
            }), tint: channelColor(curveChannel), onBegin: { session.beginGesture() }, onEnd: { session.endGesture() })
            .id(curveChannel)
        }
    }

    private func setCurve(_ points: [CurvePoint]) { session.updateEdit { $0.curves[curveChannel] = points } }
    private func channelColor(_ channel: CurveChannel) -> Color {
        switch channel { case .rgb: MobileTheme.accent; case .red: Color(red: 0.93, green: 0.42, blue: 0.38); case .green: Color(red: 0.46, green: 0.75, blue: 0.53); case .blue: Color(red: 0.38, green: 0.60, blue: 0.91) }
    }

    private var effectsPanel: some View {
        Group {
            slider("暗角", \.vignette, range: 0...1, scale: 100)
        }
    }

    private func featureToggle(_ title: String, key: WritableKeyPath<MobileEdit, Bool>) -> some View {
        Toggle(isOn: binding(key)) { Text(title).font(.system(size: 12, weight: .medium)) }
            .tint(MobileTheme.accent).controlSize(.mini)
    }
}
