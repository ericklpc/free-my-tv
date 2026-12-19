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

/// Settings, kept in UserDefaults (the views read them with @AppStorage).
enum Settings {
    static var d: UserDefaults { .standard }
    static var maxRes: Int { d.integer(forKey: "maxRes") }              // 0 auto (1080p) · 1 4K · 2 720p
    static var ptAudio: Bool { d.bool(forKey: "ptAudio") }
    static var preferSdr: Bool { d.bool(forKey: "preferSdr") }
    static var subsPt: Bool { d.object(forKey: "subsPt") as? Bool ?? true }
    static var binge: Bool { d.object(forKey: "binge") as? Bool ?? true }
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
        rows = out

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
        let want = [(["pob", "pt-br", "pt-BR"], "pt-BR", "Português (Brasil)"), (["por", "pt"], "pt", "Português"), (["eng", "en"], "en", "English")]
        var out: [Subtitle] = []
        for w in want {
            if let s = all.first(where: { w.0.contains(($0["lang"].string ?? "").lowercased()) || w.0.contains($0["lang"].string ?? "") }), let u = s["url"].url {
                out.append(Subtitle(url: u, lang: w.1, label: w.2))
            }
        }
        return out
    }
}
