import SwiftUI

struct LibraryMenu: View {
    @Binding var sort: LibrarySort
    @Binding var layout: LibraryLayout
    @Binding var appearance: Appearance
    let onImport: () -> Void
    let onSelect: () -> Void
    let onSettings: () -> Void

    var body: some View {
        DropdownRow(title: "导入", systemImage: "plus", action: onImport)
        DropdownRow(title: "批量管理", systemImage: "checkmark.circle", action: onSelect)
        DropdownRow(title: "设置", systemImage: "gearshape", action: onSettings)

        DropdownDivider()
        DropdownHeading(title: "陈列方式")
        Picker("陈列方式", selection: $layout) {
            ForEach(LibraryLayout.allCases) { Text($0.name).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .dropdownContentInsets()
        .padding(.vertical, 8)

        DropdownHeading(title: "外观")
        Picker("外观", selection: $appearance) {
            ForEach(Appearance.allCases) { Text($0.name).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .dropdownContentInsets()
        .padding(.vertical, 8)

        DropdownDivider()
        DropdownHeading(title: "排序方式")
        ForEach([LibrarySort.imported, .lastRead, .author]) { item in
            DropdownRow(title: item.name, selected: sort == item) { sort = item }
        }
    }
}
