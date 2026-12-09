import SwiftUI

/// The Duo's expanded gallery: one continuous six-column grid across the inner
/// display, with no fold gap. Compact widths keep `MobilePhotoGridLayout`.
enum DuoPhotoGrid {
    static let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 6)
}
