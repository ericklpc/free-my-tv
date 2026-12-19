import SwiftUI

struct DetailView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var library: Library
    let item: Item

    @State private var full: Item?
    @State private var episodes: [Episode] = []
    @State private var season = 1
    @State private var streams: [Stream] = []
    @State private var resolving = false
    @State private var resolvedFor = ""
    @State private var showSources = false

    private var it: Item { full ?? item }
    private var seasons: [Int] { Array(Set(episodes.map { $0.season })).sorted() }
    private var current: Episode? {
        if let v = library.currentVideo(item.id), let e = episodes.first(where: { $0.id == v }) { return e }
        return episodes.first
    }
    private var videoId: String { current?.id ?? item.id }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                VStack(alignment: .leading, spacing: 18) {
                    if !it.desc.isEmpty {
                        Text(it.desc).font(.body).foregroundColor(.white.opacity(0.85)).frame(maxWidth: 720, alignment: .leading)
                    }
                    if it.isSeries && !episodes.isEmpty { episodesSection }
                }
                .padding(.horizontal, 40)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
        }
        .ignoresSafeArea(edges: .top)
        .background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task { await load() }
        .sheet(isPresented: $showSources) {
            SourcesSheet(streams: streams, loading: resolving) { i in
                showSources = false
                model.play(it, episode: it.isSeries ? current : nil, episodes: episodes, streams: streams, index: i)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            Art(url: it.wide)
                .frame(height: 520)
                .frame(maxWidth: .infinity)
                .clipped()
            LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: Theme.bg.opacity(0.8), location: 0.75), .init(color: Theme.bg, location: 1)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 12) {
                TitleLogo(item: it, height: 110)
                if !it.metaLine.isEmpty { Text(it.metaLine).font(.subheadline).foregroundColor(Theme.dim) }
                if !item.why.isEmpty {
                    Label(item.why, systemImage: "sparkles").font(.subheadline).foregroundColor(.white.opacity(0.9)).lineLimit(3)
                        .frame(maxWidth: 640, alignment: .leading)
                }
                buttons.padding(.top, 6)
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 20)
        }
        .frame(height: 520)
    }

    private var playLabel: String {
        let start = library.startAt(videoId: videoId, itemId: item.id)
        if it.isSeries, let e = current { return (start > 0 ? "Continuar " : "Assistir ") + "T\(e.season) E\(e.number)" }
        return start > 0 ? "Continuar" : "Assistir"
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            Button {
                model.play(it, episode: it.isSeries ? current : nil, episodes: episodes, streams: resolvedFor == videoId ? streams : [])
            } label: {
                Label(playLabel, systemImage: "play.fill")
                    .font(.headline).padding(.horizontal, 26).padding(.vertical, 13)
                    .background(.white, in: Capsule()).foregroundColor(.black)
            }
            .disabled(it.isSeries && episodes.isEmpty)
            circleButton(library.saved(item.id) ? "checkmark" : "plus", "Biblioteca") { library.toggleSaved(it) }
            if !it.isSeries {
                circleButton(library.watched(item.id) ? "eye.fill" : "eye", "Visto") { library.toggleWatched(it) }
            }
            circleButton("list.bullet", "Fontes") {
                if resolvedFor != videoId { Task { await resolve() } }
                showSources = true
            }
        }
    }

    private func circleButton(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.headline).frame(width: 48, height: 48)
                .background(.ultraThinMaterial, in: Circle())
        }
        .accessibilityLabel(label)
    }

    // MARK: - Episodes

    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(seasons, id: \.self) { s in
                        Button("Temporada \(s)") { season = s }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .background(season == s ? Color.white : Color.white.opacity(0.1), in: Capsule())
                            .foregroundColor(season == s ? .black : .white)
                    }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(episodes.filter { $0.season == season }) { e in
                        Button { model.play(it, episode: e, episodes: episodes) } label: { EpisodeCard(episode: e, active: e.id == current?.id) }
                            .buttonStyle(CardButtonStyle())
                    }
                }
            }
        }
    }

    // MARK: - Data

    private func load() async {
        if full == nil, let m = await Cinemeta.meta(item.type, item.id) {
            var merged = m.0
            // The picks come in Portuguese: keep their title and text.
            if !item.why.isEmpty || !item.desc.isEmpty {
                if !item.desc.isEmpty { merged.desc = item.desc }
                merged.why = item.why
                if !item.genres.isEmpty { merged.genres = item.genres }
            }
            full = merged
            episodes = m.1
            if let c = current { season = c.season }
        }
        await resolve()
    }

    /// Resolves the streams while the page is open, so Play starts at once (the TVs do the same on focus).
    private func resolve() async {
        let vid = videoId
        guard resolvedFor != vid, !resolving, !(it.isSeries && episodes.isEmpty) else { return }
        resolving = true
        let list = await model.streams(type: it.isSeries ? "series" : "movie", videoId: vid)
        streams = list
        resolvedFor = vid
        resolving = false
    }
}

struct EpisodeCard: View {
    @EnvironmentObject var library: Library
    let episode: Episode
    let active: Bool
    private let width: CGFloat = 280

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Art(url: episode.thumbnail)
                .frame(width: width, height: width * 9 / 16)
                .overlay(alignment: .bottom) {
                    if let p = Positions.progress(episode.id) {
                        ProgressBar(value: p).frame(height: 4).padding(8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.white.opacity(active ? 0.9 : 0), lineWidth: 2))
            Text("\(episode.number). \(episode.title)").font(.subheadline.weight(.semibold)).lineLimit(1)
            if !episode.overview.isEmpty {
                Text(episode.overview).font(.caption).foregroundColor(Theme.dim).lineLimit(3)
            }
        }
        .frame(width: width, alignment: .leading)
        .foregroundColor(.white)
    }
}

struct SourcesSheet: View {
    let streams: [Stream]
    let loading: Bool
    let pick: (Int) -> Void

    var body: some View {
        NavigationStack {
            List {
                if loading && streams.isEmpty {
                    HStack { ProgressView(); Text("Procurando nos seus addons…").foregroundColor(Theme.dim) }
                } else if streams.isEmpty {
                    Text("Nenhuma fonte encontrada. Confira os addons de stream na sua conta do Stremio.").foregroundColor(Theme.dim)
                }
                ForEach(Array(streams.enumerated()), id: \.element.id) { i, s in
                    Button { pick(i) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(s.label).font(.body.weight(.semibold))
                                if i == 0 { Text("MELHOR").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2).background(.green.opacity(0.3), in: Capsule()) }
                            }
                            Text(s.detail).font(.caption).foregroundColor(Theme.dim)
                            if !s.filename.isEmpty { Text(s.filename).font(.caption2).foregroundColor(Theme.faint).lineLimit(1) }
                        }
                        .foregroundColor(.white)
                    }
                }
            }
            .navigationTitle("Fontes")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }
}
