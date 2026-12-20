import JSONBundle
import PlainviewKit

extension BundleRegistry {
    /// Every bundle compiled into the app.
    public static let builtIn = BundleRegistry([JSONLanguage()])
}
