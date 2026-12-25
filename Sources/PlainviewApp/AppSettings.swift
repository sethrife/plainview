import AppKit
import Observation

/// Preferences, stored in user defaults.
@MainActor @Observable
public final class AppSettings {
    public enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        public var id: Self { self }
        var title: String { rawValue.capitalized }
        var nsAppearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    public static let shared = AppSettings(defaults: .standard)

    /// Family name, or empty for the system monospaced font.
    public var fontName: String { didSet { defaults.set(fontName, forKey: "fontName") } }
    public var fontSize: Double { didSet { defaults.set(fontSize, forKey: "fontSize") } }
    public var tabWidth: Int { didSet { defaults.set(tabWidth, forKey: "tabWidth") } }
    public var wrapsLines: Bool { didSet { defaults.set(wrapsLines, forKey: "wrapsLines") } }
    public var appearance: Appearance { didSet { defaults.set(appearance.rawValue, forKey: "appearance") } }

    /// Bundles the user turned off, by id.
    public var disabledBundles: Set<String> {
        didSet { defaults.set(disabledBundles.sorted(), forKey: "disabledBundles") }
    }

    /// The size of the window last resized or closed, frame included, which new windows open at. Nil until then.
    public var windowSize: NSSize? {
        didSet {
            if let windowSize { defaults.set(NSStringFromSize(windowSize), forKey: "windowSize") }
            else { defaults.removeObject(forKey: "windowSize") }
        }
    }

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        defaults.register(defaults: ["fontSize": 13.0, "tabWidth": 4, "wrapsLines": true])
        fontName = defaults.string(forKey: "fontName") ?? ""
        fontSize = defaults.double(forKey: "fontSize")
        tabWidth = defaults.integer(forKey: "tabWidth")
        wrapsLines = defaults.bool(forKey: "wrapsLines")
        disabledBundles = Set(defaults.stringArray(forKey: "disabledBundles") ?? [])
        appearance = defaults.string(forKey: "appearance").flatMap(Appearance.init) ?? .system
        windowSize = defaults.string(forKey: "windowSize").map(NSSizeFromString).flatMap { $0.width > 0 ? $0 : nil }
    }

    public var font: NSFont {
        let system = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        guard !fontName.isEmpty else { return system }
        return NSFontManager.shared.font(withFamily: fontName, traits: [], weight: 5, size: fontSize) ?? system
    }

    func apply(to textView: NSTextView, in scrollView: NSScrollView) {
        let style = NSMutableParagraphStyle()
        style.tabStops = []
        style.defaultTabInterval = CGFloat(tabWidth) * (" " as NSString).size(withAttributes: [.font: font]).width
        textView.font = font
        textView.defaultParagraphStyle = style
        textView.typingAttributes = [.font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: style]
        if let storage = textView.textStorage, storage.length > 0 {
            storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
        }

        scrollView.hasHorizontalScroller = !wrapsLines
        textView.isHorizontallyResizable = !wrapsLines
        textView.textContainer?.widthTracksTextView = wrapsLines
        textView.textContainer?.size = NSSize(
            width: wrapsLines ? scrollView.contentSize.width : CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude)
        if wrapsLines { textView.setFrameSize(NSSize(width: scrollView.contentSize.width, height: textView.frame.height)) }
    }
}
