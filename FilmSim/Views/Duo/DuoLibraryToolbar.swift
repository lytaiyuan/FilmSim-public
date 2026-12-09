import SwiftUI

/// The Duo gallery stays in the system navigation bar, so the system still
/// chooses its side or horizontal placement. `axisBehavior(.verticalPreferred)`
/// lets the custom labels join the vertical side bar (custom views default to
/// horizontal), and `sharedBackgroundVisibility(.hidden)` removes the system
/// glass so the buttons use the compact header's drawn style instead.
@available(iOS 27.1, *)
struct DuoLibraryToolbar: ToolbarContent {
    let onImport: () -> Void
    let onCapture: () -> Void
    let onSettings: () -> Void

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            actionButton(systemName: "plus", label: "添加照片",
                         identifier: "library-add-photo", filled: true, action: onImport)
            actionButton(systemName: "camera", label: "拍摄",
                         identifier: "library-camera", filled: false, action: onCapture)
        }
        .visibilityPriority(.high)
        .axisBehavior(.verticalPreferred)
        .sharedBackgroundVisibility(.hidden)

        ToolbarSpacer(.fixed, placement: .topBarTrailing)

        ToolbarItem(placement: .topBarTrailing) {
            actionButton(systemName: "gearshape", label: "设置",
                         identifier: "library-settings", filled: false, action: onSettings)
        }
        .axisBehavior(.verticalPreferred)
        .sharedBackgroundVisibility(.hidden)
    }

    private func actionButton(systemName: String, label: String, identifier: String,
                              filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
        }
        .buttonStyle(DuoLibraryActionButtonStyle(filled: filled))
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

@available(iOS 26.0, *)
private struct DuoLibraryActionButtonStyle: ButtonStyle {
    let filled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: filled ? 17 : 18, weight: filled ? .medium : .regular))
            .foregroundStyle(filled ? MobileTheme.accent : MobileTheme.text)
            .frame(width: filled ? 34 : 36, height: filled ? 34 : 36)
            .background {
                if filled {
                    RoundedRectangle(cornerRadius: 10).fill(MobileTheme.raised)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
    }
}
