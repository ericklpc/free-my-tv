import Foundation

/// A stream an addon returned, read from its name and description (AIOStreams or any other formatter), the same way
/// as client/proto/ranking.js on the TVs, with the iPad's own limits: VLC decodes every audio format, so only what
/// can't show right is left out (Dolby Vision with no HDR10 layer, files the debrid doesn't have ready).
struct Stream: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let addon: String
    let res: Int
    let hdr: [String]
    let audio: [String]
    let gb: Double
    let mbps: Double
    let codec: String
    let source: String
    let cached: Bool
    let pt: Bool
    let bingeGroup: String
    let filename: String
    let videoHash: String
    let videoSize: Int
    let title: String
    var score: Double = 0

    static func == (a: Stream, b: Stream) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    var resLabel: String { res >= 2160 ? "4K" : "\(res)p" }
    var label: String {
        var p = [resLabel]
        if !hdr.isEmpty { p.append(hdr.joined(separator: " + ")) }
        if let a = audio.first { p.append(a) }
        if gb > 0 { p.append(String(format: "%.1f GB", gb).replacingOccurrences(of: ".", with: ",")) }
        return p.joined(separator: " · ")
    }
    var detail: String {
        var p: [String] = []
        if !source.isEmpty { p.append(source) }
        if !codec.isEmpty { p.append(codec) }
        if pt { p.append("PT-BR") }
        p.append(addon)
        return p.joined(separator: " · ")
    }

    init?(_ st: JSON, addon: String) {
        guard let u = st["url"].url else { return nil }
        url = u
        self.addon = addon
        let h = st["behaviorHints"]
        let name = st["name"].string ?? ""
        let text = name + "\n" + (st["description"].string ?? st["title"].string ?? "") + "\n" + (h["filename"].string ?? "")
        func has(_ p: String) -> Bool { text.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }
        func first(_ p: String, _ group: Int = 1) -> String? {
            guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive, .anchorsMatchLines]),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r = Range(m.range(at: group), in: text) else { return nil }
            return String(text[r])
        }
        res = has("2160p|\\b4K\\b|UHD") ? 2160 : has("1080p") ? 1080 : has("720p") ? 720 : has("480p|\\bSD\\b") ? 480 : 1080
        var hdr: [String] = []
        if has("\\bDV\\b|Dolby ?Vision|\\bDoVi\\b") { hdr.append("DV") }
        if has("HDR10\\+") { hdr.append("HDR10+") }
        if has("HDR10(?!\\+)|\\bHDR\\b") { hdr.append("HDR10") }
        self.hdr = hdr
        let tags: [(String, String)] = [("TrueHD", "TrueHD"), ("DTS-HD MA", "DTS-HD ?MA"), ("DTS:X", "DTS[:-]?X"), ("DTS", "\\bDTS\\b(?!-HD|:X)"),
                                        ("DD+", "DD\\+|DDP|E-?AC-?3"), ("DD", "\\bDD\\b(?!\\+)|\\bAC-?3\\b"), ("AAC", "\\bAAC\\b"), ("Opus", "\\bOpus\\b")]
        let ch = first("\\b([257]\\.[01])\\b"), atmos = has("Atmos")
        var audio: [String] = []
        for (i, t) in tags.enumerated() where has(t.1) {
            audio.append(t.0 + (atmos && i < 5 ? " Atmos" : "") + (ch.map { " " + $0 } ?? ""))
        }
        if audio.isEmpty { audio.append("Áudio" + (ch.map { " " + $0 } ?? "")) }
        self.audio = audio
        var gb = (h["videoSize"].double ?? 0) / 1_073_741_824
        if let n = first("([\\d.,]+)\\s*(GB|MB)\\b"), let unit = first("([\\d.,]+)\\s*(GB|MB)\\b", 2), let v = Double(n.replacingOccurrences(of: ",", with: ".")) {
            gb = unit.uppercased() == "MB" ? v / 1024 : v
        }
        self.gb = (gb * 10).rounded() / 10
        mbps = first("([\\d.,]+)\\s*Mbps").flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) } ?? 0
        codec = has("AV1") ? "AV1" : has("HEVC|[xh]\\.?265") ? "HEVC" : has("AVC|[xh]\\.?264") ? "AVC" : ""
        source = has("REMUX") ? "BluRay REMUX" : has("Blu-?Ray|BDRip") ? "BluRay" : has("WEB-?DL") ? "WEB-DL" : has("WEB-?Rip") ? "WEBRip" : ""
        cached = name.range(of: "⚡|\\+\\]|cached", options: [.regularExpression, .caseInsensitive]) != nil || text.contains("⚡")
        pt = has("🇧🇷|\\bPT-?BR\\b|Portugu[eê]s|\\bPOR\\b|\\bPT\\b")
        bingeGroup = h["bingeGroup"].string ?? ""
        filename = h["filename"].string ?? ""
        videoHash = h["videoHash"].string ?? ""
        videoSize = h["videoSize"].int ?? 0
        title = name.replacingOccurrences(of: "\n", with: " ")
    }
}

enum Ranking {
    struct Caps {
        var maxHeight = 1080        // the iPad's screen: 4K files cost twice the data for the same picture
        var limit = 0               // Ajustes → Qualidade máxima
        var maxMbps = 80.0
        var ptAudio = false
        var preferSdr = false
    }

    static func blocked(_ s: Stream, _ c: Caps) -> String? {
        if !s.cached { return "Não está no cache do debrid" }
        if s.hdr.contains("DV") && !s.hdr.contains("HDR10") { return "Só Dolby Vision: o VLC não mostra as cores certas" }
        if s.mbps > c.maxMbps { return "\(Int(s.mbps)) Mbps: acima do que o Wi-Fi aguenta" }
        if c.limit > 0 && s.res > c.limit { return "Acima da qualidade máxima dos Ajustes" }
        return nil
    }

    static func score(_ s: Stream, _ c: Caps) -> Double {
        var p = Double(min(s.res, c.maxHeight)) / 10
        if s.res > c.maxHeight { p -= 30 }
        if s.audio.contains(where: { $0.hasPrefix("TrueHD") }) && s.audio.count == 1 { p -= 10 }
        if s.pt { p += c.ptAudio ? 40 : 18 }
        let mbps = s.mbps > 0 ? s.mbps : (s.gb > 0 ? s.gb * 8192 / 7200 : 12)
        let aim: Double = c.maxHeight >= 2160 ? 25 : 12
        p -= abs(mbps - aim) * 0.8
        p += s.source.contains("REMUX") ? 2 : s.source == "BluRay" ? 6 : s.source == "WEB-DL" ? 5 : 0
        if s.codec == "AV1" { p -= 8 }       // software decode on older iPads
        if s.hdr.contains("HDR10") { p += c.preferSdr ? -20 : 3 }
        return p
    }

    /// Best first. When nothing passes (an addon without cache markers, say), everything in the addons' own order.
    static func rank(_ list: [Stream], _ c: Caps) -> [Stream] {
        var ok: [Stream] = []
        for var s in list where blocked(s, c) == nil {
            s.score = score(s, c)
            ok.append(s)
        }
        if ok.isEmpty { return list }
        return ok.sorted { $0.score > $1.score }
    }
}
