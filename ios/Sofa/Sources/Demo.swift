import Foundation
import UIKit

/// Demo mode, for the simulator in CI (no Stremio account there): `-SofaDemo login|home|detail|series|player`.
/// It signs nothing in, seeds a Continue watching row, and plays public test videos as if an addon had sent them.
enum Demo {
    static let screen: String? = UserDefaults.standard.string(forKey: "SofaDemo")
    static var on: Bool { screen != nil }
    static var landscape: Bool { UserDefaults.standard.bool(forKey: "SofaLandscape") }

    static let movie: Item = {
        var it = Item(id: "tt0816692", type: "movie", name: "Interstellar")
        it.why = "Porque você deu 5★ em Contato"
        return it
    }()
    static let series = Item(id: "tt0903747", type: "series", name: "Breaking Bad")

    static func log(_ s: String) { if on { print("[Sofa] " + s) } }

    /// What AIOStreams would answer, in its own format: two playable, one left out by the ranking.
    static var streams: [Stream] {
        let raw: [JSON] = [
            ["name": "[TB⚡] AIOStreams 1080p", "description": "Big Buck Bunny 1080p WEB-DL AVC AAC 2.0 · 0.3 GB · 🇧🇷 PT-BR",
             "url": "https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/BigBuckBunny.mp4",
             "behaviorHints": ["filename": "Big.Buck.Bunny.2008.1080p.WEB-DL.AAC2.0.H264-DEMO.mp4", "bingeGroup": "demo-1080"]],
            ["name": "[TB⚡] AIOStreams 4K", "description": "Sintel 2160p BluRay HEVC DD+ 5.1 · 1.1 GB",
             "url": "https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/Sintel.mp4",
             "behaviorHints": ["filename": "Sintel.2010.2160p.BluRay.DDP5.1.HEVC-DEMO.mkv", "bingeGroup": "demo-4k"]],
            ["name": "[TB] AIOStreams 4K", "description": "Tears of Steel 2160p REMUX DV TrueHD Atmos 7.1 · 60 GB",
             "url": "https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/TearsOfSteel.mp4"],
        ]
        return raw.compactMap { Stream($0, addon: "AIOStreams (demo)") }
    }

    @MainActor static func start(_ model: AppModel) {
        guard let s = screen else { return }
        if landscape {
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { e in log("rotate: \(e)") }
            }
        }
        model.library.seedDemo()
        if s == "player" {
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                model.play(movie, streams: Ranking.rank(streams, Settings.caps), from: 30)
            }
        }
    }

    static var path: [Item] {
        switch screen {
        case "detail": return [movie]
        case "series": return [series]
        default: return []
        }
    }
}
