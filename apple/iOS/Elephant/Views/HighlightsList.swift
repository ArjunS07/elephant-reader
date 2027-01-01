import ElephantKit
import ElephantUI
import SwiftUI
import UIKit

/// The Read tab's Highlights: every highlighted article, the most recently
/// highlighted first, with its quotes in reading order. Rows for ReadView's
/// List, so the chips and search stay shared with the other scopes.
struct HighlightSections: View {
    let groups: [HighlightGroup]
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.palette) private var palette
    @State private var editing: Highlight?

    var body: some View {
        ForEach(groups) { group in
            Section {
                ForEach(group.highlights) { highlight in
                    QuoteRow(highlight: highlight)
                        .scrollMark(highlight.id)
                        .contentShape(Rectangle())
                        .onTapGesture { open(group, highlight) }
                        .contextMenu { menu(group, highlight) } preview: {
                            QuoteRow(highlight: highlight)
                                .padding()
                                .frame(width: 360)
                                .background(palette.raised)
                                .environment(\.palette, palette)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) { delete(highlight) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .listRowBackground(palette.bg)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                }
            } header: {
                GroupHeader(group: group)
            }
        }
        .sheet(item: $editing) { highlight in
            HighlightEditor(highlight: highlight, onSave: save, onDelete: delete)
                .presentationDetents([.medium])
        }
    }

    @ViewBuilder private func menu(_ group: HighlightGroup, _ highlight: Highlight) -> some View {
        // The colors on top, as a row of swatches.
        ControlGroup {
            ForEach(HighlightEditor.colors) { option in
                Button {
                    var next = highlight
                    next.color = option.name
                    save(next)
                } label: {
                    // Menus draw symbols in one color; a pre-colored image
                    // keeps the swatch's own.
                    Label {
                        Text(option.name.capitalized)
                    } icon: {
                        Image(uiImage: Self.dot(option.fill, selected: highlight.color == option.name))
                    }
                }
            }
        }
        .controlGroupStyle(.compactMenu)
        Button { editing = highlight } label: { Label("Edit Note", systemImage: "pencil") }
        Button { UIPasteboard.general.string = group.markdown([highlight]) } label: { Label("Copy", systemImage: "doc.on.doc") }
        ShareLink(item: group.markdown([highlight])) { Label("Share…", systemImage: "square.and.arrow.up") }
        Divider()
        Button(role: .destructive) { delete(highlight) } label: { Label("Delete", systemImage: "trash") }
    }

    static func dot(_ color: Color, selected: Bool) -> UIImage {
        let symbol = UIImage(systemName: selected ? "checkmark.circle.fill" : "circle.fill") ?? UIImage()
        return symbol.withTintColor(UIColor(color), renderingMode: .alwaysOriginal)
    }

    private func open(_ group: HighlightGroup, _ highlight: Highlight) {
        switch group.row.openTarget {
        case .reader: router.open(group.id, reveal: highlight.id)
        case .web(let url): ExternalOpener.openWeb(url)
        }
    }

    private func save(_ highlight: Highlight) {
        guard !groups.contains(where: { $0.highlights.contains(highlight) }) else { return }
        library.changes.edit(highlight, note: highlight.note, color: highlight.color)
    }

    private func delete(_ highlight: Highlight) { library.changes.remove(highlight) }
}

/// An article's title, byline and the day of its newest highlight.
private struct GroupHeader: View {
    let group: HighlightGroup
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.item.title)
                    .font(.system(.body, weight: .semibold))
                    .foregroundStyle(palette.fg)
                    .multilineTextAlignment(.leading)
                if !group.row.bylineParts.isEmpty {
                    Text(group.row.bylineParts.joined(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(palette.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(Formatting.shortDate(group.highlightedAt))
                .font(Typography.mono())
                .foregroundStyle(palette.muted)
        }
        .textCase(nil)
        .padding(.top, 10)
        .padding(.bottom, 2)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Padding rather than row insets, so the background reaches the
        // edges: a pinned header's insets show the system's white.
        .listRowInsets(EdgeInsets())
        .background(palette.bg)
        .overlay(alignment: .top) { palette.border.frame(height: 0.5) }
    }
}

/// A quote with its color down the left edge and its note under it.
struct QuoteRow: View {
    let highlight: Highlight
    @Environment(\.palette) private var palette

    var body: some View {
        let swatch = HighlightEditor.swatch(highlight.color)
        VStack(alignment: .leading, spacing: 5) {
            Text(highlight.quote)
                .font(.system(.body, design: .serif))
                .foregroundStyle(palette.fg)
                .padding(.leading, 11)
                .overlay(alignment: .leading) {
                    Rectangle().fill(swatch.edge).frame(width: 3)
                }
            if !highlight.note.isEmpty {
                Text(highlight.note)
                    .font(.footnote)
                    .foregroundStyle(palette.secondary)
                    .padding(.leading, 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The five colors as dots after the chips. Tapping one shows only that
/// color; tapping it again shows them all.
struct HighlightColorFilter: View {
    @Binding var selection: String?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(HighlightEditor.colors) { option in
                let on = selection == option.name
                Button {
                    selection = on ? nil : option.name
                } label: {
                    Circle()
                        .fill(option.fill)
                        .overlay(Circle().strokeBorder(option.edge, lineWidth: 1))
                        .frame(width: 11, height: 11)
                        .padding(3)
                        .overlay(Circle().strokeBorder(on ? option.edge : .clear, lineWidth: 1.5))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.name.capitalized)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}
