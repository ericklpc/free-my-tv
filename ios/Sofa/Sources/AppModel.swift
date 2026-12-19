import Foundation
import SwiftUI

struct Row: Identifiable {
    enum Style { case poster, wide }
    var id: String { key }
    let key: String
    let title: String
    let style: Style
    var items: [Item]
}

/// What the player opens: a film, or an episode with the rest of its series for "next episode".
struct PlayRequest: Identifiable {
    let id = UUID()
    let item: Item
    var episode: Episode?
    var episodes: [Episode] = []
    var streams: [Stream] = []
    var streamIndex = 0
    var startAt: Double = 0

    var type: String { item.isSeries ? "series" : "movie" }
    var videoId: String { episode?.id ?? item.id }
    var next: Episode? {
        guard let e = episode, let i = episodes.firstIndex(of: e), i + 1 < episodes.count else { return nil }
        return episodes[i + 1]
    }
}

struct Hero: Identifiable {
    var id: String { item.id + kicker }
    let item: Item
    let kicker: String
    let why: String
    var resume: Library.Resume?
}

/// Settings, kept in UserDefaults (the views read them with @AppStorage). The same choices as the TVs' Ajustes.
enum Settings {
    static var d: UserDefaults { .standard }
    private static func int(_ k: String) -> Int { d.integer(forKey: k) }
    static var maxRes: Int { int("maxRes") }              // 0 auto (1080p) · 1 4K · 2 720p
    static var ptAudio: Bool { d.bool(forKey: "ptAudio") }
    static var preferSdr: Bool { d.bool(forKey: "preferSdr") }
    static var binge: Bool { d.object(forKey: "binge") as? Bool ?? true }
    static var notice: Int { [20, 35, 10][int("notice") % 3] }               // seconds before the end
    static var intro: Int { int("intro") }                // 0 button · 1 skip by itself · 2 never
    static var seek: Double { [10, 15, 30][int("seek") % 3] }
    static var subLang: Int { int("subLang") }            // 0 pt-BR · 1 pt · 2 en · 3 off
    static var subLang2: Int { int("subLang2") }          // 0 en · 1 pt · 2 none
    static var subSize: Int { int("subSize") }            // 0 medium · 1 large · 2 small
    static var subBg: Int { int("subBg") }                // 0 outline · 1 dark box
    static var picksURL: String { d.string(forKey: "picksURL") ?? "https://ericklpc.github.io/free-my-tv/picks.json" }
    static var deck: Int {
        get { d.integer(forKey: "deck") }
        set { d.set(newValue, forKey: "deck") }
    }
    static var caps: Ranking.Caps {
        var c = Ranking.Caps()
        if maxRes == 1 { c.maxHeight = 2160 }
        if maxRes == 2 { c.limit = 720; c.maxHeight = 720 }
        c.ptAudio = ptAudio
        c.preferSdr = preferSdr
        return c
    }
    struct SubPref { let codes: [String]; let lang: String; let label: String }
    /// Subtitle languages in order of preference, as OpenSubtitles' codes and a label.
    static var subOrder: [SubPref] {
        let ptbr = SubPref(codes: ["pob", "pt-br", "pb"], lang: "pt-BR", label: "Português (Brasil)")
        let pt = SubPref(codes: ["por", "pt"], lang: "pt", label: "Português")
        let en = SubPref(codes: ["eng", "en"], lang: "en", label: "English")
        let firsts: [[SubPref]] = [[ptbr, pt], [pt, ptbr], [en], []]
        let seconds: [[SubPref]] = [[en], [ptbr, pt], []]
        var out = firsts[min(subLang, 3)]
        for x in seconds[min(subLang2, 2)] where !out.contains(where: { $0.lang == x.lang }) { out.append(x) }
        return out
    }
    /// VLC's subtitle look: size relative to the picture (bigger number, smaller text) and outline or a dark box.
    static var vlcOptions: [String] {
        var o = ["--freetype-rel-fontsize=\([22, 17, 27][min(subSize, 2)])", "--sub-margin=24"]
        if subBg == 1 { o += ["--freetype-background-opacity=170", "--freetype-background-color=0", "--freetype-outline-thickness=0"] }
        else { o += ["--freetype-outline-thickness=2"] }
        return o
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var signedIn = Demo.on ? Demo.screen != "login" : Stremio.authKey != nil
    @Published private(set) var addons: [Addon] = []
    @Published private(set) var rows: [Row] = []
    @Published private(set) var picksRow: Row?
    @Published private(set) var hero: [Hero] = []
    @Published private(set) var picksWeek = ""
    @Published private(set) var deckCount = 0
    @Published private(set) var loading = false
    @Published var playing: PlayRequest?
    let library = Library()

    private var picks: JSON?
    private var catalogRows: [Row] = []

    // MARK: - Start

    func didSignIn(key: String) {
        Stremio.authKey = key
        signedIn = true
        Task { await refresh() }
    }

    func signOut() {
        Task { await Stremio.logout() }
        signedIn = false
        addons = []; rows = []; hero = []; picksRow = nil
    }

    func refresh() async {
        guard signedIn, !loading else { return }
        loading = true
        defer { loading = false }
        if picks == nil, let d = UserDefaults.standard.data(forKey: "sofa.picks") { picks = JSON.parse(d) }
        compose()
        async let lib: Void = library.load()
        async let pk: Void = loadPicks()
        if !Demo.on, let list = try? await Stremio.addons(), !list.isEmpty { addons = list }
        await loadCatalogs()
        _ = await lib
        _ = await pk
        compose()
        Demo.log("home: \(hero.count) destaques, picks \(picksRow?.items.count ?? 0) (semana \(picksWeek)), \(rows.count) linhas: " + rows.map { "\($0.title) (\($0.items.count))" }.joined(separator: ", "))
    }

    /// The week's picks (client/curation), published on GitHub Pages: no keys, the same list the TVs get.
    private func loadPicks() async {
        let hour = Int(Date().timeIntervalSince1970 / 3600)
        let url = Settings.picksURL + (Settings.picksURL.contains("?") ? "&" : "?") + "h=\(hour)"
        guard let o = await Net.get(url), let week = o["week"].string, !o["picks"].array.isEmpty else { return }
        if let old = picks?["week"].string, old > week { return }
        picks = o
        UserDefaults.standard.set(o.data(), forKey: "sofa.picks")
    }

    private func loadCatalogs() async {
        var specs: [(key: String, title: String, style: Row.Style, load: () async -> [Item])] = [
            ("cm-movie", "Filmes em alta", .poster, { await Cinemeta.catalog("movie") }),
            ("cm-series", "Séries em alta", .wide, { await Cinemeta.catalog("series") }),
        ]
        for a in addons where !a.isCinemeta {
            for c in a.catalogs {
                let title = c.name.lowercased().contains(a.name.lowercased()) ? c.name : "\(c.name) · \(a.name)"
                specs.append(("\(a.id)/\(c.type)/\(c.id)", title, c.type == "series" ? .wide : .poster, { await addonCatalog(a, type: c.type, id: c.id) }))
            }
        }
        let loaded = await withTaskGroup(of: (Int, [Item]).self, returning: [Int: [Item]].self) { g in
            for (i, s) in specs.enumerated() { g.addTask { (i, await s.load()) } }
            var out: [Int: [Item]] = [:]
            for await (i, items) in g { out[i] = items }
            return out
        }
        catalogRows = specs.enumerated().compactMap { i, s in
            guard let items = loaded[i], !items.isEmpty else { return nil }
            return Row(key: s.key, title: s.title, style: s.style, items: Array(items.prefix(40)))
        }
    }

    /// Opens the player. Streams already resolved (the details page does it ahead) open at once.
    func play(_ item: Item, episode: Episode? = nil, episodes: [Episode] = [], streams: [Stream] = [], index: Int = 0, from start: Double? = nil) {
        var r = PlayRequest(item: item, episode: episode, episodes: episodes, streams: streams, streamIndex: index)
        r.startAt = start ?? library.startAt(videoId: r.videoId, itemId: item.id)
        playing = r
    }

    // MARK: - Filmes and Séries tabs

    @Published private(set) var typeRows: [String: [Row]] = [:]

    func loadType(_ type: String) async {
        guard typeRows[type] == nil else { return }
        let genres = type == "movie"
            ? ["Action", "Comedy", "Drama", "Thriller", "Sci-Fi", "Horror", "Animation", "Romance", "Documentary", "Crime"]
            : ["Drama", "Comedy", "Crime", "Sci-Fi", "Animation", "Documentary", "Mystery", "Reality-TV"]
        var specs: [(String, String, () async -> [Item])] = [
            ("\(type)-top", type == "movie" ? "Filmes em alta" : "Séries em alta", { await Cinemeta.catalog(type) }),
            ("\(type)-rated", "Mais bem avaliados", { await Cinemeta.catalog(type, "imdbRating") }),
        ]
        for g in genres { specs.append(("\(type)-\(g)", Genres.pt(g), { await Cinemeta.catalog(type, "top", genre: g) })) }
        for a in addons where !a.isCinemeta {
            for c in a.catalogs where c.type == type {
                specs.append(("\(a.id)/\(c.type)/\(c.id)", "\(c.name) · \(a.name)", { await addonCatalog(a, type: c.type, id: c.id) }))
            }
        }
        let loaded = await withTaskGroup(of: (Int, [Item]).self, returning: [Int: [Item]].self) { g in
            for (i, s) in specs.enumerated() { g.addTask { (i, await s.2()) } }
            var out: [Int: [Item]] = [:]
            for await (i, items) in g { out[i] = items }
            return out
        }
        // The week's rows of this type (from the picks) go first, then the catalogs.
        let mine = (rows + (picksRow.map { [$0] } ?? [])).filter { $0.key.hasPrefix("pk") || $0.key == "picks" }.compactMap { r -> Row? in
            let items = r.items.filter { $0.type == type }
            return items.count >= 6 ? Row(key: r.key, title: r.title, style: .poster, items: items) : nil
        }
        let cats: [Row] = specs.enumerated().compactMap { i, s in
            guard let items = loaded[i], items.count >= 4 else { return nil }
            return Row(key: s.0, title: s.1, style: type == "series" ? .wide : .poster, items: Array(items.prefix(40)))
        }
        typeRows[type] = mine + cats
    }

    func heroes(_ type: String) -> [Hero] {
        var h: [Hero] = []
        if let r = library.resume.first(where: { $0.item.type == type }) { h.append(Hero(item: r.item, kicker: "Continuar assistindo", why: r.leftText, resume: r)) }
        for it in (picksRow?.items ?? []).filter({ $0.type == type }).prefix(4) { h.append(Hero(item: it, kicker: "Escolhido pra você", why: it.why)) }
        if h.count < 3, let top = typeRows[type]?.first(where: { $0.key == "\(type)-top" }) {
            for it in top.items.prefix(4 - h.count) { h.append(Hero(item: it, kicker: top.title, why: "")) }
        }
        return h
    }

    // MARK: - Rows you open climb, a little each time; the climb fades in about two weeks (as on the TVs).

    func used(_ key: String) {
        var u = UserDefaults.standard.dictionary(forKey: "sofa.rows") as? [String: Double] ?? [:]
        u[key] = score(key) + 1
        u[key + "@"] = Date().timeIntervalSince1970
        UserDefaults.standard.set(u, forKey: "sofa.rows")
    }

    func score(_ key: String) -> Double {
        let u = UserDefaults.standard.dictionary(forKey: "sofa.rows") as? [String: Double] ?? [:]
        guard let s = u[key], let at = u[key + "@"] else { return 0 }
        return s * pow(0.5, (Date().timeIntervalSince1970 - at) / (5 * 86400))
    }

    func nextDeck() {
        Settings.deck += 1
        compose()
    }

    /// The home, in the TVs' order: Continue, the picks, the date's rows, then a catalog and one of your rows, in turns.
    func compose() {
        var deck = picks ?? .null
        let decks = deck["decks"].array
        deckCount = decks.count
        if !decks.isEmpty { deck = decks[Settings.deck % decks.count] }
        picksWeek = picks?["week"].string ?? ""
        let picksItems = deck["picks"].array.compactMap { Item(pick: $0) }
        picksRow = picksItems.isEmpty ? nil : Row(key: "picks", title: "Escolhidos pra você", style: .poster, items: picksItems)

        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: Date())
        var season: [Row] = [], mine: [Row] = []
        for r in deck["rows"].array {
            let items = r["items"].array.compactMap { Item(pick: $0) }
            guard items.count >= 8 else { continue }
            if let from = r["from"].string, let until = r["until"].string, !(from <= today && today <= until) { continue }
            let kind = r["kind"].string ?? ""
            let row = Row(key: "pk-" + (r["title"].string ?? UUID().uuidString), title: r["title"].string ?? "", style: .poster, items: items)
            if kind == "fresh" { season.insert(row, at: 0) } else if kind == "season" { season.append(row) } else { mine.append(row) }
        }
        var out = season
        for k in 0..<max(catalogRows.count, mine.count) {
            if k < catalogRows.count { out.append(catalogRows[k]) }
            if k < mine.count { out.append(mine[k]) }
        }
        // Rows used more climb (the date's rows stay on top).
        let pinned = season.count
        let rest = out[pinned...].enumerated().map { (i, r) in (r, Double(i) * 0.15 - score(r.key)) }.sorted { $0.1 < $1.1 }.map { $0.0 }
        rows = Array(out[..<pinned]) + rest

        var h: [Hero] = []
        if let r = library.resume.first {
            h.append(Hero(item: r.item, kicker: "Continuar assistindo", why: r.leftText, resume: r))
        }
        let pickList = deck["picks"].array
        func firstPick(_ g: String) -> Item? { pickList.first { $0["group"].string == g }.flatMap { Item(pick: $0) } }
        if let nw = firstPick("new") ?? picksItems.first { h.append(Hero(item: nw, kicker: "Escolhido pra você", why: nw.why)) }
        if let r = season.first ?? mine.first, let it = r.items.first { h.append(Hero(item: it, kicker: r.title, why: it.why)) }
        if let cl = firstPick("classic") { h.append(Hero(item: cl, kicker: "Clássico que você não viu", why: cl.why)) }
        if h.count < 3, let movies = catalogRows.first {
            for it in movies.items.prefix(4 - h.count) { h.append(Hero(item: it, kicker: movies.title, why: "")) }
        }
        hero = h
    }

    // MARK: - Streams and subtitles

    func streams(type: String, videoId: String) async -> [Stream] {
        if Demo.on {
            let r = Ranking.rank(Demo.streams, Settings.caps)
            Demo.log("fontes de \(videoId): " + r.map { "\($0.label) [\(Int($0.score))]" }.joined(separator: " | "))
            return r
        }
        let list = addons.filter { $0.serves("stream", type: type, id: videoId) }
        let all = await withTaskGroup(of: (Int, [Stream]).self, returning: [Stream].self) { g in
            for (i, a) in list.enumerated() {
                g.addTask {
                    guard let o = await Net.get("\(a.base)/stream/\(type)/\(videoId).json", timeout: 30) else { return (i, []) }
                    return (i, o["streams"].array.compactMap { Stream($0, addon: a.name) })
                }
            }
            var by: [Int: [Stream]] = [:]
            for await (i, s) in g { by[i] = s }
            return by.keys.sorted().flatMap { by[$0] ?? [] }
        }
        return Ranking.rank(all, Settings.caps)
    }

    struct Subtitle: Hashable { let url: URL; let lang: String; let label: String }

    /// The first Portuguese (Brazil), Portuguese and English subtitle of the subtitle addons, matched to the file.
    func subtitles(type: String, videoId: String, stream: Stream) async -> [Subtitle] {
        var extra: [String] = []
        if !stream.videoHash.isEmpty { extra.append("videoHash=\(stream.videoHash)") }
        if stream.videoSize > 0 { extra.append("videoSize=\(stream.videoSize)") }
        if !stream.filename.isEmpty, let f = stream.filename.addingPercentEncoding(withAllowedCharacters: .alphanumerics) { extra.append("filename=\(f)") }
        let tail = extra.isEmpty ? "" : "/" + extra.joined(separator: "&")
        var sources = addons.filter { $0.serves("subtitles", type: type, id: videoId) }.map { $0.base }
        if sources.isEmpty { sources = ["https://opensubtitles-v3.strem.io"] }
        var all: [JSON] = []
        for base in sources.prefix(3) {
            if let o = await Net.get("\(base)/subtitles/\(type)/\(videoId)\(tail).json", timeout: 10) { all += o["subtitles"].array }
        }
        var out: [Subtitle] = []
        for w in Settings.subOrder {
            if let x = all.first(where: { w.codes.contains(($0["lang"].string ?? "").lowercased()) }), let u = x["url"].url {
                out.append(Subtitle(url: u, lang: w.lang, label: w.label))
            }
        }
        return out
    }
}
