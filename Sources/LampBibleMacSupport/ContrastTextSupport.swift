import Foundation

/// A contrast ratio written into a message that it falls short: rounded
/// down to a tenth, so a ratio short of a target never reads as reaching
/// it (4.47 is 4.4, not 4.5).
public enum LampContrastText {
    public static func shortfall(_ ratio: Double) -> String {
        // A hair over, so a ratio written in tenths, such as 2.3, which a
        // double holds as 22.999… tenths, isn't taken down a tenth.
        String(format: "%.1f", (ratio * 10 + 1e-9).rounded(.down) / 10)
    }
}
