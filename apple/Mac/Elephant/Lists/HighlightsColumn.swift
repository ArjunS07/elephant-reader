import AppKit
import ElephantKit
import ElephantUI
import SwiftUI

/// The middle column for Highlights: every highlight, grouped by article,
/// the most recently highlighted first. Selecting a quote opens its article
/// beside the list at that passage. Return edits the note, ⌫ removes, ⌘C
/// copies as Markdown, j/k step through quotes.
struct HighlightsColumn: View {
    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var navigator
    @Environment(\.openWindow) private var openWindow
    @Environment(\.undoManager) private var undo

    var body: some View {
        @Bindable var navigator = navigator
        let groups = navigator.highlightGroups
        ScrollViewReader { proxy in
            List(selection: $navigator.selection) {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.highlights) { highlight in
                            HighlightListRow(highlight: highlight)
                                .scrollMark(highlight.id)
                                .tag(highlight.id)
                                .draggable(group.markdown([highlight]))
                        }
                    } header: {
                        GroupHeader(group: group)
                    }
                }
            }
            .listStyle(.inset)
            .alternatingRowBackgrounds(.disabled)
            .scrollContentBackground(.hidden)
            .background(Color(nsColor: library.palette.list).ignoresSafeArea())
            .contextMenu(forSelectionType: String.self) { ids in
                menu(navigator.allHighlights.filter { ids.contains($0.id) })
            } primaryAction: { ids in
                if ids.count == 1, let id = ids.first { navigator.noteRequest = id }
            }
            .onDeleteCommand { navigator.delete(navigator.selectedHighlights, undo: undo) }
            .onCopyCommand {
                let text = navigator.markdown(navigator.selectedHighlights)
                return text.isEmpty ? [] : [NSItemProvider(object: text as NSString)]
            }
            .onKeyPress(characters: .init(charactersIn: "jk")) { press in
                navigator.step(press.characters == "j" ? 1 : -1)
                return .handled
            }
            .onChange(of: navigator.reveal) { _, reveal in
                guard let id = reveal?.id else { return }
                DispatchQueue.main.async { withAnimation { proxy.scrollTo(id) } }
            }
        }
        .keepsPlace(in: navigator.listKey, revision: navigator.revision, ids: navigator.allHighlights.map(\.id), keeper: navigator)
        .overlay { emptyState(groups.isEmpty) }
        .toolbar { toolbar }
        .modifier(SearchModifier(enabled: true))
    }

    @ViewBuilder private func menu(_ highlights: [Highlight]) -> some View {
        if highlights.count == 1, let highlight = highlights.first {
            Button("Edit Note…") { navigator.noteRequest = highlight.id }
        }
        if !highlights.isEmpty {
            Menu("Color") {
                ForEach(Highlight.colors, id: \.self) { color in
                    Button(color.capitalized) { navigator.recolor(highlights, color) }
                }
            }
            Button("Copy as Markdown") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(navigator.markdown(highlights), forType: .string)
            }
            if highlights.count == 1, let id = highlights.first.flatMap({ navigator.group(for: $0.id)?.id }) {
                Divider()
                Button("Open in New Window") { openWindow(id: "reader", value: id) }
            }
            Divider()
            Button(highlights.count == 1 ? "Remove Highlight" : "Remove Highlights", role: .destructive) {
                navigator.delete(highlights, undo: undo)
            }
        }
    }

    @ViewBuilder private func emptyState(_ empty: Bool) -> some View {
        if empty {
            if navigator.loading {
                ProgressView()
            } else if let error = navigator.error {
                RetryView(message: error) { Task { await navigator.load() } }
            } else {
                Image(systemName: navigator.search.isEmpty ? "highlighter" : "magnifyingglass")
                    .font(.system(size: 28))
                    .foregroundStyle(.quaternary)
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem {
            Menu {
                Picker("Color", selection: Binding(get: { navigator.highlightColor }, set: { navigator.highlightColor = $0 })) {
                    Text("All Colors").tag(String?.none)
                    Divider()
                    ForEach(Highlight.colors, id: \.self) { color in
                        Text(color.capitalized).tag(String?.some(color))
                    }
                }
                .pickerStyle(.inline)
            } label: {
                if let color = navigator.highlightColor {
                    Label("Color", systemImage: "circle.fill")
                        .foregroundStyle(Color(nsColor: Palette.marker(color).edge))
                } else {
                    Label("Color", systemImage: "line.3.horizontal.decrease")
                }
            }
            .toolbarMenuMargins()
            .help("Color")
        }
    }
}

/// An article's title, byline and the day of its newest highlight.
private struct GroupHeader: View {
    let group: HighlightGroup
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text(group.item.title)
                    .font(Typography.display(14, weight: .semibold))
                    .foregroundStyle(Color(nsColor: palette.fg))
                    .lineLimit(2)
                if !group.row.bylineParts.isEmpty {
                    Text(group.row.bylineParts.joined(separator: " · "))
                        .font(.callout)
                        .foregroundStyle(Color(nsColor: palette.secondary))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(Formatting.shortDate(group.highlightedAt))
                .font(Typography.mono(10.5))
                .foregroundStyle(Color(nsColor: palette.muted))
        }
        .padding(.top, 8)
        .padding(.bottom, 2)
    }
}

/// A quote with its color down the left edge and its note under it.
private struct HighlightListRow: View {
    let highlight: Highlight
    @Environment(\.palette) private var palette

    var body: some View {
        let marker = Palette.marker(highlight.color)
        VStack(alignment: .leading, spacing: 5) {
            Text(highlight.quote)
                .font(.system(size: 13.5, design: .serif))
                .foregroundStyle(Color(nsColor: palette.fg))
                .lineSpacing(2)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color(nsColor: marker.edge)).frame(width: 2.5)
                }
            if !highlight.note.isEmpty {
                Text(highlight.note)
                    .font(.callout)
                    .foregroundStyle(Color(nsColor: palette.secondary))
                    .padding(.leading, 12)
            }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
