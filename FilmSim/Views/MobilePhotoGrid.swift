import SwiftUI

/// Columns shared by the library and the system photo picker: three flexible
/// columns on compact widths, or the adaptive grid on regular widths. The Duo's
/// expanded six-column gallery lives in `DuoPhotoGrid`.
struct MobilePhotoGridLayout {
    let columns: [GridItem]

    init(horizontalSizeClass: UserInterfaceSizeClass?) {
        if horizontalSizeClass == .regular {
            columns = [GridItem(.adaptive(minimum: 150), spacing: 3)]
        } else {
            columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 3)
        }
    }
}
