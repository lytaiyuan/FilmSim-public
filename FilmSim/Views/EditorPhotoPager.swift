import SwiftUI

/// Interactive left/right paging for the open photo: the picture follows the
/// finger, the neighbouring photo slides in behind it, and releasing past the
/// threshold commits the change. While the photo is zoomed in, or a crop is
/// being edited, the canvas keeps its own pan and this pager stays out of the
/// way.
@MainActor
struct EditorPhotoPager: ViewModifier {
    let session: MobileSession
    let width: CGFloat
    let height: CGFloat
    let canvasScale: CGFloat
    let fullScreen: Bool

    @State private var drag: CGFloat = 0
    @State private var direction = 0
    @State private var neighbor: CGImage?
    @State private var settling = false

    private var horizontalInset: CGFloat { fullScreen ? 0 : 12 }
    private var topInset: CGFloat { fullScreen ? 0 : 5 }
    private var bottomInset: CGFloat { fullScreen ? 0 : 45 }

    private var canPage: Bool {
        !settling && canvasScale <= 1.001 &&
            !session.isSelecting && !session.isDeletingPhotos && width > 1
    }

    private var neighborScale: CGFloat {
        let progress = min(1, abs(drag)/max(width, 1))
        return 1 - 0.06*(1 - progress)
    }

    func body(content: Content) -> some View {
        ZStack {
            if let neighbor, direction != 0, abs(drag) > 0.5 {
                Image(decorative: neighbor, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: max(1, width - horizontalInset*2),
                           height: max(1, height - topInset - bottomInset))
                    .background(Color.black)
                    .padding(.horizontal, horizontalInset)
                    .padding(.top, topInset)
                    .padding(.bottom, bottomInset)
                    .offset(x: (direction > 0 ? width : -width) + drag)
                    .scaleEffect(neighborScale, anchor: .center)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            content.offset(x: drag)
        }
        .clipped()
        .contentShape(Rectangle())
        .gesture(dragGesture)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { value in
                guard canPage else { return }
                let dx = value.translation.width
                // Leave mostly-vertical drags to the tools below the photo.
                guard abs(dx) > abs(value.translation.height)*0.9 else { return }
                let nextDirection = dx < 0 ? 1 : -1
                if direction != nextDirection || neighbor == nil {
                    direction = nextDirection
                    neighbor = session.neighborImage(nextDirection)
                }
                // The first and last photo rubber-band instead of leaving a gap.
                drag = session.canOpenAdjacent(nextDirection) ? dx : dx*0.2
            }
            .onEnded { value in
                guard canPage else {
                    drag = 0; direction = 0; neighbor = nil
                    return
                }
                let predicted = value.predictedEndTranslation.width
                let commit = direction != 0 && session.canOpenAdjacent(direction) &&
                    abs(predicted) > width*0.28
                if commit {
                    settling = true
                    let dir = direction
                    withAnimation(.snappy(duration: 0.26)) {
                        drag = dir > 0 ? -width : width
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.27) {
                        session.openAdjacent(dir)
                        drag = 0
                        direction = 0
                        neighbor = nil
                        settling = false
                    }
                } else {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { drag = 0 }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
                        if drag == 0, !settling { direction = 0; neighbor = nil }
                    }
                }
            }
    }
}
