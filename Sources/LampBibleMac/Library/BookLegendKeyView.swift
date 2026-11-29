import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import SwiftUI

/// A block's legend drawn as a key: what each label on a table's rows or
/// cells stands for, a swatch of the label's shade beside its title.
///
/// The swatch is the ground a labelled cell is drawn on (`BookLegendShade`),
/// worked out from these same entries, so a figure's key and the tables in
/// it, given the figure's legend, agree.
struct BookLegendKeyView: View {
    let entries: [LampBookLegendEntry]

    var body: some View {
        let legend = BookTableLegend(own: entries)
        if !legend.entries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(legend.entries.enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let step = legend.step(of: entry.label) {
                            BookLegendSwatch(shade: BookLegendShade(legend: legend, step: step))
                        }
                        Text(entry.title)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // A group named Key that keeps each entry's title its own
            // element: combined, the label stood in for every title.
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Key")
        }
    }
}

/// A legend step's ground: the accent, as core's colour role gives it, at
/// the step's strength. The accent role rather than the AccentColor asset,
/// so a person's own accent in System Settings, which recolours controls,
/// does not recolour what a chart's marks mean.
struct BookLegendShade: Equatable {
    let legend: BookTableLegend
    let step: Int

    var color: Color {
        let legend = legend
        let step = step
        let accent = LampColorRole.accent.color
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.lampIsDark
            let ground = legend.ground(of: step, accent: isDark ? accent.dark : accent.light, isDark: isDark)
            return NSColor(
                srgbRed: ground.color.red,
                green: ground.color.green,
                blue: ground.color.blue,
                alpha: ground.opacity
            )
        })
    }
}

private struct BookLegendSwatch: View {
    let shade: BookLegendShade

    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(shade.color)
            // A pale step's swatch stands out from the page by its edge.
            .overlay { RoundedRectangle(cornerRadius: 3).stroke(.separator, lineWidth: 0.5) }
            .frame(width: 14, height: 14)
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
            .accessibilityHidden(true)
    }
}
