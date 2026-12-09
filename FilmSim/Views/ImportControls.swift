import SwiftUI

@MainActor
struct MobileImportSheet: View {
    let choosePhotos: () -> Void
    let chooseFiles: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mobileSheetLayout) private var layout

    /// The sheet's presentation chrome is a policy value, not a device check:
    /// every family runs this same import sheet and its actions.
    private var usesSystemChrome: Bool { layout.usesSystemChrome }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !usesSystemChrome { MobileSheetHeading(title: "添加照片") }
            Text("建议导入 RAW 格式照片，保留更多影像细节，胶片味道更浓。")
                .font(.system(size: 13))
                .foregroundStyle(MobileTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("raw-import-recommendation")
            Button(action: choosePhotos) {
                Label("照片图库", systemImage: "photo.on.rectangle")
            }
            .buttonStyle(MobilePrimaryButtonStyle())
            Button(action: chooseFiles) {
                Label("文件", systemImage: "folder")
            }
            .buttonStyle(MobileSecondaryButtonStyle())
        }
        .padding(24)
        .padding(.top, 14)
        .navigationTitle(usesSystemChrome ? "添加照片" : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if usesSystemChrome {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .mobileSystemNavigation()
        .presentationDetents([.height(310), .large])
        .mobileSheetAppearance()
    }
}
