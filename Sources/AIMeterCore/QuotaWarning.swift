import SwiftUI

/// Shared visual and spoken cues. Compare the actual ratio before rounding
/// the displayed percentage. Notification preferences are independent.
public enum QuotaWarning {
    case urgent, attention

    public init?(ratio: Double) {
        guard ratio.isFinite, ratio >= 0, ratio < 0.35 else { return nil }
        self = ratio < 0.15 ? .urgent : .attention
    }

    public var color: Color { self == .urgent ? .red : .orange }
    public var symbol: String {
        self == .urgent ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill"
    }
    public var word: String { self == .urgent ? "残りわずか" : "注意" }
    public var shortWord: String { self == .urgent ? "わずか" : "注意" }
}
