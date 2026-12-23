import Testing
import PlainviewKit

private struct Minimal: LanguageBundle {
    let info = BundleInfo(id: "x", name: "X", fileExtensions: ["x", "xx"])
    let grammar: Grammar? = nil
    let formatter: (any TextFormatter)? = nil
    let validator: (any TextValidator)? = nil
    let commands: [BundleCommand] = []
}

@Test func registryMatchesExtensionsIgnoringCase() {
    let registry = BundleRegistry([Minimal()])
    #expect(registry.bundle(forExtension: "XX")?.info.id == "x")
    #expect(registry.bundle(forExtension: "txt") == nil)
    #expect(registry.bundle(forExtension: "") == nil)
    #expect(registry.bundle(id: "x")?.info.name == "X")
}

@Test func bundlesHaveNoRecordExpanderByDefault() {
    #expect(Minimal().recordExpander == nil)
}
