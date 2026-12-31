import SwiftUI

extension LibraryFilter {
    var title: LocalizedStringResource {
        switch self {
        case .all: LocalizedStringResource("All Items", comment: "Vault sidebar and list title including all media")
        case .photos: LocalizedStringResource("Photos", comment: "Library filter showing still images")
        case .videos: LocalizedStringResource("Videos", comment: "Library filter showing videos")
        }
    }
}

enum LibraryOrder: Hashable {
    case newest, oldest, largest

    /// SecureFileManager lists the most recently added items first.
    func apply(to files: [SecureFile]) -> [SecureFile] {
        switch self {
        case .newest: files
        case .oldest: files.reversed()
        case .largest: files.sorted { $0.bytes > $1.bytes }
        }
    }
}

struct LibrarySidebar: View {
    let files: [SecureFile]
    @Binding var filter: LibraryFilter
    @Binding var order: LibraryOrder

    private var selection: Binding<LibraryFilter?> {
        Binding(get: { filter }, set: { if let selected = $0 { filter = selected } })
    }

    var body: some View {
        List(selection: selection) {
            Section {
                entry(.all, symbol: "square.grid.2x2", count: files.count)
                entry(.photos, symbol: "photo", count: files.count { $0.fileType == .image })
                entry(.videos, symbol: "video", count: files.count { $0.fileType == .video })
            }
            Section {
                LibraryOrderPicker(order: $order)
                    .pickerStyle(.inline)
            }
        }
        .listStyle(.sidebar)
    }

    private func entry(_ category: LibraryFilter, symbol: String, count: Int) -> some View {
        Label { Text(category.title) } icon: { Image(systemName: symbol) }
            .frame(minHeight: 44)
            .badge(count)
            .tag(category)
    }
}

struct LibraryOrderPicker: View {
    @Binding var order: LibraryOrder

    var body: some View {
        Picker(selection: $order) {
            Text("Newest First", comment: "Sort vault items from most to least recently added").tag(LibraryOrder.newest)
            Text("Oldest First", comment: "Sort vault items from least to most recently added").tag(LibraryOrder.oldest)
            Text("Largest First", comment: "Sort encrypted vault items by decreasing file size").tag(LibraryOrder.largest)
        } label: {
            Text("Sort by", comment: "Vault library sort menu")
        }
    }
}
