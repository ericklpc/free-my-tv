import SwiftUI
import WebKit

/// A trailer in YouTube's own embedded player (no extraction). The embed wants an https page as its referrer, so
/// the HTML is loaded with the Pages site as its base, like the TVs' yt.html.
struct TrailerSheet: View {
    let keys: [String]
    @Environment(\.dismiss) private var dismiss
    @State private var i = 0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if keys.indices.contains(i) {
                YouTubeEmbed(key: keys[i]).ignoresSafeArea()
            }
            HStack(spacing: 12) {
                if keys.indices.contains(i), let u = URL(string: "https://www.youtube.com/watch?v=\(keys[i])") {
                    Link(destination: u) {
                        Label("YouTube", systemImage: "arrow.up.right").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 10).background(.ultraThinMaterial, in: Capsule())
                    }
                }
                if keys.count > 1 {
                    Button { i = (i + 1) % keys.count } label: {
                        Label("Outro trailer", systemImage: "arrow.triangle.2.circlepath").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 10).background(.ultraThinMaterial, in: Capsule())
                    }
                }
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.headline).frame(width: 40, height: 40).background(.ultraThinMaterial, in: Circle())
                }
            }
            .foregroundColor(.white)
            .padding(20)
        }
    }
}

struct YouTubeEmbed: UIViewRepresentable {
    let key: String

    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = []
        let w = WKWebView(frame: .zero, configuration: c)
        w.isOpaque = false
        w.backgroundColor = .black
        w.scrollView.isScrollEnabled = false
        return w
    }

    func updateUIView(_ w: WKWebView, context: Context) {
        guard context.coordinator.loaded != key else { return }
        context.coordinator.loaded = key
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body{margin:0;height:100%;background:#000}iframe{position:absolute;inset:0;width:100%;height:100%;border:0}</style></head>
        <body><iframe src="https://www.youtube.com/embed/\(key)?autoplay=1&playsinline=1&rel=0&modestbranding=1&hl=pt&cc_lang_pref=pt"
        allow="autoplay; encrypted-media; picture-in-picture; fullscreen" allowfullscreen></iframe></body></html>
        """
        let base = URL(string: Settings.picksURL)?.deletingLastPathComponent() ?? URL(string: "https://www.youtube.com")
        w.loadHTMLString(html, baseURL: base)
    }

    func makeCoordinator() -> Coord { Coord() }
    final class Coord { var loaded = "" }
}
