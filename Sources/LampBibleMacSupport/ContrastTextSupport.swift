import Foundation

/// A contrast ratio as Lamp reports it: rounded down to a tenth, so a
/// ratio short of a target, every one of which is a tenth (4.5, 3), never
/// reads as reaching it (4.47 is 4.4, not 4.5), and one that reaches it
/// never reads as short.
public enum LampContrastText {
    /// The ratio in tenths, rounded down, for a report's numbers.
    public static func tenths(_ ratio: Double) -> Double {
        // A hair over, so a ratio written in tenths, such as 2.3, which a
        // double holds as 22.999… tenths, isn't taken down a tenth.
        (ratio * 10 + 1e-9).rounded(.down) / 10
    }

    /// The ratio in tenths, rounded down, for a message.
    public static func shortfall(_ ratio: Double) -> String {
        String(format: "%.1f", tenths(ratio))
    }
}
