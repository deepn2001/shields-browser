import SwiftUI

enum ReaderTheme: String, CaseIterable, Identifiable {
    case light, sepia, dark
    var id: String { rawValue }

    var name: String { rawValue.capitalized }

    var background: Color {
        switch self {
        case .light: return .white
        case .sepia: return Color(red: 0.97, green: 0.93, blue: 0.84)
        case .dark: return Color(red: 0.11, green: 0.11, blue: 0.12)
        }
    }

    var foreground: Color {
        switch self {
        case .light: return Color(white: 0.1)
        case .sepia: return Color(red: 0.27, green: 0.20, blue: 0.12)
        case .dark: return Color(white: 0.88)
        }
    }

    var secondary: Color { foreground.opacity(0.6) }
}

/// A distraction-free view of an article (like Brave's Speedreader).
struct ReaderView: View {
    let article: ReaderArticle
    @Environment(\.dismiss) private var dismiss
    @AppStorage("reader.fontSize") private var fontSize: Double = 19
    @AppStorage("reader.theme") private var theme: ReaderTheme = .light
    @AppStorage("reader.serif") private var serif = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(article.site.uppercased())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.secondary)
                    Text(article.title)
                        .font(font(1.5, weight: .bold))
                    HStack(spacing: 6) {
                        if !article.byline.isEmpty {
                            Text(article.byline)
                            Text("\u{00B7}")
                        }
                        Text("\(article.readingMinutes) min read")
                    }
                    .font(.subheadline)
                    .foregroundStyle(theme.secondary)

                    Divider().overlay(theme.secondary)

                    ForEach(article.blocks.indices, id: \.self) { index in
                        blockView(article.blocks[index])
                    }
                }
                .foregroundStyle(theme.foreground)
                .textSelection(.enabled)
                .padding(.horizontal, 22)
                .padding(.vertical, 24)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(theme.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    appearanceMenu
                }
            }
            .toolbarBackground(theme.background, for: .navigationBar)
        }
        .environment(\.colorScheme, theme == .dark ? .dark : .light)
    }

    private var appearanceMenu: some View {
        Menu {
            Section("Text Size") {
                Button {
                    fontSize = min(fontSize + 2, 34)
                } label: {
                    Label("Larger", systemImage: "textformat.size.larger")
                }
                Button {
                    fontSize = max(fontSize - 2, 13)
                } label: {
                    Label("Smaller", systemImage: "textformat.size.smaller")
                }
            }
            Picker("Theme", selection: $theme) {
                ForEach(ReaderTheme.allCases) { theme in
                    Text(theme.name).tag(theme)
                }
            }
            Toggle("Serif Font", isOn: $serif)
        } label: {
            Image(systemName: "textformat")
        }
    }

    private func font(_ scale: Double, weight: Font.Weight = .regular) -> Font {
        .system(size: fontSize * scale, weight: weight, design: serif ? .serif : .default)
    }

    @ViewBuilder
    private func blockView(_ block: ReaderArticle.Block) -> some View {
        switch block.kind {
        case .heading:
            Text(block.text)
                .font(font(1.25, weight: .bold))
                .padding(.top, 8)
        case .paragraph:
            Text(block.text)
                .font(font(1))
                .lineSpacing(fontSize * 0.35)
        case .quote:
            Text(block.text)
                .font(font(1))
                .italic()
                .lineSpacing(fontSize * 0.3)
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.orange)
                        .frame(width: 3)
                }
        case .listItem:
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\u{2022}")
                Text(block.text)
                    .lineSpacing(fontSize * 0.3)
            }
            .font(font(1))
        case .code:
            ScrollView(.horizontal, showsIndicators: false) {
                Text(block.text)
                    .font(.system(size: fontSize * 0.8, design: .monospaced))
                    .padding(12)
            }
            .background(theme.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        case .image:
            AsyncImage(url: URL(string: block.text)) { phase in
                if let image = phase.image {
                    image
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .frame(maxWidth: .infinity)
                }
            }
        case .caption:
            Text(block.text)
                .font(.footnote)
                .foregroundStyle(theme.secondary)
        }
    }
}
