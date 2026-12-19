import Foundation

/// A film or a series, from Cinemeta, an addon's catalog or the week's picks.
struct Item: Identifiable, Hashable {
    var id: String
    var type: String               // movie | series
    var name: String
    var poster: URL?
    var background: URL?
    var logo: URL?
    var year: String = ""
    var genres: [String] = []
    var rating: String = ""
    var runtime: String = ""
    var desc: String = ""
    var why: String = ""           // the curation's reason, when it came from the picks

    var isSeries: Bool { type == "series" }
    var isImdb: Bool { id.hasPrefix("tt") }

    /// Wide art: the item's own background, or Metahub's for IMDb ids.
    var wide: URL? { background ?? (isImdb ? URL(string: "https://images.metahub.space/background/medium/\(id)/img") : nil) ?? poster }
    var logoURL: URL? { logo ?? (isImdb ? URL(string: "https://images.metahub.space/logo/medium/\(id)/img") : nil) }

    var metaLine: String {
        var p: [String] = []
        if !year.isEmpty { p.append(year) }
        if !genres.isEmpty { p.append(genres.prefix(2).joined(separator: ", ")) }
        if !runtime.isEmpty { p.append(runtime) }
        if !rating.isEmpty { p.append("★ " + rating) }
        return p.joined(separator: " · ")
    }

    init(id: String, type: String, name: String, poster: URL? = nil, background: URL? = nil) {
        self.id = id; self.type = type; self.name = name; self.poster = poster; self.background = background
    }

    init?(meta m: JSON, type fallback: String) {
        guard let id = m["id"].string ?? m["imdb_id"].string else { return nil }
        self.id = id
        type = m["type"].string ?? fallback
        name = m["name"].string ?? ""
        poster = m["poster"].url
        background = m["background"].url
        logo = m["logo"].url
        year = m["releaseInfo"].string ?? m["year"].string ?? ""
        genres = (m["genres"].array.isEmpty ? m["genre"].array : m["genres"].array).compactMap { $0.string }.map(Genres.pt)
        rating = (m["imdbRating"].string ?? "").replacingOccurrences(of: ".", with: ",")
        runtime = m["runtime"].string ?? ""
        desc = m["description"].string ?? ""
    }

    /// An entry of picks.json (TMDB paths for the art, Portuguese text).
    init?(pick p: JSON) {
        guard let id = p["id"].string else { return nil }
        self.id = id
        type = p["type"].string == "series" ? "series" : "movie"
        name = p["title"].string ?? ""
        let img = "https://image.tmdb.org/t/p/"
        poster = p["poster"].string.flatMap { URL(string: img + "w342" + $0) }
        background = p["backdrop"].string.flatMap { URL(string: img + "w1280" + $0) }
        year = p["year"].string ?? ""
        genres = p["genres"].array.compactMap { $0.string }
        rating = p["rating"].string ?? ""
        if let m = p["runtime"].int, m > 0 { runtime = Fmt.minutes(m) }
        desc = p["desc"].string ?? ""
        why = p["why"].string ?? ""
    }

    static func == (a: Item, b: Item) -> Bool { a.id == b.id && a.why == b.why }
    func hash(into h: inout Hasher) { h.combine(id); h.combine(why) }
}

/// An episode of a series.
struct Episode: Identifiable, Hashable {
    let id: String                 // tt…:season:episode
    let season: Int
    let number: Int
    let title: String
    let overview: String
    let thumbnail: URL?
    let released: Date?

    var code: String { "T\(season) · E\(number)" }
}

enum Cinemeta {
    static let base = "https://v3-cinemeta.strem.io"

    static func catalog(_ type: String, _ id: String = "top", search: String? = nil) async -> [Item] {
        var path = "\(base)/catalog/\(type)/\(id)"
        if let q = search, let e = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) { path += "/search=\(e)" }
        guard let o = await Net.get(path + ".json") else { return [] }
        return o["metas"].array.compactMap { Item(meta: $0, type: type) }.filter { $0.poster != nil }
    }

    static func meta(_ type: String, _ id: String) async -> (Item, [Episode])? {
        guard let o = await Net.get("\(base)/meta/\(type)/\(id).json"), let item = Item(meta: o["meta"], type: type) else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let eps: [Episode] = o["meta"]["videos"].array.compactMap { v in
            guard let vid = v["id"].string, let s = v["season"].int, let e = (v["episode"].int ?? v["number"].int), s > 0 else { return nil }
            return Episode(id: vid, season: s, number: e, title: v["name"].string ?? v["title"].string ?? "Episódio \(e)",
                           overview: v["overview"].string ?? v["description"].string ?? "", thumbnail: v["thumbnail"].url,
                           released: v["released"].string.flatMap { iso.date(from: $0) })
        }.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
        return (item, eps)
    }
}

/// An addon's catalog (Letterboxd lists, Trakt, the TorBox library…).
func addonCatalog(_ a: Addon, type: String, id: String) async -> [Item] {
    let e = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
    guard let o = await Net.get("\(a.base)/catalog/\(type)/\(e).json", timeout: 20) else { return [] }
    return o["metas"].array.compactMap { Item(meta: $0, type: type) }.filter { $0.poster != nil }
}

enum Genres {
    static let map = ["Action": "Ação", "Adventure": "Aventura", "Animation": "Animação", "Biography": "Biografia",
                      "Comedy": "Comédia", "Crime": "Crime", "Documentary": "Documentário", "Drama": "Drama",
                      "Family": "Família", "Fantasy": "Fantasia", "History": "História", "Horror": "Terror",
                      "Music": "Música", "Musical": "Musical", "Mystery": "Mistério", "Romance": "Romance",
                      "Sci-Fi": "Ficção científica", "Science Fiction": "Ficção científica", "Sport": "Esporte",
                      "Thriller": "Suspense", "War": "Guerra", "Western": "Faroeste", "Reality-TV": "Reality",
                      "Talk-Show": "Talk show", "Game-Show": "Game show", "News": "Notícias"]
    static func pt(_ s: String) -> String { map[s] ?? s }
}

enum Fmt {
    static func minutes(_ m: Int) -> String {
        let h = m / 60, r = m % 60
        return (h > 0 ? "\(h)h" : "") + (h > 0 && r > 0 ? " " : "") + (r > 0 ? "\(r)min" : "")
    }
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let s = Int(seconds), h = s / 3600, m = (s % 3600) / 60, ss = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, ss) : String(format: "%d:%02d", m, ss)
    }
}
