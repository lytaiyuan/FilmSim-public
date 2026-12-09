import SwiftUI
import UIKit

/// One reliable way to lower the software keyboard from any editor surface.
/// SwiftUI sheets keep their own toolbar hosts, while inline editor fields use
/// a visible compact-key affordance next to the field.
enum MobileKeyboard {
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
    }
}

enum MobileTheme {
    static let background = Color(red: 0.075, green: 0.075, blue: 0.075)
    static let surface = Color(red: 0.115, green: 0.115, blue: 0.11)
    static let raised = Color(red: 0.16, green: 0.155, blue: 0.145)
    static let accent = Color(red: 0.87, green: 0.72, blue: 0.48)
    static let text = Color(red: 0.94, green: 0.93, blue: 0.90)
    static let secondary = Color(red: 0.62, green: 0.59, blue: 0.53)
    static let line = Color.white.opacity(0.075)
}

struct MobilePrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(MobileTheme.background)
            .background(MobileTheme.accent.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct MobileSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(MobileTheme.text.opacity(configuration.isPressed ? 0.65 : 1))
            .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(MobileTheme.line))
    }
}

struct MobileSheetHeading: View {
    let title: String

    var body: some View {
        Text(title).font(.system(size: 22, weight: .semibold))
            .foregroundStyle(MobileTheme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func mobileSheetAppearance() -> some View {
        self.presentationDragIndicator(.visible)
            .presentationBackground(MobileTheme.surface)
            .preferredColorScheme(.dark)
            .tint(MobileTheme.accent)
    }
}
