import CSVBundle
import JSONBundle
import PlainviewKit
import YAMLBundle

extension BundleRegistry {
    /// Every bundle compiled into the app.
    public static let builtIn = BundleRegistry([JSONLanguage(), JSONLLanguage(), YAMLLanguage(), CSVLanguage.csv, CSVLanguage.tsv])
}
