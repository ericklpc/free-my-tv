import Foundation

/// TMDB in Portuguese, with the person's own key (typed in Ajustes, kept in the Keychain, never in the app).
/// Accepts a v3 API key or a v4 read token. Returns the meta in the shape a Stremio addon uses, so Meta merges it the same way.
enum TMDB {
    static var key: String? {
        get { Keychain.read("tmdb.key").flatMap { $0.isEmpty ? nil : $0 } }
        set { if let v = newValue?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { Keychain.write("tmdb.key", v) } else { Keychain.delete("tmdb.key") } }
    }
    static let img = "https://image.tmdb.org/t/p/"

    private static func get(_ path: String, _ query: [String: String] = [:]) async -> JSON? {
        guard let k = key, var c = URLComponents(string: "https://api.themoviedb.org/3/" + path) else { return nil }
        var q = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        let bearer = k.count > 40
        if !bearer { q.append(URLQueryItem(name: "api_key", value: k)) }
        c.queryItems = q
        guard let u = c.url else { return nil }
        var r = URLRequest(url: u)
        r.timeoutInterval = 10
        if bearer { r.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization") }
        guard let res = try? await Net.session.data(for: r), ((res.1 as? HTTPURLResponse)?.statusCode ?? 0) < 400 else { return nil }
        return JSON.parse(res.0)
    }

    /// "Episódio 3": TMDB's stand-in when nobody translated the name; the English one is better.
    private static func placeholder(_ n: String?) -> Bool {
        guard let n = n, !n.isEmpty else { return true }
        return n.range(of: #"^(Episódio|Episode) \d+$"#, options: .regularExpression) != nil
    }

    /// Checks a key before saving it.
    static func test(_ k: String) async -> Bool {
        let old = key
        key = k
        let ok = await get("configuration") != nil
        if !ok { key = old }
        return ok
    }

    static func meta(_ type: String, imdb: String, tmdb: Int?) async -> JSON? {
        guard key != nil else { return nil }
        let kind = type == "series" ? "tv" : "movie"
        var id = tmdb
        if id == nil, let f = await get("find/\(imdb)", ["external_source": "imdb_id"]) {
            id = f[kind == "tv" ? "tv_results" : "movie_results"].array.first?["id"].int
        }
        guard let tid = id, let d = await get("\(kind)/\(tid)", ["language": "pt-BR", "append_to_response": "credits,videos,images",
                                                                "include_image_language": "pt,en,null", "include_video_language": "pt,en"]) else { return nil }
        var m: [String: JSON] = ["moviedb_id": .number(Double(tid))]
        if let n = (d["title"].string ?? d["name"].string), !n.isEmpty { m["name"] = .string(n) }
        var desc = d["overview"].string ?? ""
        if desc.isEmpty, let en = await get("\(kind)/\(tid)", ["language": "en-US"]) { desc = en["overview"].string ?? "" }
        m["description"] = .string(desc)
        m["genres"] = .array(d["genres"].array.compactMap { $0["name"].string }.map { .string($0) })
        let logos = d["images"]["logos"].array
        if let l = (logos.first { $0["iso_639_1"].string == "pt" } ?? logos.first { $0["iso_639_1"].string == "en" } ?? logos.first)?["file_path"].string {
            m["logo"] = .string(img + "w500" + l)
        }
        let cast: [JSON] = d["credits"]["cast"].array.prefix(15).compactMap { c in
            guard let n = c["name"].string else { return nil }
            return ["name": .string(n), "character": .string(c["character"].string ?? ""),
                    "photo": c["profile_path"].string.map { .string(img + "w185" + $0) } ?? .null]
        }
        let dirs: [JSON] = (d["credits"]["crew"].array.filter { $0["job"].string == "Director" } + d["created_by"].array).prefix(3).compactMap { c in
            guard let n = c["name"].string else { return nil }
            return ["name": .string(n), "photo": c["profile_path"].string.map { .string(img + "w185" + $0) } ?? .null]
        }
        m["app_extras"] = ["cast": .array(cast), "directors": .array(dirs)]
        // Portuguese trailers first, then English.
        let vids = d["videos"]["results"].array.filter { $0["site"].string == "YouTube" && ["Trailer", "Teaser"].contains($0["type"].string ?? "") }
        let sorted = vids.filter { $0["iso_639_1"].string == "pt" } + vids.filter { $0["iso_639_1"].string != "pt" }
        m["trailers"] = .array(sorted.compactMap { v in v["key"].string.map { ["source": .string($0), "type": "Trailer"] } })
        if kind == "tv" {
            let seasons = d["seasons"].array.compactMap { $0["season_number"].int }.filter { $0 > 0 }.prefix(40)
            var videos: [JSON] = []
            await withTaskGroup(of: [JSON].self) { g in
                for s in seasons {
                    g.addTask {
                        guard let sd = await get("tv/\(tid)/season/\(s)", ["language": "pt-BR"]) else { return [] }
                        return sd["episodes"].array.compactMap { e in
                            guard let n = e["episode_number"].int else { return nil }
                            return ["season": .number(Double(s)), "episode": .number(Double(n)), "name": .string(placeholder(e["name"].string) ? "" : e["name"].string!),
                                    "overview": .string(e["overview"].string ?? ""),
                                    "thumbnail": e["still_path"].string.map { .string(img + "w500" + $0) } ?? .null]
                        }
                    }
                }
                for await v in g { videos += v }
            }
            m["videos"] = .array(videos)
        }
        return .object(m)
    }
}
