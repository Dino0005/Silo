import SwiftUI
import AppKit

/// Detail sheet for a game: hero art, description, developer/genres/release, and the primary actions.
/// Rich metadata is fetched from the Steam store on open (cached by URLSession).
struct GameDetailView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    let game: SteamApp
    let onSettings: () -> Void
    @ViewState private var details: SteamStoreDetails?
    @ViewState private var loading = true
    @ViewState private var showRequirements = false
    @ViewState private var confirmingUninstall = false

    var body: some View {
        let lib = env.gameLibrary
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    AsyncImage(url: details?.headerImageURL ?? game.headerArtURL) { phase in
                        switch phase {
                        case .success(let image): image.resizable().aspectRatio(contentMode: .fill)
                        default:
                            // The store's image needs the network twice over — the API call for its URL,
                            // then the image itself — so offline this is all there is. The tile's cached
                            // artwork is a different crop of the same game, which beats a grey rectangle.
                            if let cached = SteamArtworkStore(dir: env.paths.artworkDir)
                                .cached(appID: game.appID),
                               let stored = NSImage(contentsOf: cached) {
                                Image(nsImage: stored).resizable().aspectRatio(contentMode: .fit)
                            } else {
                                GameArtworkPlaceholder(iconFont: .largeTitle)
                                    .aspectRatio(460.0 / 215.0, contentMode: .fit)
                            }
                        }
                    }
                    .detailHeroFrame(aspect: 460.0 / 215.0)
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    actions(lib)

                    if loading && details == nil {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Loading details…").foregroundStyle(.secondary) }
                    }
                    if let d = details {
                        if !d.genres.isEmpty { chips(d.genres) }
                        if let desc = d.shortDescription, !desc.isEmpty {
                            Text(desc).font(.callout).foregroundStyle(.secondary)
                        }
                        metadata(d)
                        requirements(d)
                    }
                }
                .padding(GameDetailSheetLayout.padding)
            }
            .detailSheetScrollBar()
            .gamepadScrollsToOption()
            .gamepadSheetHints(details: true)
            .navigationTitle(game.name)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }
                        .gamepadAction("detail.close", rank: 7) { dismiss() }
                }
                ToolbarItem {
                    Button("Store") { openStore() }
                        .gamepadAction("detail.store", rank: 6, action: openStore)
                }
            }
        }
        .frame(width: GameDetailSheetLayout.width, height: GameDetailSheetLayout.height)
        .task {
            details = await env.steamStore.details(appID: game.appID)
            loading = false
        }
    }

    private func openStore() {
        if let url = game.storePageURL { NSWorkspace.shared.open(url) }
    }

    private func openLog() {
        openWindow(id: LogTarget.windowID,
                   value: LogTarget(title: "\(game.name) — Log", url: env.logURL(forAppID: game.appID)))
    }

    /// The controller reaches every button here but Uninstall: that one asks a confirmation a controller can't
    /// answer, and a stray press shouldn't land on a destructive button.
    @ViewBuilder private func actions(_ lib: GameLibraryViewModel) -> some View {
        HStack(spacing: 10) {
            Button { Task { await lib.play(game) } } label: { Label("Play", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent).disabled(!lib.canLaunch || lib.isBusy(game))
                .gamepadAction("detail.play", rank: 1) {
                    guard lib.canLaunch, !lib.isBusy(game) else { return }
                    Task { await lib.play(game) }
                }
            Button("Settings…", action: onSettings)
                .gamepadAction("detail.settings", rank: 2, action: onSettings)
            Button("Log", action: openLog)
                .gamepadAction("detail.log", rank: 3, action: openLog)
            Spacer()
            Button(role: .destructive) { confirmingUninstall = true } label: {
                Label("Uninstall", systemImage: "trash")
            }
        }
        .uninstallConfirmation(game: game, isPresented: $confirmingUninstall, library: lib)
    }

    @ViewBuilder private func chips(_ items: [String]) -> some View {
        HStack {
            ForEach(items.prefix(5), id: \.self) { genre in
                Text(genre).font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }
        }
    }

    @ViewBuilder private func metadata(_ d: SteamStoreDetails) -> some View {
        let lib = env.gameLibrary
        VStack(alignment: .leading, spacing: 4) {
            if !d.developers.isEmpty { LabeledContent("Developer", value: d.developers.joined(separator: ", ")) }
            if !d.publishers.isEmpty { LabeledContent("Publisher", value: d.publishers.joined(separator: ", ")) }
            if let date = d.releaseDate, !date.isEmpty { LabeledContent("Released", value: date) }
            // Storage: the on-disk size once installed, otherwise the store's minimum-spec requirement.
            if let installed = lib.sizeString(game) {
                LabeledContent("Disk size", value: installed)
            } else if let space = d.diskSpace {
                LabeledContent("Disk size", value: space)
            }
            if let metacritic = d.metacritic {
                LabeledContent("Metacritic", value: "\(metacritic)")
            }
        }
        .font(.callout)
    }

    /// Collapsible minimum system requirements (the full spec, incl. storage), shown only when present.
    @ViewBuilder private func requirements(_ d: SteamStoreDetails) -> some View {
        if let req = d.minimumRequirements, !req.isEmpty {
            DisclosureGroup("Minimum requirements", isExpanded: $showRequirements) {
                Text(req).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            .font(.callout)
            .gamepadAction("detail.requirements", rank: 5, isOn: $showRequirements)
        }
    }
}

extension View {
    /// The header image's box in a details sheet: the sheet's fixed width minus its padding, and a FIXED height
    /// from the image's proportions. Sized from the available width instead, the image grew and shrank with the
    /// scroll bar, which decides whether the bar is needed: a page right at the limit (Batman: Arkham Origins) made
    /// the bar appear and disappear in a loop under the pointer. The Steam header fills the box (with no bar, a
    /// sliver of its sides is cut); a cover of unknown proportions fits inside it instead.
    func detailHeroFrame(aspect: CGFloat) -> some View {
        frame(maxWidth: .infinity).frame(height: GameDetailSheetLayout.heroHeight(aspect: aspect))
    }
}

extension View {
    /// The details sheet's scroll bar, shown only when there is something to scroll to. macOS shows it as soon as the
    /// content is taller than the sheet, and a page longer only by its bottom margin (Batman: Arkham Origins) kept a bar
    /// that scrolled nothing but empty space.
    func detailSheetScrollBar() -> some View { modifier(DetailSheetScrollBar()) }
}

private struct DetailSheetScrollBar: ViewModifier {
    @ViewState private var overflow: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height - $0.containerSize.height }
                action: { _, new in overflow = new }
            // `.never`, not `.hidden`: with a mouse attached macOS keeps the bar visible despite `.hidden`.
            .scrollIndicators(GameDetailSheetLayout.showsScrollBar(overflow: overflow) ? .automatic : .never)
    }
}

/// The details sheets' fixed geometry, shared by the Steam and the non-Steam sheet.
enum GameDetailSheetLayout {
    static let width: CGFloat = 560
    static let height: CGFloat = 620
    static let padding: CGFloat = 20
    /// The content's width with no scroll bar.
    static var contentWidth: CGFloat { width - 2 * padding }
    /// What a legacy (always-shown) scroll bar takes from it, as with a mouse attached.
    static let scrollBarWidth: CGFloat = 15

    /// The header image's height for an image of `aspect` (width / height): the width left WITH a scroll bar, the
    /// narrowest the content gets, so a page that fits with the bar never needs it (based on the full width, Batman:
    /// Arkham Origins' page ended a few points too long and kept the bar). A degenerate aspect is clamped so a broken
    /// image can't make the box huge.
    static func heroHeight(aspect: CGFloat) -> CGFloat {
        ((contentWidth - scrollBarWidth) / max(aspect, 0.25)).rounded()
    }

    /// Whether the page needs a scroll bar: it is taller than the sheet by more than its bottom margin, so something
    /// other than empty space is out of sight. Stable either way: with the bar gone the content gets wider and at most
    /// shorter, with the bar shown narrower and at most taller, so the decision can't flip back and forth.
    static func showsScrollBar(overflow: CGFloat) -> Bool {
        overflow > padding
    }
}
