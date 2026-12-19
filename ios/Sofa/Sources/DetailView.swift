import SwiftUI

/// A title's page, laid out like the Apple TV app's: the art full-bleed with the logo, the buttons and the synopsis
/// over it, then episodes, related titles, cast and crew, and the facts.
struct DetailView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var library: Library
    let item: Item

    @State private var details: Details?
    @State private var season = 1
    @State private var streams: [Stream] = []
    @State private var resolving = false
    @State private var resolvedFor = ""
    @State private var showSources = false
    @State private var showTrailer = false
    @State private var showAbout = false
    @State private var related: [Item] = []

    private var it: Item {
        guard var d = details?.item else { return item }
        if !item.why.isEmpty { d.why = item.why }
        // The picks come in Portuguese already: their text wins when the addon had none.
        if details?.ptSource.isEmpty ?? true {
            if !item.name.isEmpty && !item.why.isEmpty { d.name = item.name }
            if !item.desc.isEmpty { d.desc = item.desc }
            if !item.genres.isEmpty { d.genres = item.genres }
        }
        if d.tmdb == nil { d.tmdb = item.tmdb }
        return d
    }
    private var episodes: [Episode] { details?.episodes ?? [] }
    private var seasons: [Int] { Array(Set(episodes.map { $0.season })).sorted() }
    private var current: Episode? {
        if let v = library.currentVideo(item.id), let e = episodes.first(where: { $0.id == v }) { return e }
        return episodes.first
    }
    private var videoId: String { current?.id ?? item.id }

    var body: some View {
        GeometryReader { g in
            let wide = g.size.width > g.size.height
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 34) {
                    hero(width: g.size.width, height: wide ? min(g.size.height * 0.82, 820) : min(g.size.height * 0.62, 900), wide: wide)
                    if it.isSeries && !episodes.isEmpty { episodesSection }
                    if !related.isEmpty {
                        Shelf(title: "Relacionados") {
                            ForEach(related) { r in
                                NavigationLink(value: r) { WideCard(item: r) }.buttonStyle(CardButtonStyle())
                            }
                        }
                    }
                    if let p = details?.people, !p.isEmpty { peopleSection(p) }
                    infoSection.id("info")
                }
                .padding(.bottom, 50)
            }
            .ignoresSafeArea(edges: .top)
            .task {
                guard Demo.screen?.hasSuffix("bottom") == true else { return }
                // Again as the rows below load and push the bottom down.
                for _ in 0..<4 {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    withAnimation { proxy.scrollTo("info", anchor: .bottom) }
                }
            }
            }
        }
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
        .fullScreenCover(isPresented: $showTrailer) { TrailerSheet(keys: details?.trailers ?? []) }
        .sheet(isPresented: $showAbout) { aboutSheet }
    }

    // MARK: - Hero

    private func hero(width: CGFloat, height: CGFloat, wide: Bool) -> some View {
        ZStack(alignment: .bottomLeading) {
            Art(url: it.wide)
                .frame(width: width, height: height)
                .clipped()
            LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: Theme.bg.opacity(0.85), location: 0.8), .init(color: Theme.bg, location: 1)],
                           startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [Theme.bg.opacity(0.75), .clear], startPoint: .leading, endPoint: UnitPoint(x: 0.6, y: 0.5))
            if wide {
                HStack(alignment: .bottom, spacing: 50) {
                    leftColumn.frame(maxWidth: 560, alignment: .leading)
                    Spacer(minLength: 0)
                    synopsis.frame(maxWidth: 420, alignment: .leading)
                }
                .padding(.horizontal, 48).padding(.bottom, 36)
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    leftColumn
                    synopsis
                }
                .padding(.horizontal, 40).padding(.bottom, 30)
            }
        }
        .frame(width: width, height: height)
    }

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            TitleLogo(item: it, height: 130)
            metaBadges
            if !it.why.isEmpty {
                Label(it.why, systemImage: "sparkles").font(.subheadline).foregroundColor(.white.opacity(0.9)).lineLimit(2)
            }
            buttons.padding(.top, 4)
            pickLine
        }
    }

    private var metaBadges: some View {
        HStack(spacing: 8) {
            if !it.genres.isEmpty { Text(it.genres.prefix(2).joined(separator: ", ")) }
            if !it.year.isEmpty { dot; Text(it.year) }
            if !it.runtime.isEmpty { dot; Text(it.runtime) }
            if !it.rating.isEmpty {
                dot
                Text("IMDb " + it.rating).font(.caption.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.dim, lineWidth: 1))
            }
        }
        .font(.subheadline.weight(.medium)).foregroundColor(Theme.dim)
    }
    private var dot: some View { Text("·") }

    private var synopsis: some View {
        Button { showAbout = true } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(it.desc).font(.callout).foregroundColor(.white.opacity(0.88)).lineLimit(4).multilineTextAlignment(.leading)
                if it.desc.count > 180 { Text("MAIS").font(.caption.weight(.heavy)).foregroundColor(.white) }
            }
        }
        .buttonStyle(.plain)
        .opacity(it.desc.isEmpty ? 0 : 1)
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
                    .font(.headline).frame(minWidth: 190).padding(.horizontal, 22).padding(.vertical, 14)
                    .background(.white, in: Capsule()).foregroundColor(.black)
            }
            .disabled(it.isSeries && episodes.isEmpty)
            if let t = details?.trailers, !t.isEmpty {
                Button { showTrailer = true } label: {
                    Label("Trailer", systemImage: "film").font(.headline).padding(.horizontal, 20).padding(.vertical, 14)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
            Button { library.toggleSaved(it) } label: {
                Image(systemName: library.saved(item.id) ? "checkmark" : "plus").font(.headline).frame(width: 50, height: 50)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("Biblioteca")
            Menu {
                Button { if resolvedFor != videoId { Task { await resolve() } }; showSources = true } label: { Label("Fontes", systemImage: "rectangle.stack") }
                if !it.isSeries {
                    Button { library.toggleWatched(it) } label: {
                        Label(library.watched(item.id) ? "Desmarcar visto" : "Marcar como visto", systemImage: "eye")
                    }
                }
                Button { library.toggleSaved(it) } label: {
                    Label(library.saved(item.id) ? "Tirar da biblioteca" : "Salvar na biblioteca", systemImage: "plus")
                }
            } label: {
                Image(systemName: "ellipsis").font(.headline).frame(width: 50, height: 50).background(.ultraThinMaterial, in: Circle())
            }
        }
        .foregroundColor(.white)
    }

    /// What will play, chosen ahead, like the TVs' line under the buttons.
    private var pickLine: some View {
        Group {
            if resolving && resolvedFor != videoId {
                Text("Escolhendo a melhor fonte…")
            } else if resolvedFor == videoId, let s = streams.first {
                Text("Vai tocar: \(s.label)\(s.cached ? " · ⚡" : "") · \(streams.count) \(streams.count == 1 ? "fonte" : "fontes")")
            } else if resolvedFor == videoId {
                Text("Nenhuma fonte nos seus addons")
            }
        }
        .font(.caption).foregroundColor(Theme.faint)
    }

    // MARK: - Episodes

    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Menu {
                ForEach(seasons, id: \.self) { s in Button("Temporada \(s)") { season = s } }
            } label: {
                HStack(spacing: 6) {
                    Text("Temporada \(season)").font(.title3.weight(.bold))
                    Image(systemName: "chevron.down").font(.subheadline.weight(.bold))
                }
                .foregroundColor(.white)
            }
            .padding(.horizontal, 40)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(episodes.filter { $0.season == season }) { e in
                            Button { model.play(it, episode: e, episodes: episodes) } label: { EpisodeCard(episode: e, active: e.id == current?.id) }
                                .buttonStyle(CardButtonStyle())
                                .contextMenu {
                                    Button { model.play(it, episode: e, episodes: episodes, from: 0) } label: { Label("Assistir do começo", systemImage: "play") }
                                    Button { library.markEpisodeSeen(it, e, next: next(after: e)) } label: { Label("Marcar como visto", systemImage: "eye") }
                                }
                                .id(e.id)
                        }
                    }
                    .padding(.horizontal, 40)
                }
                .onAppear { if let c = current { proxy.scrollTo(c.id, anchor: .leading) } }
            }
        }
    }

    private func next(after e: Episode) -> Episode? {
        guard let i = episodes.firstIndex(of: e), i + 1 < episodes.count else { return nil }
        return episodes[i + 1]
    }

    // MARK: - Cast and info

    private func peopleSection(_ people: [Person]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Elenco e equipe").font(.title3.weight(.bold)).padding(.horizontal, 40)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 22) {
                    ForEach(people) { p in
                        VStack(spacing: 8) {
                            ZStack {
                                Circle().fill(Theme.card)
                                Text(initials(p.name)).font(.title2.weight(.semibold)).foregroundColor(Theme.dim)
                                if let u = p.photo {
                                    AsyncImage(url: u) { ph in if let i = ph.image { i.resizable().scaledToFill() } else { Color.clear } }
                                }
                            }
                            .frame(width: 104, height: 104).clipShape(Circle())
                            Text(p.name).font(.footnote.weight(.semibold)).lineLimit(1)
                            if !p.role.isEmpty { Text(p.role).font(.caption2).foregroundColor(Theme.dim).lineLimit(1) }
                        }
                        .frame(width: 118)
                    }
                }
                .padding(.horizontal, 40)
            }
        }
    }

    private func initials(_ n: String) -> String { n.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined() }

    private var infoSection: some View {
        let info = details?.info ?? []
        return VStack(alignment: .leading, spacing: 14) {
            if !info.isEmpty {
                Text("Informações").font(.title3.weight(.bold))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), alignment: .topLeading)], alignment: .leading, spacing: 16) {
                    ForEach(info, id: \.0) { pair in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(pair.0.uppercased()).font(.caption2.weight(.bold)).foregroundColor(Theme.faint)
                            Text(pair.1).font(.subheadline).foregroundColor(.white.opacity(0.85))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 40)
    }

    private var aboutSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(it.desc).font(.body)
                    if !it.why.isEmpty { Label(it.why, systemImage: "sparkles").font(.callout).foregroundColor(Theme.dim) }
                }
                .padding(24)
            }
            .navigationTitle(it.name)
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Data

    private func load() async {
        if details == nil {
            details = await Meta.details(item.type, item.id, addons: model.addons)
            if let c = current { season = c.season }
        }
        async let r: Void = resolve()
        if related.isEmpty, let g = it.genres.first {
            let list = await Cinemeta.catalog(it.type, "top", genre: Genres.en(g))
            related = Array(list.filter { $0.id != item.id }.prefix(15))
        }
        _ = await r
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
    let episode: Episode
    let active: Bool
    private let width: CGFloat = 300

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Art(url: episode.thumbnail)
                .frame(width: width, height: width * 9 / 16)
                .overlay(alignment: .bottom) {
                    if let p = Positions.progress(episode.id) {
                        ProgressBar(value: p).frame(height: 4).padding(10)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.white.opacity(active ? 0.9 : 0), lineWidth: 2))
            Text("EPISÓDIO \(episode.number)").font(.caption2.weight(.bold)).foregroundColor(Theme.faint)
            Text(episode.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            if !episode.overview.isEmpty {
                Text(episode.overview).font(.caption).foregroundColor(Theme.dim).lineLimit(3)
            }
            if let r = episode.released, r > Date() {
                Text("Estreia em " + r.formatted(.dateTime.day().month(.abbreviated))).font(.caption2).foregroundColor(Theme.faint)
            }
        }
        .frame(width: width, alignment: .leading)
        .foregroundColor(.white)
    }
}

struct SourcesSheet: View {
    let streams: [Stream]
    let loading: Bool
    var current: Int? = nil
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
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(s.label).font(.body.weight(.semibold))
                                    if i == 0 { Text("MELHOR").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2).background(.green.opacity(0.3), in: Capsule()) }
                                }
                                Text(s.detail).font(.caption).foregroundColor(Theme.dim)
                                if !s.filename.isEmpty { Text(s.filename).font(.caption2).foregroundColor(Theme.faint).lineLimit(1) }
                            }
                            Spacer()
                            if i == current { Image(systemName: "checkmark").foregroundColor(.white) }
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
