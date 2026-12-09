import SwiftUI
import UIKit

struct MobileAboutView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var limitsFullResolutionDuration = MobileExportPreferences().limitsFullResolutionDuration
    @State private var showsContact = false
    @State private var showsLicenses = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    MobileSheetHeading(title: "设置")
                    settingsGroup(title: "拍摄") {
                        NavigationLink {
                            MobileCaptureSettingsView(onDone: { dismiss() })
                        } label: {
                            settingsNavigationRow(icon: "camera",
                                                  title: "拍摄设置",
                                                  detail: "原片保存、拍摄记忆与取景辅助")
                        }
                        .buttonStyle(.plain)
                        .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityIdentifier("settings-camera")
                    }
                    settingsGroup(title: "导出") {
                        VStack(alignment: .leading, spacing: 12) {
                            Toggle("限制完整分辨率导出不超过 1 分钟", isOn: $limitsFullResolutionDuration)
                                .font(.system(size: 13))
                                .accessibilityIdentifier("settings-limit-full-export")
                                .onChange(of: limitsFullResolutionDuration) { _, value in
                                    MobileExportPreferences().setLimitsFullResolutionDuration(value)
                                }
                            Text("开启时，预计超过 1 分钟的完整分辨率会改用推荐的低像素，运行超过 1 分钟会取消并重试 4096。关闭后允许选择完整分辨率并等待更久；文件后备内存失败时仍会自动改用 4096。导出格式与质量仍在导出面板中选择。")
                                .font(.system(size: 12)).foregroundStyle(MobileTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(17)
                        .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                    }
                    supportSection
                    footer
                }
                .padding(24).padding(.top, 10)
            }
            .background(MobileTheme.surface)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: "checkmark") { dismiss() }.font(.system(size: 12)) } }
        }
        .sheet(isPresented: $showsContact) { MobileContactView() }
        .sheet(isPresented: $showsLicenses) { MobileLicensesView() }
        .presentationDetents([.large]).mobileSheetAppearance()
    }

    private func settingsGroup<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 15, weight: .medium))
            content()
        }
    }

    private func settingsNavigationRow(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(MobileTheme.accent)
                .frame(width: 30, height: 30)
                .background(MobileTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(MobileTheme.text)
                Text(detail).font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(MobileTheme.secondary.opacity(0.8))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    private var supportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("支持与关于").font(.system(size: 15, weight: .medium))
            VStack(spacing: 0) {
                supportRow(icon: "lock.shield", title: "隐私政策", detail: "照片与权限说明",
                           trailing: "arrow.up.right", identifier: "settings-privacy") {
                    open(MobileSupport.privacyURL)
                }
                supportDivider
                supportRow(icon: "safari", title: "App 主页", detail: "filmsim.pages.dev",
                           trailing: "arrow.up.right", identifier: "settings-homepage") {
                    open(MobileSupport.homepageURL)
                }
                supportDivider
                supportRow(icon: "doc.text", title: "开源与致谢",
                           detail: "GPL-3.0 · CC BY-SA 4.0",
                           trailing: "chevron.right", identifier: "settings-licenses") {
                    showsLicenses = true
                }
                supportDivider
                supportRow(icon: "envelope", title: "联系我", detail: "filmsim@outlook.com · 微信",
                           trailing: "chevron.right", identifier: "settings-contact") {
                    showsContact = true
                }
            }
            .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var supportDivider: some View {
        Rectangle().fill(MobileTheme.line).frame(height: 1).padding(.leading, 56)
    }

    private func supportRow(icon: String, title: String, detail: String, trailing: String,
                            identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(MobileTheme.accent)
                    .frame(width: 30, height: 30)
                    .background(MobileTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(MobileTheme.text)
                    Text(detail).font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: trailing)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MobileTheme.secondary.opacity(0.8))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private func open(_ url: URL?) {
        guard let url else { return }
        openURL(url)
    }

    private var footer: some View {
        VStack(spacing: 5) {
            Text(versionText).font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
            Text("FilmSim · 把暗房，放进口袋")
                .font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
            Text("© 2026 FilmSim")
                .font(.system(size: 10)).foregroundStyle(MobileTheme.secondary.opacity(0.7))
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        if let build = info?["CFBundleVersion"] as? String, !build.isEmpty {
            return "版本 \(version) (\(build))"
        }
        return "版本 \(version)"
    }
}

/// One secondary settings page for the camera preferences shared with the
/// in-camera sheet. Keeping the two surfaces on the same model avoids a second
/// source of truth while the generic settings page stays short.
@MainActor
struct MobileCaptureSettingsView: View {
    let onDone: () -> Void
    @State private var preferences = MobileCapturePreferences.load()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                captureGroup(title: "原片与启动") {
                    Toggle("确认后另存原片到系统相册", isOn: $preferences.saveOriginalsToPhotos)
                        .font(.system(size: 13))
                        .accessibilityIdentifier("settings-auto-save-originals")
                    footnote("确认保存后，DNG 原片会存入 FilmSim；开启此项还会另存系统相册。此设置不影响成片导出。")
                    captureDivider
                    Toggle("记住拍摄设置", isOn: $preferences.rememberCameraSettings)
                        .font(.system(size: 13))
                        .accessibilityIdentifier("settings-remember-camera-settings")
                    footnote("开启后，下次打开拍摄会恢复上次的档位、曝光和闪光灯设置；关闭时每次新打开恢复 AUTO、自动 ISO/光圈和闪光灯关闭。镜头、RAW 格式、尺寸与白平衡仍按现有机制保留。")
                }
                captureGroup(title: "取景辅助") {
                    Toggle("九宫格", isOn: $preferences.showsGrid)
                        .font(.system(size: 13))
                        .accessibilityIdentifier("settings-shows-grid")
                    captureDivider
                    Toggle("水平仪", isOn: $preferences.showsLevel)
                        .font(.system(size: 13))
                        .accessibilityIdentifier("settings-shows-level")
                    captureDivider
                    Toggle("直方图", isOn: $preferences.showsHistogram)
                        .font(.system(size: 13))
                        .accessibilityIdentifier("settings-shows-histogram")
                }
            }
            .padding(24)
        }
        .background(MobileTheme.surface)
        .navigationTitle("拍摄设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成", systemImage: "checkmark") { onDone() }
                    .font(.system(size: 12))
            }
        }
        .onChange(of: preferences) { _, value in value.save() }
    }

    private func captureGroup<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 15, weight: .medium))
            VStack(alignment: .leading, spacing: 12) {
                content()
            }
            .padding(17)
            .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(MobileTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var captureDivider: some View {
        Rectangle().fill(MobileTheme.line).frame(height: 1).padding(.vertical, 2)
    }
}

/// The paper contact card is deliberately printed rather than a dark settings
/// card: the QR is new artwork (see Tools/build-wechat-qr.py), and the card
/// keeps it clean against the app's night surface.
@MainActor
struct MobileContactView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var copiedEmail = false

    private let paper = Color(red: 0.957, green: 0.925, blue: 0.878)
    private let ink = Color(red: 0.090, green: 0.078, blue: 0.063)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    MobileSheetHeading(title: "联系我")
                    Text("关于 FilmSim 的问题、建议或合作，都可以直接找我。")
                        .font(.system(size: 13)).foregroundStyle(MobileTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    emailCard
                    wechatCard
                    Text("邮件我会尽快回复。")
                        .font(.system(size: 11)).foregroundStyle(MobileTheme.secondary.opacity(0.85))
                }
                .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 20)
            }
            .background(MobileTheme.surface)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: "checkmark") { dismiss() }.font(.system(size: 12)) } }
        }
        .presentationDetents([.large]).mobileSheetAppearance()
    }

    private var emailCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("EMAIL · 邮箱")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .tracking(2.1).foregroundStyle(MobileTheme.accent.opacity(0.8))
            Text(MobileSupport.email)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(MobileTheme.text)
                .textSelection(.enabled)
            HStack(spacing: 10) {
                Button("写邮件", systemImage: "paperplane") { openMail() }
                    .buttonStyle(MobilePrimaryButtonStyle())
                    .accessibilityIdentifier("contact-email-send")
                Button(copiedEmail ? "已复制" : "复制邮箱",
                       systemImage: copiedEmail ? "checkmark" : "doc.on.doc") { copyEmail() }
                    .buttonStyle(MobileSecondaryButtonStyle())
                    .accessibilityIdentifier("contact-email-copy")
            }
        }
        .padding(16).background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 12))
    }

    private var wechatCard: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("WECHAT · 微信")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .tracking(2.1).foregroundStyle(ink.opacity(0.55))
                Spacer(minLength: 8)
                Text("扫码加好友")
                    .font(.system(size: 10)).foregroundStyle(ink.opacity(0.45))
            }
            .frame(maxWidth: .infinity)
            Image("WeChatQR")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: 230)
                .padding(.top, 12)
                .accessibilityLabel("微信二维码，扫码添加 FilmSim 作者")
                .accessibilityIdentifier("contact-wechat-qr")
            Text("微信扫一扫，加我为好友")
                .font(.system(size: 16, weight: .regular, design: .serif))
                .foregroundStyle(ink)
                .padding(.top, 10)
            Text("添加时请备注 FilmSim")
                .font(.system(size: 11)).foregroundStyle(ink.opacity(0.55))
                .padding(.top, 5)
            Rectangle().fill(ink.opacity(0.12)).frame(height: 0.5).padding(.top, 12)
            HStack {
                Text("FILMSIM · 把暗房，放进口袋")
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .tracking(0.9).foregroundStyle(ink.opacity(0.45))
                Spacer(minLength: 8)
                Text("2026")
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundStyle(ink.opacity(0.45))
            }
            .padding(.top, 8)
        }
        .padding(18)
        .background(paper, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(ink.opacity(0.08)))
    }

    private func openMail() {
        if let url = MobileSupport.mailURL { openURL(url) }
    }

    private func copyEmail() {
        UIPasteboard.general.string = MobileSupport.email
        copiedEmail = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copiedEmail = false
        }
    }
}
