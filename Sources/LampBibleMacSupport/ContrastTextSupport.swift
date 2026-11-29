import Foundation

/// A contrast ratio as Lamp reports it: rounded down to a tenth, so a
/// ratio short of a target, every one of which is a tenth (4.5, 3), never
/// reads as reaching it (4.47 is 4.4, not 4.5), and one that reaches it
/// never reads as short.
public enum LampContrastText {
    /// The ratio in tenths, rounded down, for a report's numbers.
    public static func tenths(_ ratio: Double) -> Double {
        // The nearest tenth where it isn't above the ratio, which keeps a
        // ratio written in tenths, such as 2.3 (22.999… tenths in a
        // double), as itself; else the tenth below. Compared with the ratio
        // itself, so nothing short of a tenth is rounded up to it.
        let nearest = (ratio * 10).rounded() / 10
        return nearest <= ratio ? nearest : (ratio * 10).rounded(.down) / 10
    }

    /// The ratio in tenths, rounded down, for a message.
    public static func shortfall(_ ratio: Double) -> String {
        String(format: "%.1f", tenths(ratio))
    }
}
