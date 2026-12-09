import SwiftUI

enum MobileLibraryFilter: String, CaseIterable, Identifiable {
    case all = "全部照片", favorites = "已收藏", raw = "RAW"
    var id: Self { self }
}

@MainActor
/// The library wordmark set in Snell Roundhand. The text keeps its
/// accessibility identifier "FilmSim" so the existing library typography and
/// header-alignment probes still find it.
struct FilmSimBrandTitle: View {
    var fontSize: CGFloat = 32

    var body: some View {
        Text("FilmSim")
            .font(.custom("SnellRoundhand", size: fontSize))
            .foregroundStyle(MobileTheme.text)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("FilmSim")
    }
}

struct PhotoLibraryView: View {
    @Bindable var session: MobileSession
    @Binding var filter: MobileLibraryFilter
    let onImport: () -> Void
    let onCapture: () -> Void
    let onOpen: (UUID) -> Void
    let onCopy: () -> Void
    let onExport: () -> Void
    let onExportOriginal: (UUID) -> Void
    let onSettings: () -> Void
    let onDelete: (Set<UUID>) -> Void
    var showsHeader = true
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.mobileLibraryLayout) private var layout

    private var visiblePhotos: [MobilePhoto] {
        MobileLibrary.newestAddedFirst(session.photos).filter { photo in
            switch filter {
            case .all: true
            case .favorites: photo.isFavorite
            case .raw: photo.isRAW
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsHeader { header }
            if session.photos.isEmpty { emptyLibrary }
            else {
                libraryContent
                if session.isSelecting { selectionBar }
            }
        }
        .background(MobileTheme.background)
    }

    /// Only the Duo policy's expanded inner display uses the continuous
    /// six-column gallery; every compact or standard-width window keeps the
    /// shared compact/adaptive grid.
    private var usesExpandedGallery: Bool {
        layout.usesExpandedGallery && horizontalSizeClass == .regular
    }

    private static let filterHorizontalMargin: CGFloat = 20

    /// One hierarchy for every window shape: the filters and the inner viewport
    /// stay mounted when the Duo folds or unfolds, so only layout values change.
    private var libraryContent: some View {
        GeometryReader { geometry in
            let expanded = usesExpandedGallery
            // Outer horizontal occlusion applies only to the expanded gallery;
            // compact filters keep their baseline gutter and no occlusion.
            let outerOcclusion = expanded
                ? MobileLayoutInsets.resolve(layout.insetsForOcclusion, in: geometry)
                : EdgeInsets()
            let filterLeading = Self.filterHorizontalMargin + outerOcclusion.leading
            let filterTrailing = Self.filterHorizontalMargin + outerOcclusion.trailing
            let columns = expanded
                ? DuoPhotoGrid.columns
                : MobilePhotoGridLayout(horizontalSizeClass: horizontalSizeClass).columns
            VStack(spacing: 0) {
                filterBar(leadingInset: filterLeading, trailingInset: filterTrailing)
                GeometryReader { viewport in
                    // The viewport owns vertical occlusion plus the compact
                    // grid's original leading/trailing behavior.
                    let viewportOcclusion = MobileLayoutInsets.resolve(
                        layout.insetsForOcclusion, in: viewport
                    )
                    photoGrid(columns: columns,
                              insets: EdgeInsets(top: viewportOcclusion.top,
                                                 leading: expanded ? filterLeading
                                                     : viewportOcclusion.leading,
                                                 bottom: 14 + viewportOcclusion.bottom,
                                                 trailing: expanded ? filterTrailing
                                                     : viewportOcclusion.trailing))
                }
            }
        }
    }

    /// The one persistent scroll grid; only its columns and insets vary.
    private func photoGrid(columns: [GridItem], insets: EdgeInsets) -> some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(visiblePhotos) { photo in
                    photoCell(photo)
                }
            }
            .padding(.leading, insets.leading)
            .padding(.trailing, insets.trailing)
            .padding(.top, insets.top).padding(.bottom, insets.bottom)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            if session.isSelecting {
                Text("已选择 \(session.picked.count) 张")
                    .font(.system(size: 22, weight: .semibold))
            } else {
                FilmSimBrandTitle()
            }
            Spacer(minLength: 0)
            if session.isSelecting {
                Button("取消") { session.endSelection() }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(MobileTheme.accent)
                .frame(minWidth: 44, minHeight: 44)
            } else {
                // Add-photo sits first in the trailing group and settings last,
                // the opposite order from before the request to swap them.
                Button(action: onImport) {
                    Image(systemName: "plus").font(.system(size: 19, weight: .medium))
                        .frame(width: 42, height: 42)
                        .foregroundStyle(MobileTheme.accent)
                        .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("添加照片")
                .accessibilityIdentifier("library-add-photo")
                Button(action: onCapture) {
                    Image(systemName: "camera")
                        .font(.system(size: 19, weight: .regular))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(MobileTheme.text)
                .accessibilityLabel("拍摄")
                .accessibilityIdentifier("library-camera")
                Button(action: onSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 18, weight: .regular))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(MobileTheme.text)
                .accessibilityLabel("设置")
                .accessibilityIdentifier("library-settings")
            }
        }
        // The safe area already clears the status bar; extra top padding
        // pushed the title a whole line below it on a regular iPhone.
        .padding(.horizontal, 20).padding(.top, 2).padding(.bottom, 10)
    }

    private func filterBar(leadingInset: CGFloat, trailingInset: CGFloat) -> some View {
        HStack(spacing: 19) {
            ForEach(MobileLibraryFilter.allCases) { value in
                Button { filter = value } label: {
                    VStack(spacing: 11) {
                        Text(value.rawValue).font(.system(size: 12, weight: .medium))
                        Capsule().fill(filter == value ? MobileTheme.accent : .clear).frame(height: 2)
                    }
                    .foregroundStyle(filter == value ? MobileTheme.accent : MobileTheme.secondary)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            Spacer(minLength: 0)
            Text("\(visiblePhotos.count) 张").font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, trailingInset)
        .padding(.top, 2)
    }

    /// Opening records the visible order so the editor's left/right swipe
    /// follows the filter the library is showing.
    private func openPhoto(_ photo: MobilePhoto) {
        session.setOpenOrder(visiblePhotos.map(\.id))
        onOpen(photo.id)
    }

    private func photoCell(_ photo: MobilePhoto) -> some View {
        Button {
            if session.isSelecting { session.togglePick(photo.id) }
            else { openPhoto(photo) }
        } label: {
            Color.clear.aspectRatio(0.86, contentMode: .fit)
                .overlay {
                    // A mounted photo fills its cache with the finished frame;
                    // fitting shows all four outer edges instead of cropping them.
                    PhotoThumbnail(url: session.thumbnailURL(for: photo),
                                   contentMode: photo.edit.isFrameEnabled ? .fit : .fill)
                }
                .overlay(alignment: .bottomLeading) {
                    if photo.isRAW {
                        Text("RAW").font(.system(size: 8, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5).padding(.vertical, 3)
                            .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 3))
                            .padding(7)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if photo.isFavorite {
                        Image(systemName: "heart.fill").font(.system(size: 11))
                            .shadow(color: .black.opacity(0.8), radius: 3).padding(8)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if session.isSelecting {
                        Image(systemName: session.picked.contains(photo.id) ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 23, weight: .light))
                            .foregroundStyle(session.picked.contains(photo.id) ? MobileTheme.accent : .white)
                            .background(.black.opacity(0.25), in: Circle()).padding(7)
                    }
                }
                .overlay { Rectangle().strokeBorder(session.picked.contains(photo.id) && session.isSelecting ? MobileTheme.accent : .clear, lineWidth: 2) }
                .clipped()
                // The photo fills cells of one fixed aspect, so a landscape
                // source paints several points past its own column. Pin the
                // interactive region to the cell the user actually sees; a tap
                // on a neighbour must open that neighbour.
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task(id: session.thumbnailKey(for: photo)) { await session.prepareThumbnail(id: photo.id) }
        .onDisappear { session.cancelThumbnailRequest(id: photo.id) }
        .contextMenu {
            Button(photo.isFavorite ? "取消收藏" : "收藏", systemImage: photo.isFavorite ? "heart.slash" : "heart") { session.toggleFavorite(photo.id) }
            Button("编辑照片", systemImage: "slider.horizontal.3") { openPhoto(photo) }
            Button("导出未修改的原片", systemImage: "doc.badge.arrow.up") { onExportOriginal(photo.id) }
                .disabled(session.busy)
                .accessibilityIdentifier("library-export-original")
            Button("选择照片", systemImage: "checkmark.circle") {
                session.beginSelection()
                session.togglePick(photo.id)
            }
            Button("删除照片", systemImage: "trash", role: .destructive) { onDelete([photo.id]) }
                .disabled(session.busy)
                .accessibilityIdentifier("library-delete-photo")
        }
        .accessibilityIdentifier("library-photo-\(photo.id.uuidString)")
        .accessibilityLabel("\(photo.filename)\(photo.isRAW ? "，RAW" : "")\(session.picked.contains(photo.id) ? "，已选择" : "")")
    }

    private var selectionBar: some View {
        HStack(spacing: 0) {
            selectionAction("全选", icon: "checkmark.circle", disabled: visiblePhotos.isEmpty) { selectVisiblePhotos() }
            selectionAction("复制设置", icon: "doc.on.doc", disabled: session.picked.count != 1) { onCopy() }
            selectionAction("粘贴设置", icon: "document.on.clipboard", disabled: !session.canPaste || session.picked.isEmpty) { session.pasteSettings() }
            selectionAction("导出", icon: "square.and.arrow.up", disabled: session.picked.isEmpty, action: onExport)
            selectionAction("删除", icon: "trash", disabled: session.picked.isEmpty || session.busy,
                            role: .destructive) { onDelete(session.picked) }
                .accessibilityIdentifier("library-delete-selected")
        }
        .padding(.vertical, 10)
        .background(MobileTheme.surface)
        .overlay(alignment: .top) { Rectangle().fill(MobileTheme.line).frame(height: 1) }
    }

    private func selectionAction(_ title: String, icon: String, disabled: Bool,
                                 role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 18, weight: .light))
                Text(title).font(.system(size: 10))
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(disabled ? MobileTheme.secondary.opacity(0.35) : (role == .destructive ? .red : MobileTheme.accent))
        }
        .disabled(disabled)
    }

    private func selectVisiblePhotos() {
        if filter == .all { session.selectAll() }
        else {
            session.endSelection()
            session.beginSelection()
            for photo in visiblePhotos { session.togglePick(photo.id) }
        }
    }

    private var emptyLibrary: some View {
        VStack(spacing: 18) {
            Spacer()
            Text("暂无照片").font(.system(size: 14)).foregroundStyle(MobileTheme.secondary)
            Button(action: onImport) { Label("导入照片", systemImage: "plus") }
                .buttonStyle(MobilePrimaryButtonStyle()).frame(width: 168)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}
