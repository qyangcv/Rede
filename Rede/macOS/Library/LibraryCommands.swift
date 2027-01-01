import SwiftUI

struct LibraryMenuContext {
    let columnVisibility: Binding<NavigationSplitViewVisibility>
    let beginImport: () -> Void
    let createCategory: () -> Void
    let open: (() -> Void)?
    let showInfo: (() -> Void)?
    let editInfo: (() -> Void)?
    let editEpub: (() -> Void)?
    let favorite: Favorite?
    let export: (() -> Void)?
    let exportAnnotations: (() -> Void)?
    let delete: (() -> Void)?
    let category: Category?

    struct Favorite {
        let isFavorite: Bool
        let toggle: () -> Void
    }

    struct Category {
        let categories: [BookCategory]
        let selection: BookCategories.Selection
        let assign: (BookCategory?) -> Void
        let create: () -> Void
    }
}

extension FocusedValues {
    @Entry var libraryMenuContext: LibraryMenuContext?
}

private struct LibraryCategoryMenu: View {
    let context: LibraryMenuContext.Category?

    var body: some View {
        Menu("设置分类", systemImage: "folder") {
            if let context, !context.categories.isEmpty {
                ForEach(context.categories, id: \.id) { category in
                    Toggle(category.name, isOn: Binding(
                        get: { context.selection.commonID == category.id },
                        set: { context.assign($0 ? category : nil) }
                    ))
                }
                Divider()
            }

            Button("从分类中移除") { context?.assign(nil) }
                .disabled(context?.selection.canRemove != true)
            Button("新建分类") { context?.create() }
                .disabled(context == nil)
        }
        .disabled(context == nil)
    }
}

struct LibraryBookContextMenu: View {
    let selectionCount: Int
    let context: LibraryMenuContext

    var body: some View {
        if selectionCount > 1 {
            LibraryCategoryMenu(context: context.category)
            Divider()
            Button("导出 \(selectionCount) 本", systemImage: "square.and.arrow.up") { context.export?() }
            Button("导出 \(selectionCount) 本笔记", systemImage: "highlighter") { context.exportAnnotations?() }
            Divider()
            Button("删除 \(selectionCount) 本", systemImage: "trash", role: .destructive) {
                context.delete?()
            }
        } else if let open = context.open {
            Button("打开", systemImage: "book", action: open)
            if Settings.shared.epubEditorEnabled {
                Button("在 Editor 中打开", systemImage: "chevron.left.forwardslash.chevron.right") { context.editEpub?() }
            }
            Divider()
            Button("显示简介", systemImage: "info.circle") { context.showInfo?() }
            Button("编辑信息", systemImage: "pencil") { context.editInfo?() }
            if let favorite = context.favorite {
                Button(favorite.isFavorite ? "取消收藏" : "收藏",
                       systemImage: favorite.isFavorite ? "star.slash" : "star",
                       action: favorite.toggle)
            }
            LibraryCategoryMenu(context: context.category)
            Divider()
            Button("导出", systemImage: "square.and.arrow.up") { context.export?() }
            Button("导出高亮与笔记", systemImage: "highlighter") { context.exportAnnotations?() }
            Divider()
            Button("删除", systemImage: "trash", role: .destructive) { context.delete?() }
        }
    }
}

struct LibraryMenuCommands: View {
    @FocusedValue(\.libraryMenuContext) private var context
    #if DEBUG
    @AppStorage(PdfConversionSpeed.storageKey) private var pdfSpeed = PdfConversionSpeed.throttled
    #endif

    var body: some View {
        Button("导入书籍") { context?.beginImport() }
            .disabled(context == nil)
        Button("新建分类") { context?.createCategory() }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(context == nil)
        #if DEBUG
        Menu("PDF 解析速度") {
            Picker("PDF 解析速度", selection: $pdfSpeed) {
                ForEach(PdfConversionSpeed.allCases, id: \.self) { speed in
                    Text(speed.menuTitle).tag(speed)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        #endif

        Divider()

        LibraryDisplayCommands()

        Divider()

        Button("打开书籍") { context?.open?() }
            .disabled(context?.open == nil)
        if Settings.shared.epubEditorEnabled {
            Button("在 Editor 中打开") { context?.editEpub?() }
                .disabled(context?.editEpub == nil)
        }
        Button(context?.favorite?.isFavorite == true ? "取消收藏" : "收藏") {
            context?.favorite?.toggle()
        }
        .disabled(context?.favorite == nil)
        LibraryCategoryMenu(context: context?.category)

        Divider()

        Button("显示简介") { context?.showInfo?() }
            .disabled(context?.showInfo == nil)
        Button("编辑信息") { context?.editInfo?() }
            .disabled(context?.editInfo == nil)
        Menu("导出") {
            Button("导出书籍") { context?.export?() }
                .disabled(context?.export == nil)
            Button("导出高亮与笔记") { context?.exportAnnotations?() }
                .disabled(context?.exportAnnotations == nil)
        }
        .disabled(context?.export == nil && context?.exportAnnotations == nil)

        Divider()

        Button("删除书籍", role: .destructive) { context?.delete?() }
            .disabled(context?.delete == nil)
    }
}

struct OpenLibraryCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("显示书库") {
            openWindow(id: RedeApp.libraryWindowID)
        }
        .keyboardShortcut("l", modifiers: .command)
    }
}

struct LibraryDisplayCommands: View {
    static let layoutMenuTitle = "陈列方式"

    @FocusedValue(\.libraryMenuContext) private var context
    @Bindable private var settings = Settings.shared

    private var sort: Binding<LibrarySort> {
        Binding {
            settings.librarySorting.key
        } set: { key in
            guard settings.librarySorting.key != key else { return }
            settings.librarySorting = LibrarySorting(key: key)
        }
    }

    var body: some View {
        Menu(Self.layoutMenuTitle) {
            Picker(Self.layoutMenuTitle, selection: $settings.libraryLayout) {
                Text(LibraryLayout.grid.name).tag(LibraryLayout.grid).keyboardShortcut("1")
                Text(LibraryLayout.list.name).tag(LibraryLayout.list).keyboardShortcut("2")
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .disabled(context == nil)

        Menu("卡片尺寸") {
            Picker("卡片尺寸", selection: $settings.libraryCardSize) {
                ForEach(LibraryCardSize.allCases) { size in
                    Text(size.name).tag(size)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .disabled(context == nil || settings.libraryLayout != .grid)

        Menu("排序") {
            Picker("排序依据", selection: sort) {
                ForEach(LibrarySort.allCases) { key in
                    Text(key.name).tag(key)
                }
            }
            .pickerStyle(.inline)

            Divider()

            Picker("排序顺序", selection: $settings.librarySorting.order) {
                Text("升序").tag(SortOrder.forward)
                Text("降序").tag(SortOrder.reverse)
            }
            .pickerStyle(.inline)
        }
        .disabled(context == nil)

        Button(context?.columnVisibility.wrappedValue == .detailOnly ? "显示侧边栏" : "隐藏侧边栏") {
            guard let visibility = context?.columnVisibility else { return }
            visibility.wrappedValue = visibility.wrappedValue == .detailOnly ? .all : .detailOnly
        }
        .keyboardShortcut(context == nil ? nil : KeyboardShortcut("b"))
        .disabled(context == nil)
    }
}
