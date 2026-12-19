import Foundation

/// Stremio's library: Continue watching comes from it, and playback writes the position back to it, so Stremio on
/// the TVs (and its Trakt sync) sees the same progress.
@MainActor
final class Library: ObservableObject {
    struct Resume: Identifiable, Hashable {
        let id: String             // tt…
        let item: Item
        let videoId: String
        let season: Int
        let episode: Int
        let posMs: Double
        let durMs: Double
        var progress: Double { durMs > 0 ? min(1, posMs / durMs) : 0 }
        var leftText: String {
            let left = durMs > 0 ? max(1, Int((durMs - posMs) / 60000)) : 0
            let ep = season > 0 ? "T\(season) · E\(episode)" : ""
            let rest = left > 0 ? Fmt.minutes(left) + " restantes" : ""
            return [ep, rest].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    @Published private(set) var items: [String: JSON] = [:]
    @Published private(set) var resume: [Resume] = []
    @Published private(set) var loaded = false

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static func now() -> String { iso.string(from: Date()) }
    private static func date(_ j: JSON) -> Date { j.string.flatMap { iso.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) } ?? .distantPast }

    func load() async {
        if Demo.on { return }
        guard let list = try? await Stremio.library() else { return }
        var map: [String: JSON] = [:]
        for it in list { if let id = it["_id"].string { map[id] = it } }
        items = map
        rebuildResume()
        loaded = true
    }

    func seedDemo() {
        let now = Self.now()
        let movie: JSON = ["_id": "tt0816692", "name": "Interstellar", "type": "movie", "removed": false, "temp": false,
                           "poster": "https://images.metahub.space/poster/medium/tt0816692/img", "_mtime": .string(now),
                           "state": ["timeOffset": 3_480_000, "duration": 10_140_000, "video_id": "tt0816692", "lastWatched": .string(now)]]
        let show: JSON = ["_id": "tt0903747", "name": "Breaking Bad", "type": "series", "removed": false, "temp": false,
                          "poster": "https://images.metahub.space/poster/medium/tt0903747/img", "_mtime": "2026-12-01T10:00:00.000Z",
                          "state": ["timeOffset": 1_200_000, "duration": 2_820_000, "video_id": "tt0903747:2:3", "lastWatched": "2026-12-18T22:00:00.000Z"]]
        items = ["tt0816692": movie, "tt0903747": show]
        rebuildResume()
        loaded = true
    }

    private func rebuildResume() {
        let list = items.values.filter { it in
            guard let id = it["_id"].string, id.hasPrefix("tt") else { return false }
            let type = it["type"].string ?? ""
            return (type == "movie" || type == "series") && (!it["removed"].bool || it["temp"].bool) && (it["state"]["timeOffset"].double ?? 0) > 0
        }.sorted { Self.date($0["state"]["lastWatched"]) > Self.date($1["state"]["lastWatched"]) }.prefix(15)
        resume = list.compactMap { it in
            guard let id = it["_id"].string else { return nil }
            let st = it["state"], vid = st["video_id"].string ?? id
            let parts = vid.split(separator: ":")
            var item = Item(id: id, type: it["type"].string ?? "movie", name: it["name"].string ?? "", poster: it["poster"].url)
            item.background = it["background"].url
            return Resume(id: id, item: item, videoId: vid, season: parts.count == 3 ? Int(parts[1]) ?? 0 : 0,
                          episode: parts.count == 3 ? Int(parts[2]) ?? 0 : 0, posMs: st["timeOffset"].double ?? 0, durMs: st["duration"].double ?? 0)
        }
    }

    // MARK: - Reading

    func saved(_ id: String) -> Bool { let it = items[id]; return it != nil && !(it!["removed"].bool) && !(it!["temp"].bool) }
    func watched(_ id: String) -> Bool { items[id]?["state"]["flaggedWatched"].bool ?? false }
    var savedItems: [Item] {
        items.values.filter { !$0["removed"].bool && !$0["temp"].bool && ($0["_id"].string ?? "").hasPrefix("tt") }
            .sorted { Self.date($0["_mtime"]) > Self.date($1["_mtime"]) }
            .compactMap { it in
                guard let id = it["_id"].string else { return nil }
                return Item(id: id, type: it["type"].string ?? "movie", name: it["name"].string ?? "", poster: it["poster"].url)
            }
    }

    /// Where to start this video, in seconds: this iPad's own record, or the library's.
    func startAt(videoId: String, itemId: String) -> Double {
        if let p = Positions.get(videoId) { return p }
        let st = items[itemId]?["state"] ?? .null
        if (st["video_id"].string ?? itemId) == videoId, let ms = st["timeOffset"].double, ms > 0 { return ms / 1000 }
        return 0
    }

    /// The episode a series is on (the library's video_id), if any.
    func currentVideo(_ id: String) -> String? { items[id]?["state"]["video_id"].string }

    // MARK: - Writing

    private func base(_ item: Item, temp: Bool) -> JSON {
        if let old = items[item.id] { return old }
        let at = Self.now()
        let state: JSON = ["lastWatched": "", "timeWatched": 0, "timeOffset": 0, "overallTimeWatched": 0, "timesWatched": 0,
                           "flaggedWatched": 0, "duration": 0, "video_id": .string(item.id), "watched": "", "noNotif": false]
        let hints: JSON = ["defaultVideoId": .null, "featuredVideoId": .null, "hasScheduledVideos": false]
        var it: JSON = ["_id": .string(item.id), "name": .string(item.name), "type": .string(item.type), "posterShape": "poster"]
        it["poster"] = .string(item.poster?.absoluteString ?? "")
        it["removed"] = .bool(temp)
        it["temp"] = .bool(temp)
        it["_ctime"] = .string(at)
        it["state"] = state
        it["behaviorHints"] = hints
        return it
    }

    private func commit(_ it: JSON) {
        guard let id = it["_id"].string else { return }
        var it = it
        it["_mtime"] = .string(Self.now())
        items[id] = it
        rebuildResume()
        if !Demo.on { Task { _ = await Stremio.put([it]) } }
    }

    func toggleSaved(_ item: Item) {
        var it = base(item, temp: false)
        let out = saved(item.id)
        it["removed"] = .bool(out)
        it["temp"] = false
        commit(it)
    }

    func toggleWatched(_ item: Item) {
        var it = base(item, temp: true)
        let undo = watched(item.id)
        it["state"]["flaggedWatched"] = .number(undo ? 0 : 1)
        it["state"]["timeOffset"] = 0
        if !undo { it["state"]["timesWatched"] = .number((it["state"]["timesWatched"].double ?? 0) + 1) }
        it["state"]["lastWatched"] = .string(Self.now())
        commit(it)
        if !undo { Positions.clear(prefix: item.id) }
    }

    /// An episode seen: the library moves on to the next one, as on the TVs.
    func markEpisodeSeen(_ item: Item, _ ep: Episode, next: Episode?) {
        var it = base(item, temp: true)
        it["state"]["timeOffset"] = 0
        it["state"]["lastWatched"] = .string(Self.now())
        it["state"]["video_id"] = .string(next?.id ?? ep.id)
        commit(it)
        Positions.clear(prefix: ep.id)
    }

    /// Called every 30 s, on pause and on leaving the player, like Stremio's own player.
    func saveProgress(_ item: Item, videoId: String, pos: Double, dur: Double, watchedMs: Double) {
        guard item.isImdb, dur > 0 else { return }
        Positions.set(videoId, pos: pos, dur: dur)
        if items[item.id] == nil && pos < 45 { return }        // a peek isn't "watching"
        var it = base(item, temp: true)
        var st = it["state"]
        st["lastWatched"] = .string(Self.now())
        st["timeWatched"] = .number((st["timeWatched"].double ?? 0) + watchedMs)
        st["overallTimeWatched"] = .number((st["overallTimeWatched"].double ?? 0) + watchedMs)
        st["duration"] = .number((dur * 1000).rounded())
        st["timeOffset"] = .number((pos * 1000).rounded())
        st["video_id"] = .string(videoId)
        if !item.isSeries && pos / dur > 0.9 {
            st["timeOffset"] = 0
            st["flaggedWatched"] = 1
            st["timesWatched"] = .number((st["timesWatched"].double ?? 0) + 1)
            Positions.clear(prefix: videoId)
        }
        if item.isSeries && pos / dur > 0.92 { st["timeOffset"] = 0; Positions.clear(prefix: videoId) }
        it["state"] = st
        commit(it)
    }
}

/// This iPad's own copy of where each video stopped: what playing again starts from, even before the library has it.
enum Positions {
    private static let key = "sofa.pos"
    private static var all: [String: [String: Double]] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Double]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static func get(_ videoId: String) -> Double? {
        guard let p = all[videoId], let pos = p["pos"], pos > 10 else { return nil }
        if let dur = p["dur"], dur > 0, pos / dur > 0.95 { return nil }
        return pos
    }
    static func progress(_ videoId: String) -> Double? {
        guard let pos = get(videoId), let dur = all[videoId]?["dur"], dur > 0 else { return nil }
        return pos / dur
    }
    static func set(_ videoId: String, pos: Double, dur: Double) {
        var a = all
        a[videoId] = ["pos": pos, "dur": dur, "at": Date().timeIntervalSince1970]
        if a.count > 80 {
            for k in a.keys.sorted(by: { (a[$0]?["at"] ?? 0) < (a[$1]?["at"] ?? 0) }).prefix(a.count - 80) { a[k] = nil }
        }
        all = a
    }
    static func clear(prefix: String) {
        var a = all
        for k in a.keys where k.hasPrefix(prefix) { a[k] = nil }
        all = a
    }
}
