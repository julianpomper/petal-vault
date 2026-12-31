import SwiftUI

struct SecureFileRow: View {
    let file: SecureFile
    let onTap: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var symbol: String {
        switch file.fileType {
        case .image: "photo.fill"
        case .video: "video.fill"
        case .unknown: "doc.badge.questionmark"
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                if !typeSize.isAccessibilitySize {
                    let color: Color = file.fileType == .video ? .pink : .accentColor
                    Image(systemName: symbol)
                        .font(.title3)
                        .foregroundStyle(color)
                        .frame(width: 46, height: 46)
                        .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 14))
                        .accessibilityHidden(true)
                }
                // Fit the actual column width, including a resized sidebar or
                // Duo fold. The full date and byte count stay readable when stacked.
                ViewThatFits(in: .horizontal) {
                    if !typeSize.isAccessibilitySize {
                        HStack(spacing: 18) {
                            Text(file.title).font(.headline)
                            Spacer(minLength: 18)
                            added
                            size.font(.subheadline)
                                .frame(minWidth: 84, alignment: .trailing)
                        }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        let layout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                            : AnyLayout(HStackLayout(spacing: 8))
                        layout {
                            Text(file.title).font(.headline)
                            size.font(.caption)
                        }
                        added
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "lock.fill").font(.footnote).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Verifies your identity before opening.", comment: "VoiceOver hint for media row"))
    }

    private var size: some View {
        Text(Int64(file.bytes), format: .byteCount(style: .file))
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }

    private var added: some View {
        Text(file.creationDate, format: .dateTime.day().month().year().hour().minute().second())
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }
}
