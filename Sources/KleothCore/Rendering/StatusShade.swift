import Foundation

/// The colours of status words. System red and orange are too light for small
/// words on a light window, and red too dark on a dark card; symbols keep them.
public struct StatusShade: Sendable, Equatable {
    /// sRGB, 0…1.
    public var red, green, blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public static let failureLight = StatusShade(hex: 0x9F1D17)
    public static let failureDark = StatusShade(hex: 0xFF7A73)
    public static let pendingLight = StatusShade(hex: 0x7F3F00)
    public static let pendingDark = StatusShade(hex: 0xFF9F0A)

    private init(hex: Int) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// The WCAG 2 contrast ratio, 1…21.
    public func contrast(with other: StatusShade) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
