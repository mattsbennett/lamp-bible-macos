#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

/// The writing's word count, and which words it counts.
///
/// Every word, or the body alone, without its headings and the footnotes
/// under it (owner, 2026-11-28). The choice is the control, as the reading
/// pace is beside it, and the reading time follows it.
struct WordCountMenu: View {
    static let countsEverythingKey = "writing.wordCount.countsEverything"

    let statistics: WritingStatistics
    @AppStorage(countsEverythingKey) private var countsEverything = true

    private func description(everything: Bool) -> String {
        statistics.counted(everything: everything).wordCountDescription
    }

    var body: some View {
        Menu {
            Picker("Count", selection: $countsEverything) {
                // Each choice shows what it would say, so the two can be
                // compared without picking one to find out.
                Text("All words — \(description(everything: true))").tag(true)
                Text("Without headings and footnotes — \(description(everything: false))").tag(false)
            }
            .pickerStyle(.inline)
            Divider()
            Text("The reading time counts the same words.")
        } label: {
            Text(description(everything: countsEverything))
                .monospacedDigit()
        }
        // As the reading time's menu: the line's own font and colour.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(countsEverything
            ? "Every word, headings and footnotes too. Click to count the body alone."
            : "The body alone, without headings and footnotes. Click to count every word.")
    }
}
