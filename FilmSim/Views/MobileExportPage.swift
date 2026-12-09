import SwiftUI

/// The full-screen export page. The status area fills the page and stays
/// centred in the window for every state, with no reserved bands.
@MainActor
struct MobileExportPage: View {
    @Bindable var session: MobileSession
    let state: MobileExportPageState
    let onCancel: () -> Void
    /// Continues the paused batch at the size it was already using.
    let onResume: () -> Void
    /// Continues it at a smaller target the page offers after a GPU failure.
    let onRetry: (Int) -> Void
    let onDismiss: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 520
            ScrollView {
                statusContent(compact: compact)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: geometry.size.height)
                    .padding(.horizontal, compact ? 20 : 28)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
        }
        .background(MobileTheme.background.ignoresSafeArea())
        .foregroundStyle(MobileTheme.text)
        .tint(MobileTheme.accent)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("export-page")
        .accessibilityAddTraits(.isModal)
    }

    // MARK: - Status area

    private func statusContent(compact: Bool) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: compact ? 16 : 24)
            indicator(size: compact ? 64 : 86)
            VStack(spacing: compact ? 7 : 10) {
                Text(title)
                    .font(.system(size: compact ? 22 : 25, weight: .semibold))
                    .foregroundStyle(MobileTheme.text)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("export-page-title")
                if let detail {
                    Text(detail)
                        .font(.system(size: compact ? 13 : 14))
                        .foregroundStyle(MobileTheme.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("export-page-status")
                }
            }
            .padding(.top, compact ? 16 : 24)
            if case .exporting = state {
                progressSection.padding(.top, compact ? 18 : 28)
            } else if case .completed(let report) = state {
                VStack(spacing: compact ? 6 : 8) {
                    Text("\(completedPercent)%")
                        .font(.system(size: 12, design: .monospaced)).monospacedDigit()
                        .foregroundStyle(MobileTheme.secondary)
                        .accessibilityLabel("导出进度")
                        .accessibilityIdentifier("export-page-percent")
                    Text("已生成 \(report.fileCount) 个文件。")
                        .font(.system(size: 12))
                        .foregroundStyle(MobileTheme.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    if let size = report.outputSize, report.totalCount == 1,
                       report.retryLongEdge != nil || report.fellBack {
                        // A retried or automatically downgraded file states the
                        // size that actually reached the album, not the size
                        // that was requested.
                        Text("实际出图 \(size.width)×\(size.height) px")
                            .font(.system(size: 12)).monospacedDigit()
                            .foregroundStyle(MobileTheme.secondary)
                            .accessibilityIdentifier("export-page-output-size")
                    }
                }
                .padding(.top, compact ? 12 : 18)
                .padding(.horizontal, 8)
            } else if case .interrupted(let interruption) = state {
                VStack(spacing: compact ? 6 : 8) {
                    Text("\(interruptedPercent)%")
                        .font(.system(size: 12, design: .monospaced)).monospacedDigit()
                        .foregroundStyle(MobileTheme.secondary)
                        .accessibilityLabel("导出进度")
                        .accessibilityIdentifier("export-page-percent")
                    Text("已存到相册 \(interruption.savedCount) / \(interruption.totalCount)")
                        .font(.system(size: 12)).monospacedDigit()
                        .foregroundStyle(MobileTheme.secondary)
                        .accessibilityIdentifier("export-page-saved")
                }
                .padding(.top, compact ? 12 : 18)
            }
            Spacer(minLength: compact ? 16 : 28)
            actionButton
                .frame(maxWidth: 260)
            Spacer(minLength: compact ? 12 : 24)
        }
    }

    private var title: String {
        switch state {
        case .exporting(let isOriginal):
            return isOriginal ? "正在导出原片" : "正在导出"
        case .interrupted(let interruption):
            return interruption.cause == .background ? "导出已暂停" : "导出已中断"
        case .completed(let report):
            if report.cancelled { return "已取消导出" }
            return report.isOriginal ? "原片导出成功" : "导出成功"
        }
    }

    private var detail: String? {
        switch state {
        case .exporting:
            return session.exportStatus.isEmpty ? nil : session.exportStatus
        case .interrupted(let interruption):
            return interruption.detail
        case .completed(let report):
            return report.status.isEmpty ? nil : report.status
        }
    }

    @ViewBuilder
    private func indicator(size: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(indicatorFill)
                .frame(width: size, height: size)
            Circle()
                .strokeBorder(indicatorStroke, lineWidth: 1.5)
                .frame(width: size, height: size)
            switch state {
            case .exporting:
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.large)
                    .tint(MobileTheme.accent)
            case .interrupted(let interruption):
                Image(systemName: interruption.cause == .background ? "pause.fill" : "exclamationmark.triangle")
                    .font(.system(size: size * 0.34, weight: .semibold))
                    .foregroundStyle(MobileTheme.accent)
            case .completed(let report) where report.cancelled:
                Image(systemName: "xmark")
                    .font(.system(size: size * 0.35, weight: .semibold))
                    .foregroundStyle(MobileTheme.secondary)
            case .completed:
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(MobileTheme.accent)
            }
        }
        .accessibilityHidden(true)
    }

    private var indicatorFill: Color {
        switch state {
        case .exporting:
            MobileTheme.raised
        case .interrupted:
            MobileTheme.raised
        case .completed(let report):
            report.cancelled ? MobileTheme.raised : MobileTheme.accent.opacity(0.14)
        }
    }

    private var indicatorStroke: Color {
        switch state {
        case .exporting:
            MobileTheme.line
        case .interrupted(let interruption):
            interruption.cause == .background ? MobileTheme.line : MobileTheme.accent.opacity(0.55)
        case .completed(let report):
            report.cancelled ? MobileTheme.line : MobileTheme.accent.opacity(0.55)
        }
    }

    // MARK: - Live progress

    private var progressSection: some View {
        VStack(spacing: 14) {
            if !session.exportPhase.isEmpty {
                Text(session.exportPhase)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(MobileTheme.accent)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("export-page-phase")
            }
            VStack(spacing: 9) {
                progressBar
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(livePercent)%")
                        .font(.system(size: 12, design: .monospaced)).monospacedDigit()
                        .foregroundStyle(MobileTheme.secondary)
                        .accessibilityIdentifier("export-page-percent")
                    Spacer(minLength: 0)
                    Text(savedCountText)
                        .font(.system(size: 12)).monospacedDigit()
                        .foregroundStyle(MobileTheme.secondary)
                        .accessibilityIdentifier("export-page-saved")
                }
            }
        }
        .frame(maxWidth: 340)
    }

    private var progressBar: some View {
        ProgressView(value: liveFraction)
            .progressViewStyle(.linear)
            .tint(MobileTheme.accent)
            .accessibilityLabel("导出进度")
            .accessibilityValue(Text(accessibilityProgressValue))
            .accessibilityIdentifier("export-page-progress")
    }

    /// The whole render, not the current stage. The batch reducer owns the
    /// monotonic band mapping; the page only clamps the live bar below 100 %
    /// until the file is committed and PhotoKit confirms the save.
    private var liveFraction: Double {
        switch state {
        case .exporting(let isOriginal):
            let fraction = isOriginal
                ? (session.exportProgress ?? 0)
                : (session.exportBatch?.overallRenderFraction ?? 0)
            return min(0.99, max(0, fraction))
        case .interrupted:
            return min(0.99, max(0, session.exportBatch?.overallRenderFraction ?? 0))
        case .completed(let report):
            if report.cancelled {
                let last = session.exportBatch?.overallRenderFraction ?? 0
                return min(0.99, max(0, last))
            }
            return 1
        }
    }

    /// The frozen batch fraction a pause kept. Same monotonic value the live
    /// bar was showing, so the page does not rewind when it stops.
    private var interruptedPercent: Int {
        let fraction = session.exportBatch?.overallRenderFraction ?? 0
        return min(99, Int((min(1, max(0, fraction)) * 100).rounded(.down)))
    }

    private var livePercent: Int {
        Int((liveFraction * 100).rounded(.down))
    }

    private var completedPercent: Int {
        guard case .completed(let report) = state else { return livePercent }
        // A cancelled batch did not finish; showing 100% there would claim a
        // completion that never happened. An original export measures copied
        // files because its batch reducer never renders, while a rendered
        // export keeps the batch's frozen overall render fraction.
        guard report.cancelled else { return 100 }
        let fraction: Double
        if report.isOriginal {
            fraction = report.totalCount > 0
                ? Double(report.fileCount) / Double(report.totalCount) : 1
        } else {
            fraction = session.exportBatch?.overallRenderFraction ?? 0
        }
        return min(99, Int((min(1, max(0, fraction)) * 100).rounded(.down)))
    }

    private var accessibilityProgressValue: String {
        let percent = "\(livePercent)%"
        return session.exportPhase.isEmpty ? percent : "\(session.exportPhase) \(percent)"
    }

    private var savedCountText: String {
        "已存到相册 \(session.exportSavedFiles.count) / \(session.exportBatch?.totalCount ?? 0)"
    }

    // MARK: - Actions

    @ViewBuilder
    private var actionButton: some View {
        switch state {
        case .exporting:
            Button {
                onCancel()
            } label: {
                Text(session.exportBatch?.cancelRequested == true ? "正在取消…" : "取消导出")
            }
            .buttonStyle(MobileSecondaryButtonStyle())
            .disabled(session.exportBatch?.cancelRequested == true)
            .accessibilityIdentifier("export-page-cancel")
        case .interrupted(let interruption):
            VStack(spacing: 10) {
                if let retry = interruption.retryLongEdges.first {
                    Button("用 \(retry) 长边重试") { onRetry(retry) }
                        .buttonStyle(MobilePrimaryButtonStyle())
                        .accessibilityIdentifier("export-page-retry")
                }
                if interruption.retryLongEdges.isEmpty {
                    Button("继续导出", action: onResume)
                        .buttonStyle(MobilePrimaryButtonStyle())
                        .accessibilityIdentifier("export-page-resume")
                } else {
                    Button("按原尺寸继续", action: onResume)
                        .buttonStyle(MobileSecondaryButtonStyle())
                        .accessibilityIdentifier("export-page-resume")
                }
                Button("取消导出", action: onCancel)
                    .buttonStyle(MobileSecondaryButtonStyle())
                    .disabled(session.exportBatch?.cancelRequested == true)
                    .accessibilityIdentifier("export-page-cancel")
            }
        case .completed:
            Button("完成", action: onDismiss)
                .buttonStyle(MobilePrimaryButtonStyle())
                .accessibilityIdentifier("export-page-done")
        }
    }
}
