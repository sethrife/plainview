import SwiftUI

@MainActor @Observable
final class WindowStatus {
    /// Nil for large files, where counting lines would be slow.
    var position: (line: Int, column: Int)?
    var isLarge = false
    var encoding = ""
    var lineEnding = ""
    var problem: Document.Problem?
    var canConvertToUTF8 = false
}

struct StatusBar: View {
    let status: WindowStatus

    var body: some View {
        HStack(spacing: 14) {
            if let position = status.position { Text("Line \(position.line), Column \(position.column)") }
            if status.isLarge {
                Text("Large file: simplified view")
                    .help("Files over 5 MB open without line numbers or language features, so typing stays fast.")
            }
            Spacer()
            Text("Plain Text")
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
