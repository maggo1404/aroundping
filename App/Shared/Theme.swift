import SwiftUI

/// Colours with a fixed meaning. Always pair them with a symbol or text, never colour alone.
enum Theme {
    static let accent = Color.accentColor
    /// Fill for prominent buttons: 5.6:1 against their white label in light and dark appearance.
    static let prominentFill = Color(red: 0x08 / 255, green: 0x75 / 255, blue: 0x6E / 255)
    /// Amber dark enough for white swipe icons and light rows, light enough for dark rows (over 3:1).
    static let favorite = Color(red: 0x9A / 255, green: 0x67 / 255, blue: 0)
    static let online = Color.green
    static let offline = Color.secondary
    static let warning = Color.orange
    static let danger = Color.red

    enum Spacing {
        static let tight: CGFloat = 4
        static let small: CGFloat = 8
        static let regular: CGFloat = 16
        static let wide: CGFloat = 24
    }
}
