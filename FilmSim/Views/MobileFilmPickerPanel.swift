import SwiftUI

/// Quick switching stays beside the photograph; the library gives all stocks
/// enough space for their artwork, categories and searchable model names.
@MainActor
struct MobileFilmPickerPanel: View {
    @Bindable var session: MobileSession
    @State private var category: MobileFilmCategory
    @State private var showsLibrary = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init(session: MobileSession) {
        self.session = session
        let selected = session.catalog.first { $0.id == session.edit.filmStock }
        _category = State(initialValue: selected?.filmCategory ?? .colorNegative)
    }

    private var selected: MobileStock? { session.catalog.first { $0.id == session.edit.filmStock } }
    private var films: [MobileStock] { MobileFilmCatalog.films(in: session.catalog, category: category) }

    var body: some View {
        VStack(alignment: .leading, spacing: verticalSizeClass == .compact ? 4 : 9) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("当前胶卷").font(.caption2).foregroundStyle(MobileTheme.secondary)
                    Text(selected?.name ?? "选择胶卷")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MobileTheme.text)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .accessibilityIdentifier("film-selected-stock")
                }
                Spacer(minLength: 0)
                Button { showsLibrary = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "list.bullet.rectangle")
                        Text("全部胶卷")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(MobileTheme.accent)
                    .frame(minHeight: 44)
                }
                .accessibilityIdentifier("film-library-open")
                .disabled(session.busy)
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(MobileFilmCategory.allCases) { item in
                            let count = MobileFilmCatalog.films(in: session.catalog, category: item).count
                            if count > 0 {
                                FilmCategoryChip(title: item.title, count: count, selected: category == item) {
                                    category = item
                                }
                                .id(item.rawValue)
                                .accessibilityIdentifier("film-category-" + item.rawValue)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .task { proxy.scrollTo(category.rawValue, anchor: .center) }
                .onChange(of: category) { _, next in
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        proxy.scrollTo(next.rawValue, anchor: .center)
                    }
                }
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 9) {
                        ForEach(films) { stock in
                            FilmStockCard(stock: stock, selected: stock.id == session.edit.filmStock, large: false) {
                                select(stock)
                            }
                            .id(stock.id)
                            .accessibilityIdentifier("film-inline-" + stock.id)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
                .task(id: category) {
                    // Category changes replace the lazy row before scrolling.
                    await Task.yield()
                    proxy.scrollTo(films.contains { $0.id == session.edit.filmStock }
                                   ? session.edit.filmStock : films.first?.id, anchor: .center)
                }
                .onChange(of: session.edit.filmStock) { _, next in
                    if let nextCategory = selected?.filmCategory { category = nextCategory }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        proxy.scrollTo(next, anchor: .center)
                    }
                }
            }
            .disabled(session.busy)
        }
        .sensoryFeedback(.selection, trigger: session.edit.filmStock)
        .sheet(isPresented: $showsLibrary) {
            MobileFilmLibrarySheet(catalog: session.catalog, selectedID: session.edit.filmStock) { stock in
                select(stock)
                showsLibrary = false
            }
            .presentationDetents([.large])
            .mobileSheetAppearance()
        }
    }

    private func select(_ stock: MobileStock) {
        guard stock.id != session.edit.filmStock else { return }
        // Keep stock and paper pairing in the same undoable Session edit.
        session.updateEdit {
            $0.filmStock = stock.id
            if let paper = stock.targetPrint { $0.printStock = paper }
            else if let paper = session.catalog.first(where: { !$0.isFilm && $0.isMonochrome == stock.isMonochrome }) {
                $0.printStock = paper.id
            }
        }
    }
}

@MainActor
private struct FilmCategoryChip: View {
    let title: String
    let count: Int
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).font(.caption.weight(selected ? .semibold : .regular))
                Text(count, format: .number).font(.system(.caption2, design: .monospaced))
                    .opacity(selected ? 0.9 : 0.6)
            }
            .foregroundStyle(selected ? MobileTheme.accent : MobileTheme.secondary)
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(selected ? MobileTheme.accent.opacity(0.11) : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? MobileTheme.accent.opacity(0.45) : MobileTheme.line))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)，\(count) 款")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

@MainActor
private struct FilmStockCard: View {
    let stock: MobileStock
    let selected: Bool
    let large: Bool
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: large ? 7 : 4) {
                HStack(spacing: 3) {
                    Text(stock.brand.uppercased())
                        .font(.system(size: large ? 10 : 9, weight: .medium))
                        .tracking(0.6).lineLimit(1)
                        .foregroundStyle(MobileTheme.secondary)
                    Spacer(minLength: 0)
                    if let push = stock.pushLabel {
                        Text(push).font(.system(size: 8, weight: .semibold, design: .monospaced))
                            .foregroundStyle(MobileTheme.accent)
                    }
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(selected ? MobileTheme.accent : .clear)
                        .accessibilityHidden(true)
                }
                Image(stock.iconAssetName)
                    .renderingMode(.original)
                    .resizable().scaledToFit()
                    .frame(height: large ? 108 : (verticalSizeClass == .compact ? 36 : 76))
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                Text(stock.displayTitle)
                    .font(large ? .subheadline.weight(.medium) : .caption.weight(.medium))
                    .foregroundStyle(MobileTheme.text)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: large ? 35 : 29, alignment: .topLeading)
            }
            .padding(large ? 13 : 10)
            .frame(width: large ? nil : (dynamicTypeSize.isAccessibilitySize ? 170 : 112))
            .frame(maxWidth: large ? .infinity : nil)
            .background(selected ? MobileTheme.accent.opacity(0.075) : MobileTheme.raised.opacity(0.65),
                        in: RoundedRectangle(cornerRadius: large ? 16 : 12))
            .overlay(RoundedRectangle(cornerRadius: large ? 16 : 12)
                .strokeBorder(selected ? MobileTheme.accent.opacity(0.85) : MobileTheme.line,
                              lineWidth: selected ? 1.3 : 1))
            .contentShape(RoundedRectangle(cornerRadius: large ? 16 : 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(stock.name)
        .accessibilityValue(selected ? "已选择" : stock.filmCategory?.title ?? "胶卷")
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

@MainActor
private struct MobileFilmLibrarySheet: View {
    let catalog: [MobileStock]
    let selectedID: String
    let onSelect: (MobileStock) -> Void
    @State private var category: MobileFilmCategory?
    @State private var query = ""
    /// The row whose guide the right pane shows. Tapping a row only moves this
    /// focus, so the library can be browsed and read without changing the photo
    /// edit or its undo history; the apply button commits the stock.
    @State private var focusedID: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init(catalog: [MobileStock], selectedID: String, onSelect: @escaping (MobileStock) -> Void) {
        self.catalog = catalog
        self.selectedID = selectedID
        self.onSelect = onSelect
        let initialID = catalog.first { $0.id == selectedID && $0.filmCategory != nil }?.id
            ?? MobileFilmCatalog.films(in: catalog).first?.id
        _focusedID = State(initialValue: initialID)
    }

    private var groups: [MobileFilmSection] {
        MobileFilmCatalog.groups(in: catalog, category: category, query: query)
    }
    private var resultCount: Int { groups.reduce(0) { $0 + $1.stocks.count } }
    private var visibleStocks: [MobileStock] { groups.flatMap { $0.stocks } }
    private var focused: MobileStock? {
        if let focusedID, let stock = visibleStocks.first(where: { $0.id == focusedID }) { return stock }
        return visibleStocks.first
    }
    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// Category and search together decide which rows exist, so one token keeps
    /// the focused film valid across both controls.
    private var filterKey: String { (category?.rawValue ?? "all") + "|" + query }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                categoryBar
                if groups.isEmpty {
                    emptyState
                } else {
                    GeometryReader { geometry in
                        let listWidth = listWidth(in: geometry.size.width)
                        HStack(spacing: 0) {
                            filmList
                                .frame(width: listWidth)
                            Rectangle().fill(MobileTheme.line).frame(width: 1)
                            filmDetail(width: geometry.size.width - listWidth - 1)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
            .background(MobileTheme.background)
            .foregroundStyle(MobileTheme.text)
            .navigationTitle("胶卷库")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索胶卷、品牌或型号")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭胶卷库", systemImage: "xmark") { dismiss() }
                        .font(.system(size: 14, weight: .medium))
                        .accessibilityIdentifier("film-library-close")
                }
            }
        }
        .tint(MobileTheme.accent)
        .onChange(of: filterKey) { _, _ in keepFocusOnVisibleFilm() }
        .sensoryFeedback(.selection, trigger: focusedID)
    }

    // MARK: - Left column: icon list

    private var filmList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(String(resultCount) + " 款胶卷")
                    .font(.system(size: 10.5))
                    .foregroundStyle(MobileTheme.secondary)
                    .accessibilityIdentifier("film-library-result-count")
                Spacer(minLength: 0)
                if isSearching {
                    Text("搜索结果")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(MobileTheme.secondary.opacity(0.75))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 9)
            .padding(.bottom, 5)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(groups) { section in
                            sectionHeader(section)
                            ForEach(section.stocks) { stock in
                                filmRow(stock).id(stock.id)
                            }
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.bottom, 16)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier("film-library-list")
                .task { scroll(proxy, to: focusedID) }
                .onChange(of: focusedID) { _, next in scroll(proxy, to: next) }
            }
        }
    }

    private func sectionHeader(_ section: MobileFilmSection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(section.category.title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(MobileTheme.secondary)
            Text(String(section.stocks.count))
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(MobileTheme.secondary.opacity(0.7))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 5)
        .padding(.top, 9)
        .padding(.bottom, 3)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func filmRow(_ stock: MobileStock) -> some View {
        let isFocused = stock.id == focused?.id
        let isApplied = stock.id == selectedID
        let iconSide = verticalSizeClass == .compact ? 24.0 : 29.0
        return Button {
            focusedID = stock.id
        } label: {
            HStack(spacing: 8) {
                Image(stock.iconAssetName)
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .frame(width: iconSide, height: iconSide)
                    // Black-and-white canisters are nearly black; a faint
                    // raised tile keeps every icon legible on the dark list.
                    .padding(3)
                    .background(RoundedRectangle(cornerRadius: 8)
                        .fill(MobileTheme.raised.opacity(0.45)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 3) {
                        Text(stock.brand.uppercased())
                            .font(.system(size: 7.5, weight: .medium))
                            .tracking(0.45)
                            .foregroundStyle(MobileTheme.secondary)
                            .lineLimit(1)
                        if let push = stock.pushLabel {
                            Text(push)
                                .font(.system(size: 7, weight: .semibold, design: .monospaced))
                                .foregroundStyle(MobileTheme.accent)
                                .lineLimit(1)
                        }
                    }
                    Text(stock.displayTitle)
                        .font(.system(size: 12, weight: isFocused ? .semibold : .regular))
                        .foregroundStyle(MobileTheme.text)
                        .lineLimit(2)
                        .minimumScaleFactor(0.78)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if isApplied {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MobileTheme.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, verticalSizeClass == .compact ? 4 : 6)
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(isFocused ? MobileTheme.accent.opacity(0.13) : .clear,
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9)
                .strokeBorder(isFocused ? MobileTheme.accent.opacity(0.28) : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("film-library-" + stock.id)
        .accessibilityLabel(stock.name)
        .accessibilityValue(isApplied ? "当前胶卷"
                            : isFocused ? "正在查看介绍" : (stock.filmCategory?.title ?? "胶卷"))
        .accessibilityAddTraits(isFocused ? [.isSelected] : [])
    }

    private func scroll(_ proxy: ScrollViewProxy, to id: String?) {
        guard let id else { return }
        if reduceMotion {
            proxy.scrollTo(id, anchor: .center)
        } else {
            withAnimation(.easeInOut(duration: 0.18)) {
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }

    private func keepFocusOnVisibleFilm() {
        let stocks = visibleStocks
        if let focusedID, stocks.contains(where: { $0.id == focusedID }) { return }
        focusedID = stocks.first?.id
    }

    // MARK: - Right column: the selected film's guide

    private func filmDetail(width: CGFloat) -> some View {
        Group {
            if let stock = focused {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            detailEyebrow(stock)
                            detailHeader(stock, width: width)
                            Rectangle().fill(MobileTheme.line).frame(height: 1)
                            detailBody(stock)
                        }
                        .frame(maxWidth: 560, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, horizontalPadding(for: width))
                        .padding(.top, verticalSizeClass == .compact ? 10 : 16)
                        .padding(.bottom, 18)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .accessibilityIdentifier("film-library-detail-scroll")
                    actionBar(stock, width: width)
                }
            } else {
                ContentUnavailableView {
                    Label("没有找到胶卷", systemImage: "film")
                } description: {
                    Text("换个型号、品牌或分类试试。")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(MobileTheme.surface.opacity(0.55))
    }

    private func detailEyebrow(_ stock: MobileStock) -> some View {
        HStack(spacing: 6) {
            Text(stock.filmCategory?.title ?? "胶卷")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(MobileTheme.accent)
            Text(stock.filmCategory?.subtitle ?? "")
                .font(.system(size: 8, weight: .medium, design: .monospaced))
                .tracking(0.7)
                .foregroundStyle(MobileTheme.secondary)
            Spacer(minLength: 0)
            if stock.id == selectedID {
                HStack(spacing: 3) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 9))
                    Text("当前胶卷").font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(MobileTheme.accent)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func detailHeader(_ stock: MobileStock, width: CGFloat) -> some View {
        Group {
            // A phone's portrait detail column is only ~259 pt wide, so the
            // artwork sits above the name and both get the full reading width.
            // Wider panes and landscape keep the compact icon-beside-text row.
            if verticalSizeClass == .compact || width > 420 {
                HStack(alignment: .center, spacing: 13) {
                    iconTile(stock, side: verticalSizeClass == .compact ? 54 : 92)
                    VStack(alignment: .leading, spacing: 5) {
                        detailTitle(stock, size: width > 420 ? 20 : 17)
                        if let technical = stock.introduction?.technicalLine {
                            technicalCaption(technical)
                        }
                    }
                    Spacer(minLength: 0)
                }
            } else {
                VStack(spacing: 11) {
                    iconTile(stock, side: 92)
                    VStack(spacing: 6) {
                        detailTitle(stock, size: 19)
                        if let technical = stock.introduction?.technicalLine {
                            technicalCaption(technical)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 2)
            }
        }
    }

    private func iconTile(_ stock: MobileStock, side: CGFloat) -> some View {
        Image(stock.iconAssetName)
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: side, height: side)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 18).fill(MobileTheme.raised.opacity(0.55)))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(MobileTheme.line))
            .shadow(color: MobileTheme.accent.opacity(0.08), radius: 14, y: 5)
            .accessibilityHidden(true)
    }

    private func detailTitle(_ stock: MobileStock, size: CGFloat) -> some View {
        Text(stock.name)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(MobileTheme.text)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("film-library-detail-title")
    }

    private func technicalCaption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(MobileTheme.accent.opacity(0.85))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("film-library-detail-technical")
    }

    @ViewBuilder
    private func detailBody(_ stock: MobileStock) -> some View {
        if let introduction = stock.introduction {
            VStack(alignment: .leading, spacing: 12) {
                Text(introduction.paragraphs.joined(separator: "\n\n"))
                    .font(.system(size: 13.5))
                    .lineSpacing(5)
                    .foregroundStyle(MobileTheme.text.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("film-library-detail-copy")
                Text("图鉴说明：模拟效果会受曝光、冲洗与扫描方式影响，描述仅供参考。")
                    .font(.system(size: 10))
                    .foregroundStyle(MobileTheme.secondary.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text("这款胶卷的图鉴介绍还在整理中。")
                .font(.system(size: 13))
                .foregroundStyle(MobileTheme.secondary)
        }
    }

    private func actionBar(_ stock: MobileStock, width: CGFloat) -> some View {
        let isApplied = stock.id == selectedID
        return VStack(spacing: 0) {
            Rectangle().fill(MobileTheme.line).frame(height: 1)
            Button {
                onSelect(stock)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isApplied ? "checkmark" : "camera.aperture")
                        .font(.system(size: 12, weight: .semibold))
                    Text(isApplied ? "当前胶卷" : "使用这款胶卷")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(isApplied ? MobileTheme.secondary : MobileTheme.background)
                .frame(maxWidth: .infinity, minHeight: verticalSizeClass == .compact ? 38 : 44)
                .background(isApplied ? MobileTheme.raised : MobileTheme.accent,
                            in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(isApplied ? MobileTheme.line : Color.clear))
                .contentShape(RoundedRectangle(cornerRadius: 11))
            }
            .buttonStyle(.plain)
            .disabled(isApplied)
            .accessibilityIdentifier("film-library-apply")
            .accessibilityLabel(isApplied ? "当前胶卷" : "使用 " + stock.name)
            .padding(.horizontal, horizontalPadding(for: width))
            .padding(.top, 9)
            .padding(.bottom, verticalSizeClass == .compact ? 7 : 10)
        }
        .background(MobileTheme.surface)
    }

    private func horizontalPadding(for width: CGFloat) -> CGFloat {
        width > 420 ? 22 : 14
    }

    private func listWidth(in width: CGFloat) -> CGFloat {
        let minimum: CGFloat = horizontalSizeClass == .regular ? 210 : 142
        let maximum: CGFloat
        if horizontalSizeClass == .regular {
            maximum = 320
        } else {
            maximum = verticalSizeClass == .compact ? 240 : 200
        }
        let ratio: CGFloat = verticalSizeClass == .compact ? 0.34 : 0.33
        return min(max(width * ratio, minimum), maximum)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("没有找到胶卷", systemImage: "magnifyingglass")
        } description: {
            Text("换个型号、品牌或分类试试。")
        } actions: {
            Button("重置筛选") {
                query = ""
                category = nil
            }
            .foregroundStyle(MobileTheme.accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MobileTheme.background)
    }

    private var categoryBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    FilmCategoryChip(title: "全部", count: MobileFilmCatalog.films(in: catalog).count, selected: category == nil) {
                        category = nil
                    }
                    .id("all")
                    .accessibilityIdentifier("film-library-category-all")
                    ForEach(MobileFilmCategory.allCases) { item in
                        let count = MobileFilmCatalog.films(in: catalog, category: item).count
                        if count > 0 {
                            FilmCategoryChip(title: item.title, count: count, selected: category == item) { category = item }
                                .id(item.rawValue)
                                .accessibilityIdentifier("film-library-category-" + item.rawValue)
                        }
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 6)
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("film-library-categories")
            .onChange(of: category) { _, next in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    proxy.scrollTo(next?.rawValue ?? "all", anchor: .center)
                }
            }
        }
        .background(MobileTheme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(MobileTheme.line).frame(height: 1) }
    }
}
