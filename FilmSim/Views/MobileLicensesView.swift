import SwiftUI

/// Concise in-app open-source acknowledgements: FilmSim under
/// GPL-3.0-or-later, the spektrafilm model and material data (GPL-3.0-or-later
/// for the code, CC BY-SA 4.0 for the profiles and LUTs), and the third-party
/// components bundled with the app.
@MainActor
struct MobileLicensesView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    MobileSheetHeading(title: "开源与致谢")

                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeader("FilmSim", tag: "GPL-3.0-or-later")
                        sectionText("FilmSim 以 GPL-3.0-or-later 发布。")
                        HStack(spacing: 14) {
                            sectionLink("源码", url: MobileSupport.sourceCodeURL,
                                        identifier: "licenses-filmsim-source")
                            sectionLink("GPL-3.0 许可", url: MobileSupport.gplURL,
                                        identifier: "licenses-gpl")
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeader("spektrafilm", tag: "GPL-3.0-or-later · CC BY-SA 4.0")
                        sectionText("显影模型与胶片、相纸材料档案来自上游 spektrafilm 项目（Andrea Volpato）：代码与模型为 GPL-3.0-or-later，材料档案与印相 LUT 为 CC BY-SA 4.0。")
                        HStack(spacing: 14) {
                            sectionLink("GitHub", url: MobileSupport.spektrafilmURL,
                                        identifier: "licenses-spektrafilm")
                            sectionLink("CC BY-SA 4.0 许可", url: MobileSupport.ccBYSAURL,
                                        identifier: "licenses-cc-by-sa")
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeader("第三方组件", tag: "OFL · Apache-2.0 · BSD")
                        sectionText("随 App 打包的字体（SIL OFL 1.1 等）、metal-cpp 与 libjpeg-turbo 按各自许可分发。")
                    }

                    Text("FilmSim 是基于 spektrafilm 的独立项目，非官方版本。")
                        .font(.system(size: 11))
                        .foregroundStyle(MobileTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("© 2026 FilmSim")
                        .font(.system(size: 10))
                        .foregroundStyle(MobileTheme.secondary.opacity(0.7))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 2)
                }
                .padding(24).padding(.top, 10)
            }
            .background(MobileTheme.surface)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", systemImage: "checkmark") { dismiss() }
                        .font(.system(size: 12))
                }
            }
        }
        .presentationDetents([.large])
        .mobileSheetAppearance()
        .accessibilityIdentifier("licenses-page")
    }

    private func sectionHeader(_ title: String, tag: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MobileTheme.text)
            Spacer(minLength: 8)
            Text(tag)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(MobileTheme.accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(MobileTheme.accent.opacity(0.12), in: Capsule())
        }
    }

    private func sectionText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(MobileTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func sectionLink(_ label: String, url: URL?, identifier: String) -> some View {
        if let url {
            Link(label, destination: url)
                .font(.system(size: 12))
                .foregroundStyle(MobileTheme.accent)
                .accessibilityIdentifier(identifier)
        }
    }
}
