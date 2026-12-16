import SwiftUI
import PhotosUI

/// The Saved tab, wishlist-style: folders in a two-column grid, each fronted
/// by a photo. "All saved" and "Recently viewed" are made by the app; the
/// rest are the shopper's own, with a cover they choose.
struct SavedView: View {
    @Environment(CatalogStore.self) private var catalog
    @Environment(ShopperStore.self) private var shopper
    @Environment(AppNav.self) private var nav
    @State private var editing = false
    @State private var creating = false
    @State private var renaming: SavedList?
    @State private var deleting: SavedList?
    @Environment(Router.self) private var router
    /// The card whose list is open, and the one whose photos fan out again
    /// once the list has zoomed back into it.
    @State private var opened: String?
    @State private var settling: String?
    /// The floating bar's search: only what's saved and the lists' names.
    @State private var query = ""
    /// A list's name is being typed on its card: the search bar steps aside.
    @State private var naming = false
    /// Colours picked by holding a card, by the card's ListZoom id.
    @State private var colors = ListColors.load()

    var body: some View {
        let saved = shopper.saved.compactMap(catalog.product)
        let recent = shopper.recentlyViewed.compactMap(catalog.product)
        if saved.isEmpty && recent.isEmpty && shopper.lists.isEmpty {
            empty
        } else {
            ScrollView {
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    results
                } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Saved").brandFont(.largeTitle.bold())
                        Spacer()
                        Button(editing ? "Done" : "Edit") { withAnimation { editing.toggle() } }
                            .brandFont(.subheadline.bold())
                            .accessibilityIdentifier("savedEdit")
                    }
                    // One list a row, each a card of its photos fanned on a
                    // tinted well (owner, 2026-12-14, from a screenshot of a
                    // photo-memories app: "our lists view looking like this").
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 20, alignment: .top)], spacing: 30) {
                        if !saved.isEmpty {
                            ListFanCard(name: String(localized: "All saved", comment: "Folder of every saved product"),
                                        detail: ListFanCard.count(saved.count),
                                        products: Array(saved.prefix(4)), catalog: catalog, faces: saved,
                                        zoomID: ListZoom.allSaved, settling: settling == ListZoom.allSaved,
                                        open: .saved, identifier: "savedFolderAll",
                                        color: colors[ListZoom.allSaved], onColor: { pick(ListZoom.allSaved, $0) })
                        }
                        ForEach(shopper.lists) { list in
                            let items = list.items.compactMap(catalog.product)
                            ZStack(alignment: .topTrailing) {
                                ListFanCard(name: list.name,
                                            detail: ListFanCard.detail(list, count: items.count),
                                            products: ListFanCard.front(list, items: items, catalog: catalog), catalog: catalog,
                                            localPhoto: list.cover == "photo" ? CoverPhotos.image(list.id) : nil,
                                            faces: items, zoomID: ListZoom.id(list.id), settling: settling == ListZoom.id(list.id),
                                            open: .savedFolder(list.id),
                                            rename: { shopper.renameList(list.id, to: $0) }, onNaming: { naming = $0 },
                                            color: colors[ListZoom.id(list.id)], onColor: { pick(ListZoom.id(list.id), $0) })
                                .disabled(editing)
                                if editing {
                                    Menu {
                                        Button("Rename") { renaming = list }
                                        Button("Delete", role: .destructive) { deleting = list }
                                    } label: {
                                        Image(systemName: "ellipsis.circle.fill")
                                            .brandFont(.title2).foregroundStyle(.white, Color.black.opacity(0.6))
                                            .padding(10)
                                    }
                                    .accessibilityIdentifier("savedFolderMenu")
                                }
                            }
                        }
                        if !recent.isEmpty {
                            ListFanCard(name: String(localized: "Recently viewed", comment: "Folder of recently viewed products"),
                                        detail: String(localized: "Where you've been", comment: "Subtitle of the Recently viewed folder"),
                                        products: Array(recent.prefix(4)), catalog: catalog, faces: [],
                                        zoomID: ListZoom.recent, settling: settling == ListZoom.recent,
                                        open: .recentlyViewed, identifier: "savedFolderRecent",
                                        color: colors[ListZoom.recent], onColor: { pick(ListZoom.recent, $0) })
                        }
                        Button { creating = true } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "plus").brandFont(.body)
                                Text("New list").brandFont(.subheadline.weight(.medium))
                            }
                            .foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity, minHeight: 64)
                            .background(RoundedRectangle(cornerRadius: 26, style: .continuous)
                                .strokeBorder(Theme.hairline, style: StrokeStyle(lineWidth: 1.5, dash: [6])))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("newList")
                    }
                }
                .padding(16)
                .padding(.bottom, 20)
                }
            }
            .background(Theme.canvas)
            // Which list was opened, so its card can greet it on the way back.
            .onChange(of: router.path) { _, path in
                if let first = path.first?.zoomID, first.hasPrefix("list:") { opened = first }
            }
            .onAppear {
                guard let opened else { return }
                self.opened = nil
                settling = opened
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if settling == opened { settling = nil } }
            }
            .sheet(isPresented: $creating) { NewListSheet() }
            .sheet(item: $renaming) { list in NewListSheet(renaming: list) }
            .alert("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("Delete list", role: .destructive) {
                    if let d = deleting { shopper.deleteList(d.id); pick(ListZoom.id(d.id), nil) }
                    deleting = nil
                }
                Button("Cancel", role: .cancel) { deleting = nil }
            } message: { Text("The items stay in All saved.") }
            .marracatChrome(localSearch: LocalSearch(text: $query,
                                                     prompt: String(localized: "Search saved", comment: "Search field placeholder on the Saved tab"),
                                                     identifier: "savedSearch"), hidesBar: true, hidesSearch: naming)
        }
    }

    /// A colour picked for a card, or nil to go back to the photos' own.
    private func pick(_ key: String, _ color: String?) {
        withAnimation(.easeOut(duration: 0.25)) { colors[key] = color }
        ListColors.save(colors)
    }

    /// While searching: the lists whose names match, then the saved items
    /// (in All saved or any list) whose name or brand does.
    private var results: some View {
        let found = SavedSearch.matches(query, lists: shopper.lists, saved: shopper.saved, catalog: catalog)
        return VStack(alignment: .leading, spacing: 14) {
            if found.lists.isEmpty && found.products.isEmpty {
                Text("Nothing saved matches “\(query)”.", comment: "Saved search found nothing; the argument is what the shopper typed")
                    .brandFont(.subheadline).foregroundStyle(Theme.secondary)
                    .padding(16)
                    .accessibilityIdentifier("savedSearchEmpty")
            }
            if !found.lists.isEmpty {
                Text("Lists", comment: "Saved search results heading").brandFont(.headline).padding(.horizontal, 16)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 20, alignment: .top)], spacing: 30) {
                    ForEach(found.lists) { list in
                        let items = list.items.compactMap(catalog.product)
                        ListFanCard(name: list.name, detail: ListFanCard.detail(list, count: items.count),
                                    products: ListFanCard.front(list, items: items, catalog: catalog), catalog: catalog,
                                    localPhoto: list.cover == "photo" ? CoverPhotos.image(list.id) : nil,
                                    faces: items, zoomID: ListZoom.id(list.id), open: .savedFolder(list.id),
                                    rename: { shopper.renameList(list.id, to: $0) }, onNaming: { naming = $0 },
                                    color: colors[ListZoom.id(list.id)], onColor: { pick(ListZoom.id(list.id), $0) })
                    }
                }
                .padding(.horizontal, 16)
            }
            if !found.products.isEmpty {
                Text("Items", comment: "Saved search results heading").brandFont(.headline).padding(.horizontal, 16)
                ProductGrid(products: found.products)
            }
        }
        .padding(.top, 16)
    }

    private var empty: some View {
        ScrollView {
            VStack(spacing: 14) {
                ArtIcon(name: "lists", symbol: ListsIcon.name, size: 64, tint: Theme.amber).brandFont(.system(size: 44))
                Text("Don't lose your finds").brandFont(.title3.bold()).accessibilityIdentifier("savedEmpty")
                Text("Tap “Add to List” on any item to save it here, so it's easy to come back to.")
                    .brandFont(.subheadline).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
                Button("Start shopping") { nav.tab = .home }
                    .buttonStyle(PillButtonStyle(color: Theme.gold)).frame(maxWidth: 260).padding(.top, 6)
            }
            .padding(32).frame(maxWidth: .infinity).padding(.top, 60)
        }
        .background(Theme.canvas)
        .marracatChromeHidden()
    }
}

/// The Saved tab's search (owner, 2026-10-20): only what the shopper saved.
enum SavedSearch {
    @MainActor
    static func matches(_ query: String, lists: [SavedList], saved: [String],
                        catalog: CatalogStore) -> (lists: [SavedList], products: [Product]) {
        let words = SearchWords.fold(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return ([], []) }
        func hit(_ text: String) -> Bool {
            let t = SearchWords.fold(text)
            return words.allSatisfy { t.contains($0) }
        }
        var seen = Set<String>()
        let ids = (saved + lists.flatMap(\.items)).filter { seen.insert($0).inserted }
        let products = ids.compactMap(catalog.product).filter { p in
            hit(p.title + " " + (catalog.brand(p.brand)?.name ?? ""))
        }
        return (lists.filter { hit($0.name) }, products)
    }
}

/// A list as a card (owner, 2026-12-14, from a screenshot of a photo-memories
/// app): its first photos fanned out on a well tinted by the first photo's
/// colour, the lower half under a frosted shelf with a +, and the name, date,
/// count and the brands in it centred below. No words sit on the photos.
///
/// Each part answers its own touch (owner, 2026-12-14): a photo opens that
/// product, the frosted shelf (and the rest of the card) opens the whole list,
/// the + opens search, and a list's own name is renamed where it stands.
struct ListFanCard: View {
    let name: String
    let detail: String
    let products: [Product]
    let catalog: CatalogStore
    var localPhoto: UIImage? = nil
    /// What's in the list, for one small photo per brand under the count.
    var faces: [Product] = []
    /// The list's page zooms out of this card's well and back into it.
    var zoomID: String? = nil
    /// Just back from this list: the photos gather and fan out again.
    var settling = false
    /// The list's page: where the shelf, the well and the words lead.
    var open: Route? = nil
    /// The shelf's identifier; it carries the card's name and count.
    var identifier = "savedFolder"
    /// Only the shopper's own lists can be renamed; the app's are fixed.
    var rename: ((String) -> Void)? = nil
    /// Told when the name starts and stops being typed.
    var onNaming: (Bool) -> Void = { _ in }
    /// The colour picked for this card (a ListTint.choices key), if any.
    var color: String? = nil
    /// Holding the card offers the colours (owner, 2026-12-15: "press and
    /// hold anywhere on a card ... change the color of the folder").
    var onColor: ((String?) -> Void)? = nil
    @State private var tint: Color?
    /// 1 when the photos are fanned out, 0 when they're stacked in the middle.
    @State private var spread: CGFloat = 1
    /// A finger on the shelf, the well or the words: the card sinks a little.
    @State private var pressed = false
    @State private var naming = false
    @State private var draft = ""
    @FocusState private var nameFocused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(Router.self) private var router
    @Environment(AppNav.self) private var nav

    static func count(_ n: Int) -> String {
        n == 0 ? String(localized: "Nothing saved yet") : String(localized: "\(n) saved")
    }

    static func detail(_ list: SavedList, count n: Int) -> String {
        let date = Date(timeIntervalSince1970: list.createdAt).formatted(.dateTime.month(.abbreviated).day().year())
        return "\(date) · \(Self.count(n))"
    }

    /// The chosen cover first, then the newest items.
    static func front(_ list: SavedList, items: [Product], catalog: CatalogStore) -> [Product] {
        var out: [Product] = []
        if let cover = list.cover, cover != "photo", let p = catalog.product(cover) { out.append(p) }
        for p in items.reversed() where out.count < 4 && !out.contains(where: { $0.id == p.id }) { out.append(p) }
        return out
    }

    /// The photos that get fanned: up to four products that have one.
    private var shown: [Product] {
        localPhoto != nil ? [] : Array(products.filter { $0.images.first != nil }.prefix(4))
    }
    private var urls: [String] { shown.compactMap { $0.images.first } }

    private func openList() { if let open { router.path.append(open) } }

    var body: some View {
        VStack(spacing: 4) {
            well
                .frame(height: 176)
                .modifier(OptionalZoomSource(id: zoomID))
                .padding(.bottom, 12)
            nameLine
            Button(action: openList) {
                VStack(spacing: 4) {
                    Text(detail).brandFont(.subheadline).foregroundStyle(Theme.secondary).lineLimit(1)
                    brandFaces.padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(CardPartPress(pressed: $pressed))
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
        .animation(.spring(response: 0.28, dampingFraction: 0.7), value: pressed)
        .sensoryFeedback(.impact(weight: .light), trigger: pressed) { _, now in now }
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 28, style: .continuous))
        .contextMenu { if onColor != nil && !naming { colorMenu } }
        .accessibilityElement(children: .contain)
        .onDisappear { if naming { naming = false; onNaming(false) } }
        .task(id: urls.first) { await findTint() }
        // Moving down the list (owner, 2026-12-14: "animations as the user
        // moves down the list"): a card coming on screen grows in from a
        // little smaller and fainter, and leaving, gives way the same.
        .scrollTransition(.interactive, axis: .vertical) { content, phase in
            content
                .scaleEffect(reduceMotion || phase.isIdentity ? 1 : 0.9)
                .opacity(phase.isIdentity ? 1 : 0.5)
                .offset(y: reduceMotion ? 0 : phase.value * 24)
        }
        .onChange(of: settling) { _, now in
            guard now, !reduceMotion else { return }
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { spread = 0.15 }
            withAnimation(.spring(response: 0.55, dampingFraction: 0.62).delay(0.15)) { spread = 1 }
        }
    }

    /// The name: a list of the shopper's own turns into a field on a tap and
    /// keeps what's typed when Done is pressed or the field is left; the
    /// app's own lists just open.
    @ViewBuilder private var nameLine: some View {
        if let rename, naming {
            TextField(String(localized: "List name", comment: "Placeholder while renaming a list on its card"), text: $draft)
                .brandFont(.title3.weight(.medium))
                .multilineTextAlignment(.center)
                .submitLabel(.done)
                .textInputAutocapitalization(.sentences)
                .focused($nameFocused)
                .padding(.vertical, 4)
                .padding(.horizontal, 12)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
                .padding(.horizontal, 24)
                .onSubmit { finishNaming(rename) }
                .onChange(of: nameFocused) { _, focused in if !focused { finishNaming(rename) } }
                .onAppear { DispatchQueue.main.async { nameFocused = true } }
                .accessibilityIdentifier("listCardNameField")
        } else if rename != nil {
            Button {
                draft = name
                naming = true
                onNaming(true)
            } label: {
                Text(name).brandFont(.title3.weight(.medium)).lineLimit(1)
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
            .accessibilityHint(String(localized: "Double-tap to rename", comment: "VoiceOver hint on a list's name on its card"))
            .accessibilityIdentifier("listCardName")
        } else {
            Button(action: openList) {
                Text(name).brandFont(.title3.weight(.medium)).lineLimit(1)
                    .foregroundStyle(Color.primary)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CardPartPress(pressed: $pressed))
            .accessibilityHidden(true)
        }
    }

    private func finishNaming(_ rename: (String) -> Void) {
        guard naming else { return }
        naming = false
        onNaming(false)
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty, typed != name { rename(typed) }
    }

    private var wellColor: Color {
        (ListTint.color(color) ?? tint ?? ListTint.fallback(name)).opacity(ListTint.wellOpacity(scheme))
    }

    /// The colours, each drawn as it will sit on the card; a tick on the
    /// one in use. Automatic goes back to the colour from the photos.
    @ViewBuilder private var colorMenu: some View {
        let pick = Binding<String>(get: { color ?? "" }, set: { onColor?($0.isEmpty ? nil : $0) })
        Picker(selection: pick) {
            Label {
                Text("Automatic", comment: "List card colour: taken from its photos")
            } icon: {
                Image(uiImage: ListTint.swatch(tint ?? ListTint.fallback(name), scheme: scheme))
            }
            .tag("")
            ForEach(ListTint.choices, id: \.key) { choice in
                Label {
                    Text(choice.name)
                } icon: {
                    Image(uiImage: ListTint.swatch(choice.color, scheme: scheme))
                }
                .tag(choice.key)
            }
        } label: {
            Text("Folder colour", comment: "Heading of the colours offered when a list card is held")
        }
        .pickerStyle(.inline)
        .accessibilityIdentifier("listCardColors")
    }

    private var well: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let shelfTop = h * 0.47
            ZStack(alignment: .topLeading) {
                // The well around the photos opens the list too.
                Button(action: openList) {
                    RoundedRectangle(cornerRadius: 28, style: .continuous).fill(wellColor)
                }
                .buttonStyle(CardPartPress(pressed: $pressed))
                .accessibilityHidden(true)
                fan(w, live: true)
                // The shelf: the same photos, blurred, behind frosted glass.
                Button(action: openList) {
                    ZStack {
                        fan(w, live: false)
                            .offset(y: -shelfTop)
                            .blur(radius: 18)
                            .frame(width: w, height: h - shelfTop, alignment: .topLeading)
                            .clipped()
                        Rectangle().fill(wellColor.opacity(0.55))
                        Rectangle().fill(Color.white.opacity(scheme == .dark ? 0.06 : 0.22))
                    }
                    .frame(width: w, height: h - shelfTop)
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5))
                    .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                }
                .buttonStyle(CardPartPress(pressed: $pressed))
                .accessibilityLabel("\(name), \(detail)")
                .accessibilityIdentifier(identifier)
                .offset(y: shelfTop)
                // The +: off to search for more to put in it.
                Button {
                    nav.openSearch(from: nav.tab)
                } label: {
                    Image(systemName: "plus")
                        .brandFont(.title3)
                        .foregroundStyle(Color.black)
                        .frame(width: 46, height: 46)
                        .background(Circle().fill(Color.white))
                        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                        .contentShape(Circle())
                }
                .buttonStyle(PhotoPress())
                .accessibilityLabel(String(localized: "Search for more", comment: "VoiceOver label of the + on a list's card"))
                .accessibilityIdentifier("listCardAdd")
                .padding(14)
                .frame(width: w, height: h, alignment: .bottomTrailing)
            }
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
    }

    /// Up to four photos, side by side and a little turned, like prints laid
    /// on a table. On the card itself (`live`) each opens its product; the
    /// blurred copy under the shelf is only a picture.
    private func fan(_ w: CGFloat, live: Bool) -> some View {
        let shown = self.shown
        let pw = w * 0.27, ph: CGFloat = 120
        let xs: [CGFloat] = switch max(shown.count, localPhoto == nil ? 0 : 1) {
        case 1: [0.5]
        case 2: [0.36, 0.64]
        case 3: [0.22, 0.5, 0.78]
        default: [0.18, 0.395, 0.605, 0.82]
        }
        let turns: [Double] = [-7, -2, 3, 8]
        let drops: [CGFloat] = [16, 10, 8, 14]
        return ZStack(alignment: .topLeading) {
            if let localPhoto {
                Image(uiImage: localPhoto).resizable().scaledToFill()
                    .frame(width: pw * 1.4, height: ph).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white, lineWidth: 3))
                    .position(x: w * 0.5, y: 12 + ph / 2)
                    .allowsHitTesting(false)
            }
            ForEach(Array(shown.enumerated()), id: \.offset) { i, p in
                photo(p, live: live, pw: pw, ph: ph)
                    .shadow(color: .black.opacity(0.10), radius: 4, y: 2)
                    .rotationEffect(.degrees((shown.count == 1 ? -3 : turns[i]) * Double(spread)))
                    .position(x: w * (0.5 + (xs[i] - 0.5) * spread), y: drops[i] + ph / 2)
                    // Stacked in the middle as the card comes on screen,
                    // fanned out by the time it's all in view.
                    .scrollTransition(.interactive, axis: .vertical) { photo, phase in
                        photo
                            .rotationEffect(.degrees(reduceMotion ? 0 : (shown.count == 1 ? 3 : -turns[i]) * abs(phase.value)))
                            .offset(x: reduceMotion ? 0 : (0.5 - xs[i]) * w * 0.7 * abs(phase.value))
                    }
            }
        }
        .frame(width: w, height: 176, alignment: .topLeading)
    }

    @ViewBuilder private func photo(_ p: Product, live: Bool, pw: CGFloat, ph: CGFloat) -> some View {
        let picture = RemoteImage(url: p.images.first, width: 300, contentMode: .fill)
            .frame(width: pw, height: ph)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white, lineWidth: 3))
        if live {
            Button {
                router.path.append(.product(p.id))
            } label: {
                picture
                    .modifier(ProductZoomSource(id: p.id, cornerRadius: 18))
                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(PhotoPress())
            .accessibilityLabel(p.title)
            .accessibilityIdentifier("listCardPhoto")
        } else {
            picture
        }
    }

    /// One small photo per brand in the list, three at most, then "+n".
    @ViewBuilder private var brandFaces: some View {
        let byBrand = Self.oneEach(faces)
        if !byBrand.isEmpty {
            HStack(spacing: -8) {
                ForEach(byBrand.prefix(3), id: \.id) { p in
                    RemoteImage(url: p.images.first, width: 100, contentMode: .fill)
                        .frame(width: 26, height: 26)
                        .background(Color.white)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(Theme.canvas, lineWidth: 2))
                }
                if byBrand.count > 3 {
                    Text(verbatim: "+\(byBrand.count - 3)")
                        .brandFont(.caption2.weight(.medium))
                        .foregroundStyle(Color.primary.opacity(0.7))
                        .frame(minWidth: 26, minHeight: 26)
                        .padding(.horizontal, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.08)).background(Capsule().fill(Theme.canvas)))
                        .overlay(Capsule().strokeBorder(Theme.canvas, lineWidth: 2))
                }
            }
            .accessibilityHidden(true)
        }
    }

    static func oneEach(_ products: [Product]) -> [Product] {
        var seen = Set<String>()
        return products.filter { seen.insert($0.brand).inserted }
    }

    /// The first photo's colour, made soft: its hue, a little of its
    /// saturation, bright. A photo that is all white or grey gives no tint.
    /// The most colourful of the fanned photos gives the tint; a list of
    /// white, grey and black things keeps the soft colour its name picks.
    private func findTint() async {
        let shown = Array(urls.prefix(4))
        guard !shown.isEmpty else { return }
        if let known = ListTint.known[shown.joined()] { tint = known; return }
        var best: (color: Color, saturation: CGFloat)?
        for url in shown {
            guard let u = sizedImageURL(url, width: 300) else { continue }
            var image = ImageLoader.shared.cached(u)
            if image == nil { image = await ImageLoader.shared.load(u) }
            if let image, let found = ListTint.soft(image), found.saturation > (best?.saturation ?? 0) { best = found }
        }
        guard let best else { return }
        ListTint.known[shown.joined()] = best.color
        withAnimation(.easeOut(duration: 0.25)) { tint = best.color }
    }
}

/// A part of a list card under the finger: it tells the card, which sinks
/// a little as a whole and springs back.
struct CardPartPress: ButtonStyle {
    @Binding var pressed: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, now in pressed = now }
    }
}

/// A photo or the + on a list card under the finger: just it sinks.
struct PhotoPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
            .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { _, pressed in pressed }
    }
}

/// ProductZoomSource when there's an id to zoom from.
private struct OptionalZoomSource: ViewModifier {
    let id: String?
    func body(content: Content) -> some View {
        if let id { content.modifier(ProductZoomSource(id: id, cornerRadius: 28)) } else { content }
    }
}

enum ListTint {
    @MainActor static var known: [String: Color] = [:]

    /// How strongly the colour shows on the well: softer on a black page.
    static func wellOpacity(_ scheme: ColorScheme) -> Double { scheme == .dark ? 0.42 : 0.6 }

    /// The colours a card can be given by holding it. Keys are stored, so
    /// they never change; names are what the shopper reads.
    static let choices: [(key: String, name: String, color: Color)] = [
        ("rose", String(localized: "Rose", comment: "List card colour"), Color(red: 0.96, green: 0.78, blue: 0.78)),
        ("peach", String(localized: "Peach", comment: "List card colour"), Color(red: 0.99, green: 0.85, blue: 0.72)),
        ("butter", String(localized: "Butter", comment: "List card colour"), Color(red: 0.98, green: 0.92, blue: 0.66)),
        ("sage", String(localized: "Sage", comment: "List card colour"), Color(red: 0.79, green: 0.89, blue: 0.80)),
        ("mint", String(localized: "Mint", comment: "List card colour"), Color(red: 0.74, green: 0.92, blue: 0.86)),
        ("sky", String(localized: "Sky", comment: "List card colour"), Color(red: 0.77, green: 0.88, blue: 0.97)),
        ("lavender", String(localized: "Lavender", comment: "List card colour"), Color(red: 0.80, green: 0.81, blue: 0.97)),
        ("lilac", String(localized: "Lilac", comment: "List card colour"), Color(red: 0.90, green: 0.80, blue: 0.95)),
        ("sand", String(localized: "Sand", comment: "List card colour"), Color(red: 0.90, green: 0.85, blue: 0.78)),
        ("slate", String(localized: "Slate", comment: "List card colour"), Color(red: 0.78, green: 0.82, blue: 0.86)),
    ]

    static func color(_ key: String?) -> Color? {
        guard let key else { return nil }
        return choices.first { $0.key == key }?.color
    }

    /// A round swatch the way the colour lands on the card: laid over the
    /// page at the well's strength. Drawn as a picture, not a symbol, so the
    /// menu keeps its colour instead of tinting it.
    static func swatch(_ color: Color, scheme: ColorScheme) -> UIImage {
        let side: CGFloat = 22
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { ctx in
            let rect = CGRect(x: 0.5, y: 0.5, width: side - 1, height: side - 1)
            let circle = UIBezierPath(ovalIn: rect)
            (scheme == .dark ? UIColor.black : UIColor.white).setFill()
            circle.fill()
            UIColor(color).withAlphaComponent(wellOpacity(scheme)).setFill()
            circle.fill()
            UIColor(white: scheme == .dark ? 1 : 0, alpha: 0.25).setStroke()
            circle.lineWidth = 1
            circle.stroke()
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    /// Soft colours for a list with nothing colourful in it, picked by its
    /// name so a list keeps its colour.
    static func fallback(_ name: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.96, green: 0.78, blue: 0.78),  // rose
            Color(red: 0.80, green: 0.81, blue: 0.97),  // lavender
            Color(red: 0.79, green: 0.89, blue: 0.80),  // sage
            Color(red: 0.77, green: 0.88, blue: 0.97),  // sky
            Color(red: 0.99, green: 0.85, blue: 0.72),  // peach
        ]
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palette[sum % palette.count]
    }

    static func soft(_ image: UIImage) -> (color: Color, saturation: CGFloat)? {
        guard let cg = image.cgImage else { return nil }
        // 8×8 is enough to find a photo's main colour; white and near-white
        // pixels (the studio backdrop) don't count.
        let side = 8
        var px = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &px, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            let pr = Double(px[i]) / 255, pg = Double(px[i + 1]) / 255, pb = Double(px[i + 2]) / 255
            if min(pr, pg, pb) > 0.9 { continue }
            r += pr; g += pg; b += pb; n += 1
        }
        guard n > 0 else { return nil }
        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: r / n, green: g / n, blue: b / n, alpha: 1).getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
        // Black, grey and washed-out photos don't make a colour.
        guard sat > 0.18, bri > 0.2 else { return nil }
        return (Color(hue: hue, saturation: min(max(sat, 0.3), 0.45), brightness: 0.95), sat)
    }
}

enum FolderCover {
    /// The photo that fronts a folder: its chosen product, else its newest item.
    static func imageURL(_ list: SavedList, catalog: CatalogStore) -> String? {
        if let cover = list.cover, cover != "photo", let p = catalog.product(cover) { return p.images.first }
        return list.items.lazy.compactMap { catalog.product($0)?.images.first }.first
    }
}

/// One folder: its items, and the cover to change.
struct FolderView: View {
    let listID: String
    @Environment(CatalogStore.self) private var catalog
    @Environment(ShopperStore.self) private var shopper
    @Environment(\.dismiss) private var dismiss
    @State private var choosingCover = false
    @State private var renaming = false
    @State private var confirmDelete = false

    var body: some View {
        if let list = shopper.list(listID) {
            let products = list.items.compactMap(catalog.product)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12).fill(Theme.tile)
                            if list.cover == "photo", let img = CoverPhotos.image(list.id) {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else if let url = FolderCover.imageURL(list, catalog: catalog) {
                                RemoteImage(url: url, width: 240).padding(6)
                            } else {
                                Image(systemName: ListsIcon.name).foregroundStyle(Color.black.opacity(0.35)).accessibilityHidden(true)
                            }
                        }
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(list.name).brandFont(.title2.bold()).lineLimit(2)
                            Text(products.isEmpty ? "Nothing saved yet" : "\(products.count) saved").brandFont(.subheadline).foregroundStyle(Theme.secondary)
                            Button("Change cover") { choosingCover = true }
                                .brandFont(.subheadline.bold())
                                .disabled(products.isEmpty)
                                .accessibilityIdentifier("changeCover")
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    if products.isEmpty {
                        Text("Save something to this list from any product page: “Save to a list”.")
                            .brandFont(.subheadline).foregroundStyle(Theme.secondary).padding(.horizontal, 12)
                    } else {
                        ProductGrid(products: products)
                    }
                }
                .padding(.bottom, 20)
            }
            .background(Theme.canvas)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Rename") { renaming = true }
                        Button("Change cover") { choosingCover = true }.disabled(products.isEmpty)
                        Button("Delete list", role: .destructive) { confirmDelete = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityIdentifier("folderMenu")
                }
            }
            .sheet(isPresented: $choosingCover) { CoverPickerSheet(list: list) }
            .sheet(isPresented: $renaming) { NewListSheet(renaming: list) }
            .alert("Delete “\(list.name)”?", isPresented: $confirmDelete) {
                Button("Delete list", role: .destructive) { shopper.deleteList(list.id); dismiss() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("The items stay in All saved.") }
            .marracatChrome()
        } else {
            ContentUnavailableView("This list is gone", systemImage: ListsIcon.name).marracatChrome()
        }
    }
}

/// Pick the folder's cover: any item's photo, a picture from the library
/// (kept on this device), or the newest item's photo again.
struct CoverPickerSheet: View {
    let list: SavedList
    @Environment(CatalogStore.self) private var catalog
    @Environment(ShopperStore.self) private var shopper
    @Environment(\.dismiss) private var dismiss
    @State private var picked: PhotosPickerItem?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    PhotosPicker(selection: $picked, matching: .images) {
                        Label("Choose from Photos", systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PillButtonStyle(color: Theme.gold))
                    .accessibilityIdentifier("coverFromPhotos")
                    Text("Or a photo from this list").brandFont(.subheadline.bold())
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 10)], spacing: 10) {
                        ForEach(list.items.compactMap(catalog.product)) { p in
                            Button {
                                CoverPhotos.remove(list.id)
                                shopper.setCover(p.id, for: list.id)
                                dismiss()
                            } label: {
                                ZStack(alignment: .topTrailing) {
                                    Theme.tile.overlay { RemoteImage(url: p.images.first, width: 240).padding(6) }
                                        .aspectRatio(1, contentMode: .fit)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                    if list.cover == p.id {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.white, .black).padding(6)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(p.title)
                            .accessibilityIdentifier("coverOption")
                        }
                    }
                    if list.cover != nil {
                        Button("Use the newest item's photo") {
                            CoverPhotos.remove(list.id)
                            shopper.setCover(nil, for: list.id)
                            dismiss()
                        }
                        .brandFont(.subheadline)
                    }
                }
                .padding(16)
            }
            .background(Theme.canvas)
            .barTitle("Cover photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onChange(of: picked) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data), let jpeg = Self.downsized(image).jpegData(compressionQuality: 0.85) {
                        CoverPhotos.save(jpeg, for: list.id)
                        shopper.setCover("photo", for: list.id)
                    }
                    dismiss()
                }
            }
        }
        .accessibilityIdentifier("coverPicker")
    }

    /// A cover is shown small; a full-resolution library photo is wasted disk.
    private static func downsized(_ image: UIImage, max: CGFloat = 800) -> UIImage {
        let scale = min(1, max / Swift.max(image.size.width, image.size.height))
        guard scale < 1 else { return image }
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

/// Name a new list, or rename one.
struct NewListSheet: View {
    var renaming: SavedList? = nil
    /// Called with the new list's id, for "make a list and put this in it".
    var onCreated: ((String) -> Void)? = nil
    @Environment(ShopperStore.self) private var shopper
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("e.g. Gifts, Skincare, Summer"))
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .accessibilityIdentifier("listNameField")
                } footer: { Text("Up to 40 characters.").foregroundStyle(Theme.secondary) }
            }
            .barTitle(renaming == nil ? "New list" : "Rename list")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(renaming == nil ? "Create" : "Save", action: save)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("listNameSave")
                }
            }
            .onAppear { name = renaming?.name ?? ""; focused = true }
        }
    }

    private func save() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if let renaming { shopper.renameList(renaming.id, to: name) }
        else if let id = shopper.createList(named: name) { onCreated?(id) }
        dismiss()
    }
}

/// From a product page: tick the lists this item belongs in, or start one.
struct SaveToListSheet: View {
    let productID: String
    @Environment(ShopperStore.self) private var shopper
    @Environment(\.dismiss) private var dismiss
    @State private var creating = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { creating = true } label: {
                        Label("New list", systemImage: "plus.circle").brandFont(.subheadline.bold())
                    }
                    .accessibilityIdentifier("newListFromProduct")
                }
                if !shopper.lists.isEmpty {
                    TitledSection("Your lists") {
                        ForEach(shopper.lists) { list in
                            let inList = list.items.contains(productID)
                            Button {
                                if inList { shopper.remove(productID, from: list.id) } else { shopper.add(productID, to: list.id) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(list.name).foregroundStyle(.primary)
                                        Text(list.items.isEmpty ? "Nothing saved yet" : "\(list.items.count) saved").brandFont(.caption).foregroundStyle(Theme.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: inList ? "checkmark.circle.fill" : "circle").foregroundStyle(.primary)
                                }
                            }
                            .accessibilityIdentifier("listRow")
                            .accessibilityValue(inList ? "in list" : "not in list")
                        }
                    }
                }
            }
            .barTitle("Save to a list")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("saveToListDone") } }
            .sheet(isPresented: $creating) {
                NewListSheet { id in shopper.add(productID, to: id) }
            }
        }
        .accessibilityIdentifier("saveToListSheet")
    }
}

/// The colours picked for list cards, kept on this phone by card id
/// ("list:all", "list:recent", "list:<id>").
enum ListColors {
    private static let key = "listCardColors"

    static func load() -> [String: String] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
    }

    static func save(_ colors: [String: String]) {
        let known = Set(ListTint.choices.map(\.key))
        UserDefaults.standard.set(colors.filter { known.contains($0.value) }, forKey: key)
    }
}
