import SwiftUI

/// A release's notes, read inside Silo (Settings → General → Updates → What's New…): the update notice in the
/// Library makes it easy to update without ever opening them on GitHub. Laid out from `ReleaseNotesDocument`'s
/// blocks; each block's inline Markdown (bold, italics, code, links) is SwiftUI's own.
struct ReleaseNotesSheet: View {
    let notes: Updater.ReleaseNotes
    /// Shown when `notes` are a newer version's: installs it. Returns why it can't right now (a game is
    /// running), shown under the buttons, or nil once the update has started.
    var onUpdate: (() -> String?)?
    @Environment(\.dismiss) private var dismiss
    @Environment(AppEnvironment.self) private var env
    @ViewState private var blockedReason: String?

    var body: some View {
        let state = env.updates.updateState
        let updating = state == .downloading || state == .installing
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(ReleaseNotesDocument.blocks(notes.markdown).enumerated()), id: \.offset) { _, block in
                        blockView(block)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
                .textSelection(.enabled)
            }
            Divider()
            // Why Update Now can't go ahead: a game is running, or the download/install failed.
            if let problem = blockedReason ?? Self.failure(state) {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding([.horizontal, .top], 16)
            }
            HStack {
                if let page = notes.pageURL {
                    Link("Open on GitHub", destination: page)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(updating)   // the update ends by relaunching Silo; nothing to close into
                if let onUpdate {
                    // Stays open once pressed: the button itself shows how far the update is, then Silo relaunches.
                    Button {
                        blockedReason = onUpdate()
                    } label: {
                        updateLabel(state)
                            .monospacedDigit()
                            .frame(minWidth: 110)
                    }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(updating)
                }
            }
            .padding(16)
        }
        .frame(width: 620, height: 560)
        .interactiveDismissDisabled(updating)
    }

    /// Update Now → the percentage downloaded → Installing… (then Silo relaunches into the new version).
    @ViewBuilder private func updateLabel(_ state: UpdateCoordinator.UpdateState) -> some View {
        switch state {
        case .downloading:
            Text(verbatim: "\(Int((env.updates.downloadFraction * 100).rounded(.down)))%")
        case .installing:
            Text("Installing…")
        case .idle, .failed:
            Text("Update Now")
        }
    }

    private static func failure(_ state: UpdateCoordinator.UpdateState) -> String? {
        if case .failed(let message) = state { return message }
        return nil
    }

    @ViewBuilder private func blockView(_ block: ReleaseNotesDocument.Block) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(Self.inline(text))
                .font(level == 1 ? .title2.bold() : level == 2 ? .title3.weight(.semibold) : .headline)
                .padding(.top, level == 1 ? 0 : 8)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "•").foregroundStyle(.secondary)
                Text(Self.inline(text)).fixedSize(horizontal: false, vertical: true)
            }
        case .paragraph(let text):
            Text(Self.inline(text)).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The block's inline Markdown; the plain text when it doesn't parse.
    private static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}
