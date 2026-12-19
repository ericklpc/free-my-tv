import Foundation
import MobileVLCKit

/// Demo mode, for the simulator in CI (no Stremio account there): `-SofaDemo login|home|detail|series|player|player2`.
/// It signs nothing in, seeds a Continue watching row, and plays public test videos as if an addon had sent them.
enum Demo {
    static let screen: String? = UserDefaults.standard.string(forKey: "SofaDemo")
    static var on: Bool { screen != nil }

    static let movie: Item = {
        var it = Item(id: "tt0816692", type: "movie", name: "Interstellar")
        it.why = "Porque você deu 5★ em Contato"
        return it
    }()
    static let series = Item(id: "tt0903747", type: "series", name: "Breaking Bad")

    static func log(_ s: String) { if on { print("[Sofa] " + s) } }

    /// What AIOStreams would answer, in its own format, for test files the CI serves on the simulator's host:
    /// two playable (H.264 + DD 5.1 with two audio tracks and a subtitle; HEVC + DTS), one the ranking leaves out.
    static var streams: [Stream] {
        let base = UserDefaults.standard.string(forKey: "SofaDemoVideo") ?? "http://127.0.0.1:8765/"
        let raw: [JSON] = [
            ["name": "[TB⚡] AIOStreams 1080p", "description": "Demo 1080p WEB-DL H264 DD 5.1 · 0.1 GB · 🇧🇷 PT-BR",
             "url": .string(base + "demo-h264-ac3.mkv"),
             "behaviorHints": ["filename": "Demo.2026.1080p.WEB-DL.DD5.1.H264-SOFA.mkv", "bingeGroup": "demo-1080"]],
            ["name": "[TB⚡] AIOStreams 4K", "description": "Demo 2160p BluRay HEVC DTS 5.1 · 0.2 GB",
             "url": .string(base + "demo-hevc-dts.mkv"),
             "behaviorHints": ["filename": "Demo.2026.2160p.BluRay.DTS.HEVC-SOFA.mkv", "bingeGroup": "demo-4k"]],
            ["name": "[TB] AIOStreams 4K", "description": "Demo 2160p REMUX DV TrueHD Atmos 7.1 · 60 GB",
             "url": .string(base + "nao-existe.mkv")],
        ]
        return raw.compactMap { Stream($0, addon: "AIOStreams (demo)") }
    }

    @MainActor static func start(_ model: AppModel) {
        guard let s = screen else { return }
        if s.hasPrefix("player") {
            VLCLibrary.shared().debugLogging = true
            VLCLibrary.shared().debugLoggingLevel = 3
        }
        model.library.seedDemo()
        if s == "player3" {
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let m = await Cinemeta.meta("series", series.id), let ep = m.1.first(where: { $0.season == 2 && $0.number == 3 }) else { return }
                model.play(m.0, episode: ep, episodes: m.1, streams: Ranking.rank(streams, Settings.caps), from: 45)
            }
        } else if s.hasPrefix("player") {
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                model.play(movie, streams: Ranking.rank(streams, Settings.caps), index: s == "player2" ? 1 : 0, from: 30)
            }
        }
    }

    static var path: [Item] {
        switch screen {
        case "detail", "detail-bottom": return [movie]
        case "series", "series-bottom": return [series]
        default: return []
        }
    }
}
