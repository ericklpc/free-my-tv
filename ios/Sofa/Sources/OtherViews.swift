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
    @AppStorage("binge") private var binge = true
    @AppStorage("notice") private var notice = 0
    @AppStorage("intro") private var intro = 0
    @AppStorage("seek") private var seek = 0
    @AppStorage("subLang") private var subLang = 0
    @AppStorage("subLang2") private var subLang2 = 0
    @AppStorage("subSize") private var subSize = 0
    @AppStorage("subBg") private var subBg = 0
    @AppStorage("picksURL") private var picksURL = "https://ericklpc.github.io/free-my-tv/picks.json"

    @State private var tmdbKey = ""
    @State private var tmdbState = TMDB.key == nil ? "" : "Chave salva"

    private var version: String {
        let i = Bundle.main.infoDictionary ?? [:]
        return "\(i["CFBundleShortVersionString"] as? String ?? "1.0") (\(i["CFBundleVersion"] as? String ?? "?")) · \(i["SofaCommit"] as? String ?? "")"
    }

    var body: some View {
        Form {
            Section("Reprodução") {
                Toggle("Assistir em sequência", isOn: $binge)
                Picker("Aviso do próximo episódio", selection: $notice) {
                    Text("20 s antes do fim").tag(0); Text("35 s antes do fim").tag(1); Text("10 s antes do fim").tag(2)
                }
                Picker("Abertura", selection: $intro) {
                    Text("Mostrar o botão Pular").tag(0); Text("Pular sozinho").tag(1); Text("Não pular").tag(2)
                }
                Picker("Pulo com dois toques", selection: $seek) {
                    Text("10 s").tag(0); Text("15 s").tag(1); Text("30 s").tag(2)
                }
                Picker("Qualidade máxima", selection: $maxRes) {
                    Text("Automática (até 1080p)").tag(0); Text("Até 4K").tag(1); Text("Até 720p").tag(2)
                }
                Picker("HDR", selection: $preferSdr) {
                    Text("HDR10 quando houver").tag(false); Text("Preferir SDR").tag(true)
                }
            }
            Section("Áudio") {
                Picker("Idioma preferido", selection: $ptAudio) {
                    Text("Original").tag(false); Text("Português").tag(true)
                }
            }
            Section {
                Picker("Idioma", selection: $subLang) {
                    Text("Português (Brasil)").tag(0); Text("Português").tag(1); Text("Inglês").tag(2); Text("Desligadas").tag(3)
                }
                Picker("Segundo idioma", selection: $subLang2) {
                    Text("Inglês").tag(0); Text("Português").tag(1); Text("Nenhum").tag(2)
                }
                Picker("Tamanho", selection: $subSize) {
                    Text("Médio").tag(0); Text("Grande").tag(1); Text("Pequeno").tag(2)
                }
                Picker("Fundo", selection: $subBg) {
                    Text("Contorno").tag(0); Text("Caixa escura").tag(1)
                }
            } header: { Text("Legendas") } footer: { Text("Tamanho e fundo valem a partir do próximo vídeo.") }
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
            Section {
                SecureField(TMDB.key == nil ? "Chave da API do TMDB" : "Chave salva (cole outra para trocar)", text: $tmdbKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                HStack {
                    Button("Salvar chave") {
                        let k = tmdbKey
                        tmdbState = "Testando…"
                        Task {
                            let ok = await TMDB.test(k)
                            tmdbState = ok ? "Chave salva" : "O TMDB recusou essa chave"
                            if ok { tmdbKey = ""; Meta.cache = [:] }
                        }
                    }.disabled(tmdbKey.trimmingCharacters(in: .whitespaces).isEmpty)
                    Spacer()
                    Text(tmdbState).foregroundStyle(.secondary).font(.footnote)
                }
                if TMDB.key != nil {
                    Button("Apagar chave", role: .destructive) { TMDB.key = nil; tmdbState = ""; Meta.cache = [:] }
                }
            } header: { Text("Textos em português") } footer: {
                Text("Com a sua chave do TMDB (grátis em themoviedb.org → Configurações → API), sinopses, elenco com fotos, nomes dos episódios e trailers vêm em português. Fica só no Keychain deste iPad.")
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
