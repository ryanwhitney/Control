import SwiftUI

struct LicensesView: View {
    private let blocks = LicenseBlock.load()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(blocks) { block in
                    if block.isHeading {
                        Text(block.text)
                            .font(.headline)
                            .padding(.top, 12)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Text(block.text)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarTitle("Licenses")
    }
}

/// One paragraph of Licenses.txt, which Scripts/update-licenses.sh generates.
private struct LicenseBlock: Identifiable {
    let id: Int
    let text: String
    let isHeading: Bool

    static func load() -> [LicenseBlock] {
        guard let url = Bundle.main.url(forResource: "Licenses", withExtension: "txt"),
              let contents = try? String(contentsOf: url, encoding: .utf8) else {
            return []
        }
        return contents.components(separatedBy: "\n\n").enumerated().compactMap { index, paragraph in
            let text = paragraph.trimmingCharacters(in: .newlines)
            guard !text.isEmpty else { return nil }
            if text.hasPrefix("# ") {
                return LicenseBlock(id: index, text: String(text.dropFirst(2)), isHeading: true)
            }
            return LicenseBlock(id: index, text: text, isHeading: false)
        }
    }
}

#Preview {
    NavigationStack {
        LicensesView()
    }
}
