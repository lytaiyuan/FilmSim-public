import SwiftUI
import UIKit

extension MobileCapturePhotoSaveStatus {
    var displayName: String {
        switch self {
        case .notRequested: "仅保存在 FilmSim"
        case .pending: "等待保存到系统相册"
        case .submitting: "正在保存到系统相册"
        case .saved: "原片已保存到系统相册"
        case .failed: "原片未保存到系统相册"
        case .unknown: "系统相册保存结果未知"
        }
    }
}

@MainActor
struct MobileCaptureSaveView: View {
    @Bindable var session: MobileSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var confirmsUnknownRetry = false

    private var receipt: MobileCapturePhotoSave? {
        session.selection.flatMap { session.capturePhotoSave(for: $0) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    MobileSheetHeading(title: "拍摄原片")
                    Text("原片已保存在 FilmSim，编辑和系统相册另存互不影响。")
                        .font(.system(size: 13)).foregroundStyle(MobileTheme.secondary)
                    if let receipt {
                        Label(receipt.status.displayName,
                              systemImage: receipt.status == .saved ? "checkmark.circle" : "photo")
                            .font(.system(size: 15, weight: .medium))
                            .accessibilityIdentifier("capture-original-save-status")
                        if let message = receipt.message {
                            Text(message).font(.system(size: 12)).foregroundStyle(MobileTheme.secondary)
                        }
                        // Only show a notice owned by this photo, never in every
                        // photo's original-save sheet.
                        if let notice = session.captureSaveNotice,
                           session.captureSaveNoticeID == receipt.id {
                            Text(notice).font(.system(size: 12)).foregroundStyle(MobileTheme.secondary)
                        }
                        if session.savingCaptureID == receipt.id {
                            ProgressView("正在另存原片").font(.system(size: 13))
                        } else if receipt.status == .unknown {
                            Text("系统可能已经保存这张原片。再次另存可能在系统相册中产生重复照片。")
                                .font(.system(size: 13)).foregroundStyle(MobileTheme.secondary)
                            Button("再次另存原片") { confirmsUnknownRetry = true }
                                .buttonStyle(MobilePrimaryButtonStyle())
                                .disabled(session.savingCaptureID != nil || session.busy)
                                .accessibilityIdentifier("capture-original-retry-unknown")
                        } else if receipt.status == .failed || receipt.status == .notRequested || receipt.status == .pending {
                            Button(receipt.status == .failed ? "重试保存原片" : "保存原片到系统相册") {
                                session.retryCapturedOriginal(receipt.id)
                            }
                            .buttonStyle(MobilePrimaryButtonStyle())
                            .disabled(session.savingCaptureID != nil || session.busy)
                            .accessibilityIdentifier("capture-original-retry")
                        }
                        if receipt.status == .failed {
                            Button("打开系统设置") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                            }
                            .buttonStyle(MobileSecondaryButtonStyle())
                        }
                        ShareLink(item: receipt.sourceURL) { Label("分享原片", systemImage: "square.and.arrow.up") }
                            .buttonStyle(MobileSecondaryButtonStyle())
                    } else {
                        Text("原片保存在 FilmSim 内置相册。")
                            .font(.system(size: 13)).foregroundStyle(MobileTheme.secondary)
                    }
                }
                .padding(24)
            }
            .background(MobileTheme.surface)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: "checkmark") { dismiss() } } }
        }
        .foregroundStyle(MobileTheme.text)
        .tint(MobileTheme.accent)
        .presentationDetents([.medium, .large])
        .mobileSheetAppearance()
        .alert("再次保存可能产生重复照片", isPresented: $confirmsUnknownRetry) {
            Button("再次另存") {
                if let id = receipt?.id { session.retryCapturedOriginal(id, allowUnknownRetry: true) }
            }
            Button("取消", role: .cancel) { }
        } message: { Text("此前提交给系统的保存结果未知。FilmSim 中的原片始终保留。") }
    }
}
