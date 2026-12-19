import Foundation

struct Person: Identifiable, Hashable {
    var id: String { name + role }
    let name: String
    let role: String
    let photo: URL?
}

/// Everything the details page shows: Cinemeta for the structure (episodes, ids, art), and the Portuguese text
/// (title, synopsis, genres, episode names) from a metadata addon in the account or the public TMDB addon.
struct Details {
    var item: Item
    var episodes: [Episode]
    var people: [Person] = []
    var trailers: [String] = []          // YouTube ids, Portuguese first
    var info: [(String, String)] = []
    var ptSource = ""
}

enum Meta {
    @MainActor static var cache: [String: Details] = [:]

    /// The public TMDB addon (the one Stremio lists), asked for pt-BR. Two config spellings, old and new.
    static let tmdbAddon = "https://94c8cb9f702d-tmdb-addon.baby-beamup.club"
    static let tmdbConfigs = ["%7B%22language%22%3A%22pt-BR%22%7D", "language=pt-BR"]

    @MainActor
    static func details(_ type: String, _ id: String, addons: [Addon]) async -> Details? {
        let key = type + "/" + id
        if let d = cache[key] { return d }
        async let base = Net.get("\(Cinemeta.base)/meta/\(type)/\(id).json")
        async let pt = portuguese(type, id, addons: addons)
        guard let o = await base, let item = Item(meta: o["meta"], type: type) else { return nil }
        let m = o["meta"]
        var d = Details(item: item, episodes: episodes(m))
        d.people = people(m)
        d.trailers = trailers(m)
        if let r = await pt, !r.1.isNull {
            let p = r.1
            d.ptSource = r.0
            if let n = p["name"].string, !n.isEmpty { d.item.name = n }
            if let t = p["description"].string, !t.isEmpty { d.item.desc = t }
            let g = (p["genres"].array.isEmpty ? p["genre"].array : p["genres"].array).compactMap { $0.string }
            if !g.isEmpty { d.item.genres = g.map(Genres.pt) }
            if let l = p["logo"].url { d.item.logo = l }
            if d.item.tmdb == nil { d.item.tmdb = p["moviedb_id"].int ?? p["tmdb_id"].int ?? Int((p["id"].string ?? "").replacingOccurrences(of: "tmdb:", with: "")) }
            // Episode names and synopses in Portuguese, matched by season and number.
            var byNum: [String: JSON] = [:]
            for v in p["videos"].array { if let s = v["season"].int, let e = v["episode"].int ?? v["number"].int { byNum["\(s):\(e)"] = v } }
            d.episodes = d.episodes.map { ep in
                guard let v = byNum["\(ep.season):\(ep.number)"] else { return ep }
                let title = (v["name"].string ?? v["title"].string).flatMap { $0.isEmpty ? nil : $0 } ?? ep.title
                let ov = (v["overview"].string ?? v["description"].string).flatMap { $0.isEmpty ? nil : $0 } ?? ep.overview
                return Episode(id: ep.id, season: ep.season, number: ep.number, title: title, overview: ov, thumbnail: ep.thumbnail ?? v["thumbnail"].url, released: ep.released)
            }
            let ptPeople = people(p)
            if ptPeople.contains(where: { $0.photo != nil }) || d.people.isEmpty { d.people = ptPeople.isEmpty ? d.people : ptPeople }
            d.trailers = trailers(p) + d.trailers.filter { !trailers(p).contains($0) }
        }
        d.info = info(m, d.item)
        Demo.log("detalhes \(id): pt-BR de \(d.ptSource.isEmpty ? "lugar nenhum" : d.ptSource) · \(d.people.count) pessoas · \(d.trailers.count) trailers · \(d.episodes.count) episódios · tmdb \(d.item.tmdb.map(String.init) ?? "-")")
        cache[key] = d
        return d
    }

    /// An account addon that serves meta for IMDb ids (a TMDB addon in Portuguese, say), else the public one.
    private static func portuguese(_ type: String, _ id: String, addons: [Addon]) async -> (String, JSON)? {
        if let m = await TMDB.meta(type, imdb: id, tmdb: nil), !(m["description"].string ?? "").isEmpty { return ("TMDB (sua chave)", m) }
        for a in addons where !a.isCinemeta && a.serves("meta", type: type, id: id) {
            if let o = await Net.get("\(a.base)/meta/\(type)/\(id).json", timeout: 8), let t = o["meta"]["description"].string, !t.isEmpty, looksPortuguese(t) {
                return (a.name, o["meta"])
            }
        }
        for c in tmdbConfigs {
            if let o = await Net.get("\(tmdbAddon)/\(c)/meta/\(type)/\(id).json", timeout: 8), !o["meta"].isNull, let t = o["meta"]["description"].string, !t.isEmpty {
                return ("TMDB", o["meta"])
            }
        }
        return nil
    }

    private static func looksPortuguese(_ t: String) -> Bool {
        let words = [" que ", " uma ", " não ", " ção", " com ", " para ", " seu ", " sua ", " é "]
        let l = " " + t.lowercased() + " "
        return words.filter { l.contains($0) }.count >= 2
    }

    static func episodes(_ m: JSON) -> [Episode] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return m["videos"].array.compactMap { v in
            guard let vid = v["id"].string, let s = v["season"].int, let e = (v["episode"].int ?? v["number"].int), s > 0 else { return nil }
            return Episode(id: vid, season: s, number: e, title: v["name"].string ?? v["title"].string ?? "Episódio \(e)",
                           overview: v["overview"].string ?? v["description"].string ?? "", thumbnail: v["thumbnail"].url,
                           released: v["released"].string.flatMap { iso.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) })
        }.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
    }

    static func people(_ m: JSON) -> [Person] {
        var out: [Person] = []
        func add(_ p: Person) { if !out.contains(where: { $0.name == p.name }) { out.append(p) } }
        for c in m["app_extras"]["cast"].array {
            if let n = c["name"].string { add(Person(name: n, role: c["character"].string ?? "", photo: c["photo"].url)) }
        }
        for d in m["app_extras"]["directors"].array {
            if let n = d["name"].string { add(Person(name: n, role: "Direção", photo: d["photo"].url)) }
        }
        if out.isEmpty {
            for n in m["director"].array.compactMap({ $0.string }) { add(Person(name: n, role: "Direção", photo: nil)) }
            for n in m["cast"].array.compactMap({ $0.string }) { add(Person(name: n, role: "", photo: nil)) }
            for l in m["links"].array where l["category"].string == "Cast" || l["category"].string == "Directors" {
                if let n = l["name"].string { add(Person(name: n, role: l["category"].string == "Directors" ? "Direção" : "", photo: nil)) }
            }
        }
        return Array(out.prefix(20))
    }

    static func trailers(_ m: JSON) -> [String] {
        var out: [String] = []
        for t in m["trailerStreams"].array { if let k = t["ytId"].string, !out.contains(k) { out.append(k) } }
        for t in m["trailers"].array where (t["type"].string ?? "Trailer") == "Trailer" { if let k = t["source"].string, !out.contains(k) { out.append(k) } }
        return out
    }

    static func info(_ m: JSON, _ item: Item) -> [(String, String)] {
        var out: [(String, String)] = []
        func strs(_ j: JSON) -> String { j.array.compactMap { $0.string }.joined(separator: ", ") }
        if !item.genres.isEmpty { out.append(("Gênero", item.genres.joined(separator: ", "))) }
        if let r = m["released"].string, r.count >= 10 {
            let p = r.prefix(10).split(separator: "-")
            if p.count == 3 { out.append(("Lançamento", "\(p[2])/\(p[1])/\(p[0])")) }
        } else if !item.year.isEmpty { out.append(("Ano", item.year)) }
        if !item.runtime.isEmpty { out.append(("Duração", item.runtime)) }
        let dir = strs(m["director"]); if !dir.isEmpty { out.append(("Direção", dir)) }
        let wr = strs(m["writer"]); if !wr.isEmpty { out.append(("Roteiro", wr)) }
        if let c = m["country"].string, !c.isEmpty { out.append(("País", c)) }
        if !item.rating.isEmpty { out.append(("Nota IMDb", item.rating)) }
        if let a = m["awards"].string, !a.isEmpty { out.append(("Prêmios", a)) }
        return out
    }
}
