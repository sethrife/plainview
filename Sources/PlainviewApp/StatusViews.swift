import PlainviewKit
import SwiftUI

@MainActor @Observable
final class WindowStatus {
    /// Nil for large files, where counting lines would be slow.
    var position: (line: Int, column: Int)?
    /// The selected line in the record list, which has no column.
    var line: Int?
    /// The line Go to Line is waiting for the record list's scan to reach, shown instead of `line` until it is selected.
    var goingToLine: Int?
    /// Every problem found, when more were found than are kept in `diagnostics`.
    var totalProblems: Int?
    var isLarge = false
    /// Whether the type menu shows. The simplified view shows it when the file could open as a record list.
    var canChooseType = true
    /// Whether the type menu offers only the types that make a record list, besides Plain Text: the others
    /// would do nothing in the simplified view.
    var onlyListTypes = false
    /// The types in the type menu, after Plain Text.
    var typeChoices: [BundleInfo] {
        BundleRegistry.builtIn.bundles.filter { !onlyListTypes || $0.canUseRecordList }.map(\.info)
    }
    var encoding = ""
    var lineEnding = ""
    var problem: Document.Problem?
    var canConvertToUTF8 = false
    var typeID = Document.plainTextID
    /// How fields are separated, for a type with a separator. Nil hides the separator menu.
    var separator: Character?

    /// The separators offered in menus, before Other.
    static let separatorChoices: [Character] = [",", ";", "\t", "|"]

    /// Whether `choice` is the separator in use, for its checkmark in menus. Nil stands for Other, chosen when the
    /// separator isn't one of `separatorChoices`.
    func isChosen(_ choice: Character?) -> Bool {
        guard let separator else { return false }
        guard let choice else { return !Self.separatorChoices.contains(separator) }
        return choice == separator
    }

    /// A separator's name, such as Comma, or the character in quotes.
    static func name(of separator: Character) -> String {
        switch separator {
        case ",": "Comma"
        case ";": "Semicolon"
        case "\t": "Tab"
        case "|": "Pipe"
        default: "“\(separator)”"
        }
    }
    /// Nil when the type has no validator or the text has not been checked yet.
    var diagnostics: [Diagnostic]?
    /// Whether the record list is still checking its lines. `diagnostics` then holds the problems found so far.
    var isChecking = false
    /// The name of the work under way on every line, such as Format.
    var workAction: String?
    /// How far it has got, from 0 to 1, once known.
    var workProgress: Double?
    /// The work under way, with how far it has got ("Format… 42%"). Shown in place of `validity`.
    var work: String? {
        workAction.map { "\($0)…" + (workProgress.map { " \(Int($0 * 100))%" } ?? "") }
    }
    /// How far the work has got, for VoiceOver ("42 percent").
    var workAccessibilityValue: String? { workProgress.map { "\(Int($0 * 100)) percent" } }
    /// The stop button's and menu item's name: "Stop Format", or "Stop" with no work.
    var stopTitle: String { "Stop" + (workAction.map { " \($0)" } ?? "") }

    var validity: String? {
        guard diagnostics != nil || isChecking else { return nil }
        let diagnostics = diagnostics ?? []
        guard let first = diagnostics.first(where: { $0.severity == .error }) ?? diagnostics.first else {
            return isChecking ? "Checking…" : "Valid"
        }
        let count = totalProblems ?? diagnostics.count
        if isChecking { return "\(count) problem\(count == 1 ? "" : "s") so far. \(first.message)" }
        return count == 1 ? first.message : "\(count) problems. \(first.message)"
    }
}

struct StatusBar: View {
    let status: WindowStatus
    let chooseType: (String) -> Void
    let showFirstProblem: () -> Void
    let stopWork: () -> Void
    let chooseSeparator: (Character?) -> Void

    var body: some View {
        HStack(spacing: 14) {
            if let work = status.work {
                HStack(spacing: 6) {
                    Group {
                        if let progress = status.workProgress {
                            ProgressView(value: progress).progressViewStyle(.circular)
                        } else {
                            ProgressView()
                        }
                    }
                    .controlSize(.small)
                    .accessibilityLabel(status.workAction ?? "")
                    .accessibilityValue(status.workAccessibilityValue ?? "")
                    Text(work).lineLimit(1)
                    Button(action: stopWork) { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .help(status.stopTitle)
                        .accessibilityLabel(status.stopTitle)
                }
            } else if let validity = status.validity {
                let noProblems = status.diagnostics?.isEmpty != false
                let isValid = noProblems && !status.isChecking
                let hasError = status.diagnostics?.contains { $0.severity == .error } == true
                let symbol = noProblems ? (isValid ? "checkmark.circle" : "clock")
                    : hasError ? "xmark.octagon.fill" : "exclamationmark.triangle.fill"
                Button(action: showFirstProblem) {
                    Label(validity, systemImage: symbol)
                        .foregroundStyle(noProblems ? AnyShapeStyle(.secondary) : hasError ? AnyShapeStyle(.red) : AnyShapeStyle(.orange))
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .disabled(noProblems)
                .help(isValid ? "No problems found" : noProblems ? "Checking every line for problems" : "Go to the first problem")
            }
            if let position = status.position { Text("Line \(position.line), Column \(position.column)") }
            if let goingToLine = status.goingToLine {
                Text("Going to line \(goingToLine)…")
            } else if status.position == nil, let line = status.line {
                Text("Line \(line)")
            }
            if status.isLarge {
                Text("Large file: simplified view")
                    .help("Files over 5 MB open without line numbers or language features, so typing stays fast.")
            }
            Spacer()
            if !status.canChooseType {
                Text("Plain Text")
            } else {
                Picker("File type", selection: Binding(get: { status.typeID }, set: chooseType)) {
                    Text("Plain Text").tag(Document.plainTextID)
                    ForEach(status.typeChoices) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .buttonStyle(.borderless)
                .controlSize(.small)
                .fixedSize()
            }
            if let separator = status.separator {
                Menu(WindowStatus.name(of: separator)) {
                    // Toggles, for the checkmark on the separator in use. Choosing it again changes nothing.
                    ForEach(WindowStatus.separatorChoices, id: \.self) { choice in
                        Toggle(WindowStatus.name(of: choice), isOn: Binding(
                            get: { status.isChosen(choice) }, set: { _ in chooseSeparator(choice) }))
                    }
                    Divider()
                    Toggle("Other…", isOn: Binding(get: { status.isChosen(nil) }, set: { _ in chooseSeparator(nil) }))
                }
                .menuStyle(.borderlessButton)
                .controlSize(.small)
                .fixedSize()
                .help("How fields are separated")
                .accessibilityLabel("Separator")
            }
            Text(status.encoding)
            Text(status.lineEnding)
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

/// Stays visible until the problem is solved.
struct ProblemBanner: View {
    let status: WindowStatus
    let document: Document

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            switch status.problem {
            case .saveFailed(let message):
                Text("Not saved. \(message)")
                Spacer()
                if status.canConvertToUTF8 { Button("Save as UTF-8") { document.convertToUTF8() } }
                Button("Try Again") { document.retrySave() }
            case .changedOnDisk:
                Text("Another program changed this file.")
                Spacer()
                Button("Use Their Version") { document.useDiskVersion() }
                Button("Keep Mine") { document.keepMine() }
            case .notice(let message):
                Text(message)
                Spacer()
                Button("OK") { document.dismissNotice() }
            case nil:
                EmptyView()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.yellow.opacity(0.15))
        .overlay(alignment: .bottom) { Divider() }
    }
}
