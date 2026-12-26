import AppKit

/// Ganz leicht durchscheinender Fensterhintergrund: die normale Fensterfarbe, nur nicht ganz deckend.
/// (NSVisualEffectView taugt dafür nicht: Es macht die Fläche heller und grauer, statt etwas durchscheinen zu lassen.)
enum Backdrop {
    static let opacity: CGFloat = 0.88

    static let windowColor = translucent(.windowBackgroundColor, opacity)
    /// Die Dateiliste legt ihre Farbe schwach darüber und bleibt so ruhiger als der Rest.
    static let listColor = translucent(.controlBackgroundColor, 0.35)

    /// Folgt dem Wechsel zwischen hell und dunkel.
    private static func translucent(_ color: NSColor, _ alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            var result = color
            appearance.performAsCurrentDrawingAppearance {
                result = (color.usingColorSpace(.sRGB) ?? color).withAlphaComponent(alpha)
            }
            return result
        }
    }

    /// Bei „Transparenz reduzieren“ in den Bedienungshilfen ist das Fenster deckend.
    static func apply(to window: NSWindow,
                      reduceTransparency: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency) {
        window.isOpaque = reduceTransparency
        window.backgroundColor = reduceTransparency ? .windowBackgroundColor : windowColor
    }
}
