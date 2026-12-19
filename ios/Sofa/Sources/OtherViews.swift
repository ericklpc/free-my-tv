import SwiftUI

struct SearchView: View {
    @State private var query = ""
    @State private var movies: [Item] = []
    @State private var series: [Item] = []
    @State private var busy = false

    private let grid = [GridItem(.adaptive(minimum: 140, maximum: 170), spacing: 18)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if query.isEmpty {
                    Text("Busque filmes e séries pelo nome.").foregroundColor(Theme.dim).padding(.top, 40).frame(maxWidth: .infinity)
                } else if busy && movies.isEmpty && series.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                }
                section("Filmes", movies)
                section("Séries", series)
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 40)
        }
        .background(Theme.bg)
        .navigationTitle("Buscar")
        .searchable(text: $query, prompt: "Filmes e séries")
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { movies = []; series = []; return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            busy = true
            async let m = Cinemeta.catalog("movie", search: q)
            async let s = Cinemeta.catalog("series", search: q)
            let (mm, ss) = await (m, s)
            if Task.isCancelled { return }
            movies = mm; series = ss; busy = false
        }
        .navigationDestination(for: Item.self) { DetailView(item: $0) }
    }

    @ViewBuilder private func section(_ title: String, _ items: [Item]) -> some View {
        if !items.isEmpty {
            Text(title).font(.title3.bold())
            LazyVGrid(columns: grid, alignment: .leading, spacing: 20) {
                ForEach(items) { it in
                    NavigationLink(value: it) { PosterCard(item: it, width: 140) }.buttonStyle(CardButtonStyle())
                }
            }
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject var library: Library
    @State private var filter = 0

    private let grid = [GridItem(.adaptive(minimum: 140, maximum: 170), spacing: 18)]

    var body: some View {
        let items = library.savedItems.filter { filter == 0 || (filter == 1 ? !$0.isSeries : $0.isSeries) }
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Picker("", selection: $filter) {
                    Text("Tudo").tag(0); Text("Filmes").tag(1); Text("Séries").tag(2)
                }
                .pickerStyle(.segmented).frame(maxWidth: 360)
                if items.isEmpty {
                    Text(library.loaded ? "Nada salvo ainda. Use o + na página de um título." : "Carregando sua biblioteca…")
                        .foregroundColor(Theme.dim).padding(.top, 30)
                }
                LazyVGrid(columns: grid, alignment: .leading, spacing: 20) {
                    ForEach(items) { it in
                        NavigationLink(value: it) { PosterCard(item: it, width: 140) }.buttonStyle(CardButtonStyle())
                    }
                }
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 40)
        }
        .background(Theme.bg)
        .navigationTitle("Biblioteca")
        .navigationDestination(for: Item.self) { DetailView(item: $0) }
        .refreshable { await library.load() }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("maxRes") private var maxRes = 0
    @AppStorage("ptAudio") private var ptAudio = false
    @AppStorage("preferSdr") private var preferSdr = false
    @AppStorage("subsPt") private var subsPt = true
    @AppStorage("binge") private var binge = true
    @AppStorage("picksURL") private var picksURL = "https://ericklpc.github.io/free-my-tv/picks.json"

    private var version: String {
        let i = Bundle.main.infoDictionary ?? [:]
        return "\(i["CFBundleShortVersionString"] as? String ?? "1.0") (\(i["CFBundleVersion"] as? String ?? "?")) · \(i["SofaCommit"] as? String ?? "")"
    }

    var body: some View {
        Form {
            Section("Reprodução") {
                Picker("Qualidade", selection: $maxRes) {
                    Text("Automática (até 1080p)").tag(0)
                    Text("Até 4K").tag(1)
                    Text("Economizar dados (720p)").tag(2)
                }
                Toggle("Preferir áudio em português", isOn: $ptAudio)
                Toggle("Legenda em português automática", isOn: $subsPt)
                Toggle("Preferir SDR a HDR", isOn: $preferSdr)
                Toggle("Próximo episódio automático", isOn: $binge)
            }
            Section("Addons da sua conta") {
                if model.addons.isEmpty { Text("Carregando…").foregroundColor(Theme.dim) }
                ForEach(model.addons) { a in
                    HStack {
                        Text(a.name)
                        Spacer()
                        Text(a.isCinemeta ? "catálogo" : a.serves("stream", type: "movie", id: "tt0") ? "fontes" : "catálogo")
                            .font(.caption).foregroundColor(Theme.faint)
                    }
                }
                Text("Para mudar os addons, use o Stremio: o Sofá lê os mesmos da sua conta.").font(.footnote).foregroundColor(Theme.faint)
            }
            Section("Curadoria") {
                LabeledContent("Semana", value: model.picksWeek.isEmpty ? "ainda não carregou" : model.picksWeek.split(separator: "-").reversed().joined(separator: "/"))
                TextField("Endereço do picks.json", text: $picksURL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().font(.footnote)
                if model.deckCount > 1 { Button("Outra curadoria") { model.nextDeck() } }
            }
            Section("Conta") {
                Button("Sair do Stremio", role: .destructive) { model.signOut() }
            }
            Section("Sobre") {
                LabeledContent("Versão", value: version)
            }
        }
        .navigationTitle("Ajustes")
    }
}
