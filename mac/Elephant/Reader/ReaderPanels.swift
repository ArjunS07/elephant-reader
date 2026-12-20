import AppKit
import ElephantKit
import SwiftUI

/// A highlight's note and color, in a popover next to the passage. Changes
/// save as you make them; Delete removes the highlight.
struct HighlightEditor: View {
    @State var highlight: Highlight
    let palette: Palette
    let onChange: (Highlight) -> Void
    let onDelete: () -> Void
    let onDone: () -> Void
    @FocusState private var noteFocused: Bool

    init(highlight: Highlight, palette: Palette, onChange: @escaping (Highlight) -> Void, onDelete: @escaping () -> Void, onDone: @escaping () -> Void) {
        _highlight = State(initialValue: highlight)
        self.palette = palette
        self.onChange = onChange
        self.onDelete = onDelete
        self.onDone = onDone
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(highlight.quote)
                .font(.system(size: 12, design: .serif))
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color(nsColor: Palette.marker(highlight.color).edge)).frame(width: 2)
                }
            ColorRow(selection: $highlight.color)
            TextField("Note", text: $highlight.note, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(3...10)
                .focused($noteFocused)
                .padding(8)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Remove highlight")
                Spacer()
                Button("Done") {
                    onChange(highlight)
                    onDone()
                }
                .keyboardShortcut(.defaultAction)
            }
            .font(.callout)
        }
        .padding(14)
        .frame(width: 320)
        .onAppear { noteFocused = highlight.note.isEmpty }
        .onChange(of: highlight.color) { onChange(highlight) }
        .onDisappear { onChange(highlight) }
    }
}

/// The five highlight colors as round swatches.
struct ColorRow: View {
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Highlight.colors, id: \.self) { color in
                let marker = Palette.marker(color)
                Button { selection = color } label: {
                    Circle()
                        .fill(Color(nsColor: marker.fill))
                        .frame(width: 20, height: 20)
                        .overlay(Circle().strokeBorder(Color(nsColor: marker.edge), lineWidth: selection == color ? 2 : 0.5))
                }
                .buttonStyle(.plain)
                .help(color.capitalized)
                .accessibilityLabel(color.capitalized)
                .accessibilityAddTraits(selection == color ? .isSelected : [])
            }
        }
    }
}

/// Theme, font, size and spacing: the web app's Aa menu. Shared with the
/// web app and the phone through the server's preferences.
struct AppearancePanel: View {
    @Environment(Library.self) private var library

    var body: some View {
        let prefs = library.preferences
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                ForEach(Preferences.themes, id: \.self) { name in
                    let option = Palette.named(name, systemDark: library.systemDark)
                    let selected = prefs.theme == name
                    Button { library.setTheme(name) } label: {
                        Text(name.capitalized)
                            .font(.callout)
                            .foregroundStyle(Color(nsColor: option.fg))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color(nsColor: option.bg), in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: selected ? option.accent : option.border), lineWidth: selected ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(Preferences.fonts, id: \.self) { id in
                    let selected = prefs.fontFamily == id
                    Button { library.setFont(id) } label: {
                        Text(Typography.label(id))
                            .font(Font(Typography.reading(id, size: 14) as CTFont))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(selected ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.accentColor : .clear))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            LabeledSlider(systemImage: "textformat.size", value: prefs.fontSize, range: Preferences.fontSizeRange, step: 1,
                          label: "\(Int(prefs.fontSize)) pt") { library.setFontSize($0) }
            LabeledSlider(systemImage: "line.3.horizontal", value: prefs.lineHeight, range: Preferences.lineHeightRange, step: 0.05,
                          label: String(format: "%.2f", prefs.lineHeight)) { library.setLineHeight($0) }
            LabeledSlider(systemImage: "arrow.left.and.right", value: prefs.letterSpacing ?? 0, range: Preferences.letterSpacingRange, step: 0.01,
                          label: String(format: "%+.2f", prefs.letterSpacing ?? 0)) { library.setLetterSpacing($0) }
            Picker("Column", selection: Binding(get: { prefs.columnWidth }, set: { library.setColumnWidth($0) })) {
                ForEach(Preferences.columnWidths, id: \.self) { Text($0.capitalized).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }
}

/// A slider that previews while dragging and saves when you let go.
private struct LabeledSlider: View {
    let systemImage: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let label: String
    let commit: (Double) -> Void
    @State private var draft: Double?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .frame(width: 18)
                .foregroundStyle(.secondary)
            Slider(value: Binding(get: { draft ?? value }, set: { draft = $0 }), in: range, step: step) { editing in
                if !editing, let draft {
                    commit(draft)
                    self.draft = nil
                }
            }
            Text(label)
                .font(Typography.mono(11))
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
    }
}

/// Every highlight and note in the article, in reading order. Click one to
/// scroll to it; right-click to change or remove it.
struct HighlightsInspector: View {
    let model: ReaderModel
    @Environment(\.undoManager) private var undo

    var body: some View {
        Group {
            if model.highlights.isEmpty {
                Image(systemName: "highlighter")
                    .font(.system(size: 28))
                    .foregroundStyle(.quaternary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .help("Select text, then ⇧⌘H")
            } else {
                List {
                    ForEach(ordered) { highlight in
                        HighlightRow(highlight: highlight, missing: model.unplaced.contains(highlight.id))
                            .contentShape(Rectangle())
                            .onTapGesture { model.reveal(highlight.id) }
                            .contextMenu {
                                Menu("Color") {
                                    ForEach(Highlight.colors, id: \.self) { color in
                                        Button(color.capitalized) { model.recolor(highlight.id, color) }
                                    }
                                }
                                Button("Copy Quote") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(highlight.quote, forType: .string)
                                }
                                Divider()
                                Button("Remove Highlight", role: .destructive) { model.delete(highlight.id, undo: undo) }
                            }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Color(nsColor: Library.shared.palette.sidebar).ignoresSafeArea())
        .toolbar {
            // Only when there is something to copy: an empty toolbar item
            // has no size, which AppKit warns about.
            if !model.highlights.isEmpty {
                ToolbarItem {
                    Button { copyAll() } label: { Label("Copy All as Markdown", systemImage: "doc.on.doc") }
                        .help("Copy as Markdown")
                }
            }
        }
    }

    /// Reading order, as far as the quotes' positions are known.
    private var ordered: [Highlight] {
        guard let text = model.detail?.item.contentMarkdown ?? model.detail?.item.plainText else { return model.highlights }
        return model.highlights.sorted { a, b in
            let pa = text.range(of: a.quote)?.lowerBound ?? text.endIndex
            let pb = text.range(of: b.quote)?.lowerBound ?? text.endIndex
            return pa < pb
        }
    }

    private func copyAll() {
        guard let detail = model.detail else { return }
        var lines = ["# \(detail.item.title)", ""]
        if let url = detail.item.originalURL { lines += ["<\(url.absoluteString)>", ""] }
        for highlight in ordered {
            lines.append("> " + highlight.quote.replacingOccurrences(of: "\n", with: "\n> "))
            if !highlight.note.isEmpty { lines += ["", highlight.note] }
            lines.append("")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }
}

private struct HighlightRow: View {
    let highlight: Highlight
    let missing: Bool

    var body: some View {
        let marker = Palette.marker(highlight.color)
        VStack(alignment: .leading, spacing: 6) {
            Text(highlight.quote)
                .font(.system(size: 12.5, design: .serif))
                .lineLimit(6)
                .padding(.leading, 9)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color(nsColor: marker.edge)).frame(width: 2.5)
                }
            if !highlight.note.isEmpty {
                Text(highlight.note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if missing {
                Image(systemName: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help("Not in the current text")
            }
        }
        .padding(.vertical, 4)
    }
}
