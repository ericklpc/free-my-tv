import SwiftUI

struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var library: Library

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                HeroCarousel(heroes: model.hero)
                if !library.resume.isEmpty {
                    Shelf(title: "Continuar assistindo") {
                        ForEach(library.resume) { r in ResumeCard(resume: r) }
                    }
                }
                if let p = model.picksRow { RowView(row: p, subtitle: picksSubtitle) }
                ForEach(model.rows) { RowView(row: $0) }
                if model.deckCount > 1 {
                    Button { withAnimation { model.nextDeck() } } label: {
                        Label("Outra curadoria", systemImage: "shuffle")
                            .font(.headline).padding(.horizontal, 22).padding(.vertical, 12)
                            .background(.white.opacity(0.1), in: Capsule())
                    }
                    .frame(maxWidth: .infinity)
                }
                if model.hero.isEmpty && model.rows.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 200)
                }
            }
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
        .background(Theme.bg)
        .refreshable { await model.refresh() }
        .navigationDestination(for: Item.self) { DetailView(item: $0) }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var picksSubtitle: String? {
        let w = model.picksWeek.split(separator: "-")
        return w.count == 3 ? "Curadoria de \(w[2])/\(w[1])" : nil
    }
}

// MARK: - Hero

struct HeroCarousel: View {
    let heroes: [Hero]
    @State private var page = 0
    private let timer = Timer.publish(every: 9, on: .main, in: .common).autoconnect()

    var body: some View {
        GeometryReader { g in
            TabView(selection: $page) {
                ForEach(Array(heroes.enumerated()), id: \.element.id) { i, h in
                    HeroPage(hero: h, size: g.size).tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: heroes.count > 1 ? .always : .never))
        }
        .frame(height: heroHeight)
        .onReceive(timer) { _ in
            guard heroes.count > 1 else { return }
            withAnimation(.easeInOut(duration: 0.6)) { page = (page + 1) % heroes.count }
        }
        .onChange(of: heroes.count) { _ in page = 0 }
    }

    private var heroHeight: CGFloat {
        let s = UIScreen.main.bounds
        return max(420, min(s.height * 0.68, s.width * 0.62))
    }
}

struct HeroPage: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var library: Library
    let hero: Hero
    let size: CGSize

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Art(url: hero.item.wide)
                .frame(width: size.width, height: size.height)
                .clipped()
            LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: Theme.bg.opacity(0.75), location: 0.72), .init(color: Theme.bg, location: 1)],
                           startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [Theme.bg.opacity(0.7), .clear], startPoint: .leading, endPoint: .center)
            VStack(alignment: .leading, spacing: 12) {
                Text(hero.kicker.uppercased()).font(.caption.weight(.bold)).tracking(1.2).foregroundColor(Theme.dim)
                TitleLogo(item: hero.item, height: 96)
                if !hero.why.isEmpty {
                    Text(hero.why).font(.subheadline).foregroundColor(.white.opacity(0.85)).lineLimit(2).frame(maxWidth: 560, alignment: .leading)
                }
                HStack(spacing: 12) {
                    Button {
                        if let r = hero.resume {
                            Task { await resume(r) }
                        } else {
                            Task { await playDefault() }
                        }
                    } label: {
                        Label(hero.resume == nil ? "Assistir" : "Continuar", systemImage: "play.fill")
                            .font(.headline).padding(.horizontal, 26).padding(.vertical, 13)
                            .background(.white, in: Capsule()).foregroundColor(.black)
                    }
                    NavigationLink(value: hero.item) {
                        Label("Detalhes", systemImage: "info.circle")
                            .font(.headline).padding(.horizontal, 22).padding(.vertical, 13)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 46)
        }
    }

    private func resume(_ r: Library.Resume) async {
        if r.season > 0, let m = await Cinemeta.meta("series", r.id), let ep = m.1.first(where: { $0.id == r.videoId }) {
            model.play(m.0, episode: ep, episodes: m.1)
        } else {
            model.play(r.item)
        }
    }

    private func playDefault() async {
        if hero.item.isSeries, let m = await Cinemeta.meta("series", hero.item.id) {
            let ep = library.currentVideo(hero.item.id).flatMap { v in m.1.first { $0.id == v } } ?? m.1.first
            model.play(hero.item, episode: ep, episodes: m.1)
        } else {
            model.play(hero.item)
        }
    }
}

/// The title's logo (Metahub), or its name when there's none.
struct TitleLogo: View {
    let item: Item
    let height: CGFloat
    @State private var failed = false

    var body: some View {
        if let u = item.logoURL, !failed {
            AsyncImage(url: u) { phase in
                switch phase {
                case .success(let img): img.resizable().scaledToFit().frame(maxWidth: 440, maxHeight: height, alignment: .leading)
                case .failure: name.onAppear { failed = true }
                default: Color.clear.frame(width: 300, height: height)
                }
            }
        } else {
            name
        }
    }

    private var name: some View {
        Text(item.name).font(.system(size: 44, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.6)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: 560, alignment: .leading)
            .shadow(color: .black.opacity(0.4), radius: 8)
    }
}

// MARK: - Rows and cards

struct Shelf<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(.title3.weight(.bold))
                if let s = subtitle { Text(s).font(.subheadline).foregroundColor(Theme.faint) }
            }
            .padding(.horizontal, 40)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) { content() }
                    .padding(.horizontal, 40)
            }
        }
    }
}

struct RowView: View {
    @EnvironmentObject var model: AppModel
    let row: Row
    var subtitle: String? = nil

    var body: some View {
        Shelf(title: row.title, subtitle: subtitle) {
            ForEach(row.items) { it in
                NavigationLink(value: it) {
                    if row.style == .wide { WideCard(item: it) } else { PosterCard(item: it) }
                }
                .buttonStyle(CardButtonStyle())
                .simultaneousGesture(TapGesture().onEnded { model.used(row.key) })
            }
        }
    }
}

/// Filmes and Séries: the same home, for one kind (the TVs' side menu has both).
struct BrowseView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var library: Library
    let type: String

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                HeroCarousel(heroes: model.heroes(type))
                let resume = library.resume.filter { $0.item.type == type }
                if !resume.isEmpty {
                    Shelf(title: "Continuar assistindo") { ForEach(resume) { ResumeCard(resume: $0) } }
                }
                ForEach(model.typeRows[type] ?? []) { RowView(row: $0) }
                if model.typeRows[type] == nil { ProgressView().frame(maxWidth: .infinity).padding(.top, 120) }
            }
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
        .background(Theme.bg)
        .task { await model.loadType(type) }
        .navigationDestination(for: Item.self) { DetailView(item: $0) }
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct Art: View {
    let url: URL?
    var body: some View {
        AsyncImage(url: url, transaction: Transaction(animation: .easeIn(duration: 0.25))) { phase in
            if let img = phase.image { img.resizable().scaledToFill() } else { Theme.card }
        }
    }
}

struct PosterCard: View {
    let item: Item
    var width: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Art(url: item.poster)
                .frame(width: width, height: width * 1.5)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.35), radius: 6, y: 4)
            if !item.why.isEmpty {
                Text(item.why).font(.caption2).foregroundColor(Theme.dim).lineLimit(2).frame(width: width, alignment: .leading)
            }
        }
        .foregroundColor(.white)
    }
}

struct WideCard: View {
    let item: Item
    var width: CGFloat = 280

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Art(url: item.wide)
                .frame(width: width, height: width * 9 / 16)
                .overlay(alignment: .bottomLeading) {
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) {
                    Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(1).padding(10)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.35), radius: 6, y: 4)
        }
        .foregroundColor(.white)
    }
}

struct ResumeCard: View {
    @EnvironmentObject var model: AppModel
    let resume: Library.Resume
    @State private var art: Item?
    private let width: CGFloat = 300

    var body: some View {
        Button {
            Task {
                if resume.season > 0, let m = await Cinemeta.meta("series", resume.id), let ep = m.1.first(where: { $0.id == resume.videoId }) {
                    model.play(art ?? m.0, episode: ep, episodes: m.1)
                } else {
                    model.play(art ?? resume.item)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                Art(url: (art ?? resume.item).wide)
                    .frame(width: width, height: width * 9 / 16)
                    .overlay(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 6) {
                            Spacer()
                            ProgressBar(value: resume.progress).frame(height: 4)
                        }
                        .padding(10)
                        .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom))
                    }
                    .overlay { Image(systemName: "play.fill").font(.title).opacity(0.85) }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(resume.item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(resume.leftText).font(.caption).foregroundColor(Theme.dim)
            }
            .frame(width: width, alignment: .leading)
            .foregroundColor(.white)
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu {
            NavigationLink(value: art ?? resume.item) { Label("Detalhes", systemImage: "info.circle") }
        }
        .task {
            if art == nil, let m = await Cinemeta.meta(resume.item.type, resume.id) { art = m.0 }
        }
    }
}

struct ProgressBar: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(.white).frame(width: g.size.width * max(0.02, min(1, value)))
            }
        }
    }
}
