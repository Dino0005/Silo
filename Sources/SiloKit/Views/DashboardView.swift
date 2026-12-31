import SwiftUI
import AppKit

/// The Dashboard style: the library as a console home screen (after the PS5's, by way of Arcane's Spotlight).
/// One row of square tiles across the top; the selected game's Steam hero art fills the window behind it,
/// with its logo, its tags and a Play button at the foot. ←/→ move the selection, Return plays it.
///
/// Experimental — branch `stile-dashboard`. Picked as a fourth Tile Style, so the grid stays one click away.
struct DashboardView: View {
    @Environment(AppEnvironment.self) private var env
    let entries: [LibraryEntry]
    let onSettings: (LibraryEntry) -> Void
    let onDetails: (LibraryEntry) -> Void
    /// A sheet (details, settings) is open over the dashboard: the controller leaves the selection alone.
    var inputPaused = false
    /// The controller's input while a sheet is up (`inputPaused`): the library routes it to the sheet — B
    /// closes, and in a settings sheet the D-pad, A and Options drive its options (`GamepadFormCursor`).
    var onSheetInput: (DashboardGamepad.Action) -> Void = { _ in }

    /// The selected game, remembered across launches like the PS5's last-played tile.
    @AppStorage("dashboardSelection") private var selectedID = ""
    @ViewState private var uninstallTarget: SteamApp?
    @ViewState private var removeTarget: ManualGame?
    @FocusState private var focused: Bool
    @ViewState private var gamepad = DashboardGamepad()
    /// The settings sheets' cursor: told which controller is connected, for its highlight and hints.
    @Environment(GamepadFormCursor.self) private var formCursor: GamepadFormCursor?
    /// The dashboard's width, so the selected tile can tell whether its title still fits on its right.
    @ViewState private var dashboardWidth: CGFloat = 0

    /// Steam's portrait covers are 2:3, so a tile is that shape and the whole cover shows.
    private static let tileWidth: CGFloat = 100
    private static let selectedWidth: CGFloat = 132
    private static let coverAspect: CGFloat = 2.0 / 3.0
    /// The bottom-left column — logo, tags, buttons — and the gap before the description beside it.
    private static let controlsWidth: CGFloat = 460
    private static let descriptionGap: CGFloat = 56
    /// The foot's left and right margin.
    private static let sideMargin: CGFloat = 48

    var body: some View {
        let selected = entries.first { $0.id == selectedID } ?? entries.first
        VStack(alignment: .leading, spacing: 0) {
            tileRow(selected: selected)
            Spacer(minLength: 0)
            if let selected { infoPanel(selected) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(.named(DashboardTile.space))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { dashboardWidth = $0 }
        // A background, not a ZStack sibling: a 1920×620 hero filling the height is far wider than the window,
        // and as a sibling it sized the whole stack — the row started off-screen and the Play panel fell below it.
        .background { backdrop(selected) }
        .environment(\.colorScheme, .dark)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        // The handler is handed over again whenever what it reads changes: a closure keeps the `entries` and
        // `inputPaused` of the view value it was made from.
        .onChange(of: entries.map(\.id), initial: true) { _, _ in gamepad.start(handleGamepad) }
        .onChange(of: inputPaused) { _, _ in gamepad.start(handleGamepad) }
        .onDisappear { gamepad.stop(); formCursor?.glyphs = nil }
        .onChange(of: gamepad.glyphs, initial: true) { _, glyphs in formCursor?.glyphs = glyphs }
        // The controller's row at the foot: its battery from the description's left edge (the controls' column
        // plus the gap, past the side margin), the button hints at the right.
        .overlay(alignment: .bottom) {
            if let glyphs = gamepad.glyphs {
                HStack(alignment: .firstTextBaseline) {
                    if let battery = gamepad.battery {
                        DashboardBatteryIndicator(battery: battery)
                    }
                    Spacer(minLength: 24)
                    DashboardGamepadHints(glyphs: glyphs)
                }
                .padding(.leading, Self.sideMargin + Self.controlsWidth + Self.descriptionGap)
                .padding(.trailing, 32)
                .padding(.bottom, 20)
                .allowsHitTesting(false)
            }
        }
        .onKeyPress(.leftArrow) { move(by: -1, from: selected); return .handled }
        .onKeyPress(.rightArrow) { move(by: 1, from: selected); return .handled }
        .onKeyPress(.return) {
            if let selected { play(selected) }
            return .handled
        }
        // `presenting:` so the closures get the game: SwiftUI clears the target before a button's action runs.
        .confirmationDialog("Uninstall \(uninstallTarget?.name ?? "")?",
                            isPresented: Binding(get: { uninstallTarget != nil },
                                                 set: { if !$0 { uninstallTarget = nil } }),
                            titleVisibility: .visible, presenting: uninstallTarget) { game in
            Button("Uninstall", role: .destructive) { Task { await env.gameLibrary.uninstall(game) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            UninstallMessage(viaMacSteam: env.gameLibrary.usesMacSteam)
        }
        .confirmationDialog("Remove \(removeTarget?.name ?? "")?",
                            isPresented: Binding(get: { removeTarget != nil },
                                                 set: { if !$0 { removeTarget = nil } }),
                            titleVisibility: .visible, presenting: removeTarget) { game in
            Button("Remove", role: .destructive) { Task { await env.gameLibrary.removeManual(game) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Removes it from your library. The installed files on disk are left untouched.")
        }
    }

    // MARK: Backdrop

    /// The hero, cross-faded as the selection moves, darkened toward the foot and the left where the text sits.
    @ViewBuilder private func backdrop(_ entry: LibraryEntry?) -> some View {
        ZStack {
            Color.black
            if let entry {
                // Drawn inside a box the size of the window, so it's cropped to it rather than sizing it.
                Color.clear
                    .overlay { DashboardHero(entry: entry) }
                    .clipped()
                    .id(entry.id)
                    .transition(.opacity)
            }
            LinearGradient(colors: [.black.opacity(0.55), .clear, .black.opacity(0.85)],
                           startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [.black.opacity(0.6), .clear],
                           startPoint: .leading, endPoint: .center)
        }
        .animation(.easeInOut(duration: 0.35), value: entry?.id)
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    // MARK: Tile row

    private func tileRow(selected: LibraryEntry?) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(entries) { entry in
                        let isSelected = entry.id == selected?.id
                        DashboardTile(entry: entry, isSelected: isSelected,
                                      width: isSelected ? Self.selectedWidth : Self.tileWidth,
                                      aspect: Self.coverAspect, dashboardWidth: dashboardWidth)
                            .id(entry.id)
                            .onTapGesture(count: 2) { onDetails(entry) }
                            .onTapGesture { select(entry) }
                            .contextMenu { menuItems(entry) }
                    }
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 18)
                .animation(.spring(duration: 0.28), value: selected?.id)
            }
            .frame(height: Self.selectedWidth / Self.coverAspect + 36)
            // Drawing past the row's bounds: Liquid Glass casts its own soft halo in an active window, and the
            // row's clip cut it into a dark rectangle on the backdrop (gone when the window was inactive, where
            // glass goes flat — that's how it was told apart from the tile's shadow).
            .scrollClipDisabled()
            .onChange(of: selectedID) { _, id in
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
            }
            // Bring a selection remembered from last time into view. The library fills in after the dashboard
            // appears (measured: 0 games, then 2, then all 12 some seconds later), so it's scrolled to whenever
            // the list changes, and whenever the row gets a width — not once on appear, when it isn't there yet.
            .onChange(of: entries.map(\.id)) { _, _ in scrollToSelection(proxy) }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if width > 0 { scrollToSelection(proxy) }
            }
        }
    }

    private func scrollToSelection(_ proxy: ScrollViewProxy) {
        guard entries.contains(where: { $0.id == selectedID }) else { return }
        let id = selectedID
        Task { @MainActor in proxy.scrollTo(id, anchor: .center) }
    }

    // MARK: Info panel

    @ViewBuilder private func infoPanel(_ entry: LibraryEntry) -> some View {
        let lib = env.gameLibrary
        // The description right after the controls' column (as wide as the largest logo), its foot level with
        // the Play button's. Not centred in the right half: full screen, that put it far from everything else.
        HStack(alignment: .playRowBottom, spacing: Self.descriptionGap) {
            controls(entry, lib)
                .frame(width: Self.controlsWidth, alignment: .leading)
            if let appID = entry.artAppID {
                DashboardDescription(appID: appID)
                    .id(entry.id)
                    .frame(maxWidth: 460, alignment: .leading)
                    .alignmentGuide(.playRowBottom) { $0[.bottom] }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Self.sideMargin)
        .padding(.bottom, 44)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func controls(_ entry: LibraryEntry, _ lib: GameLibraryViewModel) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardLogo(entry: entry)
                .id(entry.id)
                .frame(maxWidth: Self.controlsWidth, maxHeight: 150, alignment: .bottomLeading)
            HStack(spacing: 8) { subtitle(entry) }
            HStack(spacing: 12) {
                playButton(entry)
                Button { onDetails(entry) } label: {
                    Image(systemName: "info").frame(width: 22, height: 22)
                }
                .buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.large)
                .help("Show details")
                Button { onSettings(entry) } label: {
                    Image(systemName: "gearshape").frame(width: 22, height: 22)
                }
                .buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.large)
                .help("Edit settings")
                Menu { menuItems(entry) } label: {
                    Image(systemName: "ellipsis").frame(width: 22, height: 22)
                }
                .menuStyle(.button).buttonStyle(.bordered).buttonBorderShape(.circle)
                .controlSize(.large).menuIndicator(.hidden).fixedSize()
            }
            .alignmentGuide(.playRowBottom) { $0[.bottom] }
            if let date = lib.lastPlayed(entry) {
                Text("Last played: \(Self.relative(date))")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Never played").font(.callout).foregroundStyle(.secondary)
            }
            if let message = lib.statusMessage {
                Text(LocalizedStringKey(message)).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    /// "13 hours ago" / "13 ore fa", in the app's language; "now" / "ora" right after a launch.
    static func relative(_ date: Date, now: Date = Date()) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        // The play date is stamped a moment after the view's clock can read it; never show "in 0 seconds".
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }

    @ViewBuilder private func subtitle(_ entry: LibraryEntry) -> some View {
        let lib = env.gameLibrary
        switch entry {
        case .steam(let game):
            if let size = lib.sizeString(game) {
                Text(size).font(.callout).foregroundStyle(.secondary)
            }
            if let badges = lib.steamBadges[game.appID] {
                BackendTag(choice: badges.graphics)
                if badges.mediaFoundation { MediaFoundationTag() }
            }
        case .manual(let game):
            Text("Non-Steam game").font(.callout).foregroundStyle(.secondary)
            BackendTag(choice: game.graphics)
        }
    }

    @ViewBuilder private func playButton(_ entry: LibraryEntry) -> some View {
        let lib = env.gameLibrary
        if isBusy(entry) {
            Button {} label: {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Launching…") }
                    .frame(minWidth: 140)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.extraLarge)
            .disabled(true)
        } else {
            Button { play(entry) } label: {
                Label("Play", systemImage: "play.fill").frame(minWidth: 140)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.extraLarge)
            .disabled(!lib.canLaunch)
        }
    }

    @ViewBuilder private func menuItems(_ entry: LibraryEntry) -> some View {
        switch entry {
        case .steam(let game):
            SteamGameMenuItems(game: game, onDetails: { onDetails(entry) },
                               onSettings: { onSettings(entry) },
                               onUninstall: { uninstallTarget = game })
        case .manual(let game):
            ManualGameMenuItems(game: game, onSettings: { onSettings(entry) },
                                onRemove: { removeTarget = game })
        }
    }

    // MARK: Actions

    private func select(_ entry: LibraryEntry) {
        selectedID = entry.id
        focused = true
    }

    private func handleGamepad(_ action: DashboardGamepad.Action) {
        // With a sheet up, the input is the sheet's.
        if inputPaused {
            onSheetInput(action)
            return
        }
        guard uninstallTarget == nil, removeTarget == nil else { return }
        let selected = entries.first { $0.id == selectedID } ?? entries.first
        switch action {
        case .move(let step): move(by: step, from: selected)
        case .play: if let selected { play(selected) }
        case .details: if let selected { onDetails(selected) }
        case .settings: if let selected { onSettings(selected) }
        case .back, .vertical: break
        }
    }

    private func move(by step: Int, from current: LibraryEntry?) {
        guard !entries.isEmpty else { return }
        let index = current.flatMap { c in entries.firstIndex { $0.id == c.id } } ?? 0
        selectedID = entries[min(max(index + step, 0), entries.count - 1)].id
    }

    private func isBusy(_ entry: LibraryEntry) -> Bool {
        switch entry {
        case .steam(let game): env.gameLibrary.isBusy(game)
        case .manual(let game): env.gameLibrary.isBusy(game)
        }
    }

    private func play(_ entry: LibraryEntry) {
        let lib = env.gameLibrary
        guard lib.canLaunch, !isBusy(entry) else { return }
        switch entry {
        case .steam(let game): Task { await lib.play(game) }
        case .manual(let game): Task { await lib.playManual(game) }
        }
    }
}

// MARK: - Pieces

/// The Steam app ID whose art a dashboard entry borrows: its own, or a manual game's association.
private extension LibraryEntry {
    var artAppID: Int? {
        switch self {
        case .steam(let game): game.appID
        case .manual(let game): game.steamAppID
        }
    }
}

/// One tile of the row: the whole portrait cover (or a manual game's own art) in a rounded 2:3 card. The
/// selected one is larger, ringed in white, with its full title beside it, as on Arcane's and the PS5's.
private struct DashboardTile: View {
    @Environment(AppEnvironment.self) private var env
    let entry: LibraryEntry
    let isSelected: Bool
    let width: CGFloat
    let aspect: CGFloat
    let dashboardWidth: CGFloat
    /// The tile's right edge and the title's width, measured — to put the title on the left when it would
    /// run out of the window on the right (the last games of the row).
    @ViewState private var tileMaxX: CGFloat = 0
    @ViewState private var titleWidth: CGFloat = 0

    nonisolated static let space = "dashboard"
    private static let titleGap: CGFloat = 16
    /// The selected tile's glass rim.
    private static let rim: CGFloat = 5

    var body: some View {
        let titleOnLeft = isSelected && dashboardWidth > 0
            && tileMaxX + Self.titleGap + titleWidth > dashboardWidth - 24
        art
            .frame(width: width, height: width / aspect)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.white.opacity(isSelected ? 0 : 0.12), lineWidth: 1)
            }
            // The selection is a Liquid Glass frame around the cover rather than an opaque white ring.
            .padding(isSelected ? Self.rim : 0)
            .modifier(SelectionGlass(isOn: isSelected, cornerRadius: 14 + Self.rim))
            // No shadow on the selected tile: a wide one spilled past the row's edges, which cut it off into a
            // dark rectangle on the backdrop. The glass rim already lifts it.
            .shadow(color: .black.opacity(isSelected ? 0 : 0.25), radius: 6, y: 4)
            .opacity(isSelected ? 1 : 0.82)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).maxX } action: { tileMaxX = $0 }
            // The title beside the tile's foot, under the smaller tiles, as on Arcane: an overlay, so it takes
            // no room in the row and the next tile stays close. One line; on the left when the right is too short.
            .overlay(alignment: titleOnLeft ? .bottomTrailing : .bottomLeading) {
                if isSelected {
                    Text(entry.name)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .shadow(color: .black.opacity(0.7), radius: 6)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleWidth = $0 }
                        .offset(x: titleOnLeft ? -(width + 2 * Self.rim + Self.titleGap)
                                               : width + 2 * Self.rim + Self.titleGap)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
        .help(Text(verbatim: entry.name))
    }

    @ViewBuilder private var art: some View {
        switch entry {
        case .steam(let game):
            SteamPortraitArt(appID: game.appID) { SteamHeaderArt(game: game) }
        case .manual(let game):
            let own = ManualGameArtwork(exe: game.executablePath,
                                        cover: CoverArtStore(coversDir: env.paths.coversDir)
                                            .url(named: game.coverArtFileName))
            if let appID = game.steamAppID {
                SteamPortraitArt(appID: appID) { own }
            } else {
                own
            }
        }
    }
}

/// Liquid Glass behind the selected cover: the cover covers its middle, so only a translucent rim shows.
/// Before macOS 26, a blurred material with a light edge.
private struct SelectionGlass: ViewModifier {
    let isOn: Bool
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if !isOn {
            content
        } else if #available(macOS 26, *) {
            // White-tinted, with a light outer edge, so the selection stands out over any backdrop.
            content
                .glassEffect(.regular.tint(.white.opacity(0.4)), in: .rect(cornerRadius: cornerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.6), lineWidth: 1.5)
                }
        } else {
            content
                .background(.white.opacity(0.35), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.6), lineWidth: 1.5)
                }
        }
    }
}

/// The selected game's full-window background: its Steam hero, else its tile art blown up and blurred.
private struct DashboardHero: View {
    let entry: LibraryEntry

    var body: some View {
        if let appID = entry.artAppID {
            SteamAssetArt(appID: appID, asset: .hero, contentMode: .fit, backdrop: true) { blurred }
        } else {
            blurred
        }
    }

    @ViewBuilder private var blurred: some View {
        Group {
            switch entry {
            case .steam(let game): SteamHeaderArt(game: game)
            case .manual(let game): ManualGameArtwork(exe: game.executablePath)
            }
        }
        .blur(radius: 40)
        .overlay(Color.black.opacity(0.3))
    }
}

private extension VerticalAlignment {
    /// The foot of the Play button's row — the description's foot lines up with it.
    enum PlayRowBottom: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[.bottom] }
    }
    static let playRowBottom = VerticalAlignment(PlayRowBottom.self)
}

/// The game's short description from the Steam store (the one its Info sheet shows), fetched once per app per
/// session. Nothing while it loads or offline — the space just stays empty.
private struct DashboardDescription: View {
    @Environment(AppEnvironment.self) private var env
    let appID: Int
    @ViewState private var text: String?

    var body: some View {
        // A ZStack with a Color.clear, not a bare `if`: modifiers on a view that is empty (no text yet) never
        // run, so the `.task` that fetches the text never started and the description never appeared.
        ZStack(alignment: .bottomLeading) {
            Color.clear.frame(width: 1, height: 1)
            if let text {
                Text(text)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(6)
                    .shadow(color: .black.opacity(0.7), radius: 8)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: text)
        .task(id: appID) {
            if let known = DescriptionMemo.texts[appID] { text = known; return }
            let fetched = await env.steamStore.details(appID: appID)?.shortDescription
            guard let fetched, !fetched.isEmpty else { return }
            DescriptionMemo.texts[appID] = fetched
            text = fetched
        }
    }
}

/// Store descriptions already fetched this session, by app ID.
@MainActor enum DescriptionMemo {
    static var texts: [Int: String] = [:]
}

/// The selected game's title: Steam's transparent logo where there is one, else the name in large type.
private struct DashboardLogo: View {
    let entry: LibraryEntry

    var body: some View {
        if let appID = entry.artAppID {
            // The shadow is the logo's own (`SteamAssetArt`): dark for a light logo, a light halo for a dark one.
            SteamAssetArt(appID: appID, asset: .logo, contentMode: .fit) { title }
        } else {
            title
        }
    }

    private var title: some View {
        Text(TileStyle.displayTitle(entry.name))
            .font(.system(size: 44, weight: .bold))
            .lineLimit(2)
            .minimumScaleFactor(0.6)
            .shadow(color: .black.opacity(0.6), radius: 10)
            .frame(maxHeight: .infinity, alignment: .bottomLeading)
    }
}

/// A Steam hero or logo: the stored copy, else the bottle's Steam cache, else the CDN — asked once per session
/// per app — with `fallback` meanwhile and whenever none exists.
struct SteamAssetArt<Fallback: View>: View {
    @Environment(AppEnvironment.self) private var env
    let appID: Int
    let asset: SteamArtworkStore.Asset
    var contentMode: ContentMode = .fill
    /// Drawn as a window backdrop: the whole image fitted (nothing cropped) over a blurred copy of itself
    /// filling the rest, its edges faded into that copy so there's no seam.
    var backdrop = false
    @ViewBuilder let fallback: () -> Fallback
    @ViewState private var image: NSImage?
    /// A logo drawn mostly in dark ink (Forza Horizon 6's black "FORZA" and emblem): it gets a light halo instead
    /// of the dark shadow, or it vanishes into the Dashboard's dark foot.
    @ViewState private var darkLogo = false

    var body: some View {
        Group {
            if let image, backdrop {
                // Both layers sized by the window: the filled copy inside a Color.clear (alone it is wider than
                // the window and pushed the sharp one off-centre).
                ZStack {
                    Color.clear
                        .overlay {
                            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                                .blur(radius: 50)
                                .overlay(Color.black.opacity(0.35))
                        }
                        .clipped()
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .mask {
                            LinearGradient(stops: [.init(color: .clear, location: 0),
                                                   .init(color: .black, location: 0.12),
                                                   .init(color: .black, location: 0.88),
                                                   .init(color: .clear, location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let image, asset == .logo {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: contentMode)
                    .shadow(color: darkLogo ? .white.opacity(0.85) : .black.opacity(0.6), radius: darkLogo ? 3 : 12)
                    .shadow(color: darkLogo ? .white.opacity(0.5) : .clear, radius: darkLogo ? 14 : 0)
            } else if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: contentMode)
            } else {
                fallback()
            }
        }
        .task(id: appID) { await load() }
    }

    private func show(_ loaded: NSImage) {
        darkLogo = asset == .logo && LogoTone.isDark(loaded)
        image = loaded
    }

    private func load() async {
        image = nil
        let store = SteamArtworkStore(dir: env.paths.artworkDir)
        let appID = appID, asset = asset
        if let stored = store.cached(asset, appID: appID), let loaded = NSImage(contentsOf: stored) {
            show(loaded)
            return
        }
        let dirs = env.paths.artworkClientDirs
        // Off the main actor: the bottles can live on a slow external drive.
        let local = await Task.detached { () -> URL? in
            switch asset {
            case .hero: SteamLibraryCache.hero(appID: appID, clientDirs: dirs)
            case .logo: SteamLibraryCache.logo(appID: appID, clientDirs: dirs)
            }
        }.value
        if let local, let loaded = NSImage(contentsOf: local) {
            show(loaded)
            return
        }
        let key = "\(appID)-\(asset)"
        guard !AssetFetchMemo.tried.contains(key) else { return }
        AssetFetchMemo.tried.insert(key)
        let fetched = await Task.detached { await store.refresh(asset, appID: appID) }.value
        if let fetched, let loaded = NSImage(contentsOf: fetched) { show(loaded) }
    }
}

/// Hero/logo fetches already asked of the CDN this session (a 404 isn't retried on every selection).
@MainActor enum AssetFetchMemo {
    static var tried: Set<String> = []
}

