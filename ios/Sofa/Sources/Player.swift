import SwiftUI
import MobileVLCKit

/// VLC under SwiftUI. Polls the player twice a second instead of using its delegate: simpler, and it's all the UI needs.
@MainActor
final class PlayerController: ObservableObject {
    let vlc = VLCMediaPlayer(options: Settings.vlcOptions)
    @Published var time: Double = 0
    @Published var length: Double = 0
    @Published var playing = false
    @Published var buffering = true
    @Published var ended = false
    @Published var failed = false
    @Published var audioTracks: [(Int32, String)] = []
    @Published var subTracks: [(Int32, String)] = []
    @Published var audioTrack: Int32 = -1
    @Published var subTrack: Int32 = -1
    private var addedLabels: [String] = []

    private var timer: Timer?
    private var openedAt = Date()
    private var lastTime: Double = 0
    private var tracksRead = false
    var onTracks: (() -> Void)?

    func open(_ url: URL, at start: Double) {
        stop()
        let m = VLCMedia(url: url)
        m.addOption(":network-caching=2500")
        m.addOption(":http-reconnect")
        if start > 5 { m.addOption(":start-time=\(Int(start))") }
        vlc.media = m
        time = start; length = 0; ended = false; failed = false; buffering = true; tracksRead = false
        audioTracks = []; subTracks = []; addedLabels = []
        openedAt = Date()
        vlc.play()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        let t = Double(vlc.time.intValue) / 1000
        let len = Double(vlc.media?.length.intValue ?? 0) / 1000
        if len > 0 { length = len }
        if t > 0 { time = t }
        playing = vlc.isPlaying
        switch vlc.state {
        case .error: failed = true
        case .ended: ended = true
        case .buffering, .opening: buffering = t == lastTime
        default: buffering = false
        }
        // Nothing after 25 s: this source is stuck, try the next one.
        if t <= 0 && Date().timeIntervalSince(openedAt) > 25 && !failed { failed = true }
        lastTime = t
        if !tracksRead && t > 0 {
            tracksRead = true
            readTracks()
            onTracks?()
        }
    }

    func readTracks() {
        func pairs(_ idx: [Any]?, _ names: [Any]?) -> [(Int32, String)] {
            let i = (idx ?? []).compactMap { ($0 as? NSNumber)?.int32Value }
            let n = (names ?? []).map { "\($0)" }
            return zip(i, n).map { ($0, $1) }
        }
        audioTracks = pairs(vlc.audioTrackIndexes, vlc.audioTrackNames).filter { $0.0 >= 0 }
        // Subtitles added from OpenSubtitles come last, as bare "Track N", in the order they were added: name them.
        var subs = pairs(vlc.videoSubTitlesIndexes, vlc.videoSubTitlesNames)
        let bare = subs.indices.filter { subs[$0].0 >= 0 && !subs[$0].1.contains("[") }
        for (k, i) in bare.suffix(addedLabels.count).enumerated() { subs[i].1 = addedLabels[k] }
        subTracks = subs
        audioTrack = vlc.currentAudioTrackIndex
        subTrack = vlc.currentVideoSubTitleIndex
    }

    func setAudio(_ i: Int32) { vlc.currentAudioTrackIndex = i; audioTrack = i }
    func setSub(_ i: Int32) { vlc.currentVideoSubTitleIndex = i; subTrack = i }
    func addSubtitle(_ url: URL, label: String, select: Bool) {
        addedLabels.append(label)
        vlc.addPlaybackSlave(url, type: .subtitle, enforce: select)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.readTracks() }
    }

    func toggle() { vlc.isPlaying ? vlc.pause() : vlc.play(); playing.toggle() }
    func pause() { if vlc.isPlaying { vlc.pause() }; playing = false }
    func seek(to s: Double) {
        let t = max(0, length > 0 ? min(s, length - 2) : s)
        vlc.time = VLCTime(int: Int32(t * 1000))
        time = t
    }
    func jump(_ d: Double) { seek(to: time + d) }

    func stop() {
        timer?.invalidate(); timer = nil
        if vlc.media != nil { vlc.stop() }
    }
}

/// The drawable VLC paints on. It takes no touches: the player's own tap layer sits above it.
struct VLCSurface: UIViewRepresentable {
    let player: VLCMediaPlayer
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .black
        v.isUserInteractionEnabled = false
        player.drawable = v
        return v
    }
    func updateUIView(_ v: UIView, context: Context) {}
}

/// Intros, recaps and credits from TheIntroDB (free, by TMDB id), as on the TVs.
struct Segments {
    struct Skip { let from: Double; let to: Double; let label: String }
    var skips: [Skip] = []
    var credits: Double = 0

    static func load(tmdb: Int?, season: Int, episode: Int) async -> Segments? {
        if Demo.on && season > 0 { return Segments(skips: [Skip(from: 40, to: 100, label: "Pular abertura")], credits: 0) }
        guard let t = tmdb, season > 0,
              let o = await Net.get("https://api.theintrodb.org/v4/media?tmdb_id=\(t)&season=\(season)&episode=\(episode)", timeout: 10) else { return nil }
        var out = Segments()
        func add(_ list: JSON, _ label: String) {
            for x in list.array {
                let a = (x["start_ms"].double ?? 0) / 1000
                if let b = x["end_ms"].double.map({ $0 / 1000 }), b > a { out.skips.append(Skip(from: a, to: b, label: label)) }
            }
        }
        add(o["recap"], "Pular recapitulação")
        add(o["intro"], "Pular abertura")
        out.credits = (o["credits"][0]["start_ms"].double ?? 0) / 1000
        return out
    }

    func at(_ t: Double) -> Skip? { skips.first { t >= $0.from && t < $0.to - 2 } }
}

struct PlayerView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var library: Library
    @Environment(\.scenePhase) private var phase
    @StateObject private var pc = PlayerController()

    @State var request: PlayRequest
    @State private var controls = true
    @State private var hideAt = Date().addingTimeInterval(4)
    @State private var scrubbing: Double?
    @State private var note = ""
    @State private var savedAt = Date()
    @State private var resolving = false
    @State private var showSources = false
    @State private var showTracks = false
    @State private var segments: Segments?
    @State private var skippedAuto: Set<Double> = []
    @State private var upNextDismissed = false

    private let clock = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var stream: Stream? { request.streams.indices.contains(request.streamIndex) ? request.streams[request.streamIndex] : nil }
    private var subtitle: String {
        if let e = request.episode { return "T\(e.season) · E\(e.number) · \(e.title)" }
        return stream?.label ?? ""
    }
    private var position: Double { scrubbing ?? pc.time }
    private var skip: Segments.Skip? { Settings.intro == 2 ? nil : segments?.at(pc.time) }
    /// "Up next" for a series: from the credits (TheIntroDB) or N seconds before the end (Ajustes).
    private var upNext: Episode? {
        guard let n = request.next, pc.length > 60, !upNextDismissed else { return nil }
        let left = pc.length - pc.time
        let credits = (segments?.credits ?? 0) > 0 && pc.time >= segments!.credits && left > 5
        return left <= Double(Settings.notice) || credits ? n : nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VLCSurface(player: pc.vlc).ignoresSafeArea()
            tapLayer
            if pc.buffering || resolving {
                VStack(spacing: 14) {
                    ProgressView().scaleEffect(1.5).tint(.white)
                    if resolving { Text("Procurando a melhor fonte…").font(.callout).foregroundColor(Theme.dim) }
                }
                .allowsHitTesting(false)
            }
            if controls { overlay.transition(.opacity) }
            VStack {
                Spacer()
                HStack(alignment: .bottom) {
                    Spacer()
                    if let s = skip { skipButton(s) }
                    if let n = upNext { upNextCard(n) }
                }
                .padding(.horizontal, 32)
                .padding(.bottom, controls ? 120 : 40)
            }
            if !note.isEmpty {
                VStack { Text(note).font(.callout).padding(.horizontal, 18).padding(.vertical, 10).background(.ultraThinMaterial, in: Capsule()).padding(.top, 90); Spacer() }
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: controls)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task { await start() }
        .task {
            guard Demo.screen == "player-tracks" else { return }
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            showTracks = true
        }
        .onReceive(clock) { _ in tick() }
        .onChange(of: pc.failed) { f in if f { fallback() } }
        .onChange(of: pc.ended) { e in if e { finished() } }
        .onChange(of: phase) { p in if p != .active { save(); pc.pause() } }
        .onDisappear {
            save()
            pc.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .sheet(isPresented: $showSources) {
            SourcesSheet(streams: request.streams, loading: false, current: request.streamIndex) { i in
                showSources = false
                save()
                request.streamIndex = i
                request.startAt = pc.time
                open()
            }
        }
    }

    // MARK: - Touch: one tap shows or hides the controls, a double tap on a side jumps back or forward.

    private var tapLayer: some View {
        HStack(spacing: 0) {
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) { pc.jump(-Settings.seek); flash("−\(Int(Settings.seek)) s") }
                .onTapGesture { toggleControls() }
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) { pc.jump(Settings.seek); flash("+\(Int(Settings.seek)) s") }
                .onTapGesture { toggleControls() }
        }
        .ignoresSafeArea()
    }

    private func toggleControls() {
        controls.toggle()
        bump()
    }

    // MARK: - Overlay, like the Apple TV app's player

    private var overlay: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.7), .clear, .clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea().allowsHitTesting(false)
            VStack(spacing: 0) {
                topBar
                Spacer()
                centerButtons
                Spacer()
                bottomBar
            }
        }
        .foregroundColor(.white)
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            glassButton("xmark") { close() }
            Spacer()
            tracksMenu
            glassButton("rectangle.stack") { showSources = true }
        }
        .padding(.horizontal, 24).padding(.top, 16)
    }

    private var centerButtons: some View {
        HStack(spacing: 70) {
            Button { pc.jump(-Settings.seek); bump() } label: {
                Image(systemName: seekIcon(back: true)).font(.system(size: 36, weight: .medium))
            }
            Button { pc.toggle(); bump() } label: {
                Image(systemName: pc.playing ? "pause.fill" : "play.fill").font(.system(size: 52)).frame(width: 70)
            }
            Button { pc.jump(Settings.seek); bump() } label: {
                Image(systemName: seekIcon(back: false)).font(.system(size: 36, weight: .medium))
            }
        }
    }

    private var streamText: String {
        guard let s = stream else { return "" }
        var p = [s.resLabel]
        if let h = s.hdr.first { p.append(h) }
        if let a = s.audio.first { p.append(a) }
        return p.joined(separator: " · ")
    }

    private func scrub(_ v: Double, _ done: Bool) {
        scrubbing = v
        bump()
        if done { pc.seek(to: v); scrubbing = nil }
    }

    private var bottomBar: some View {
        let pos: Double = position
        let left: Double = max(0, pc.length - pos)
        return VStack(alignment: .leading, spacing: 10) {
            Text(request.item.name).font(.title3.weight(.bold)).lineLimit(1)
            if !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundColor(Theme.dim).lineLimit(1) }
            Scrubber(time: pos, length: pc.length, change: scrub).frame(height: 28)
            HStack {
                Text(Fmt.clock(pos))
                Spacer()
                Text(streamText).foregroundColor(Theme.faint)
                Spacer()
                Text("−" + Fmt.clock(left))
            }
            .font(.caption.monospacedDigit()).foregroundColor(Theme.dim)
        }
        .padding(.horizontal, 32).padding(.bottom, 24)
    }

    private func seekIcon(back: Bool) -> String {
        let n = Int(Settings.seek)
        return (back ? "gobackward." : "goforward.") + "\(n)"
    }

    private func glassButton(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: { action(); bump() }) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: Circle())
        }
    }

    /// Audio and subtitles side by side in a popover, each a scrolling list (a Menu can't scroll past the screen).
    private var tracksMenu: some View {
        Button { showTracks = true; bump() } label: {
            Image(systemName: "captions.bubble").font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: Circle())
        }
        .popover(isPresented: $showTracks, arrowEdge: .top) {
            HStack(alignment: .top, spacing: 0) {
                trackList("Áudio", pc.audioTracks, pc.audioTrack) { pc.setAudio($0) }
                Divider()
                trackList("Legendas", [(-1, "Desligadas")] + pc.subTracks.filter { $0.0 >= 0 }, pc.subTrack) { pc.setSub($0) }
            }
            .frame(width: 560, height: 420)
            .preferredColorScheme(.dark)
        }
    }

    private func trackList(_ title: String, _ tracks: [(Int32, String)], _ current: Int32, pick: @escaping (Int32) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.headline).padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(tracks, id: \.0) { t in
                            Button { pick(t.0); bump() } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "checkmark").font(.footnote.weight(.bold)).opacity(t.0 == current ? 1 : 0)
                                    Text(TrackName.pretty(t.1)).multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 18).padding(.vertical, 11).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).id(t.0)
                        }
                    }
                }
                .onAppear { proxy.scrollTo(current, anchor: .center) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func skipButton(_ s: Segments.Skip) -> some View {
        Button { pc.seek(to: s.to); bump() } label: {
            Text(s.label).font(.headline).padding(.horizontal, 22).padding(.vertical, 12)
                .background(.white, in: Capsule()).foregroundColor(.black)
        }
    }

    private func upNextCard(_ n: Episode) -> some View {
        let left = max(0, Int(pc.length - pc.time - 5))
        return HStack(spacing: 14) {
            Art(url: n.thumbnail ?? request.item.wide).frame(width: 150, height: 84).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text("PRÓXIMO EPISÓDIO").font(.caption2.weight(.bold)).foregroundColor(Theme.dim)
                Text("T\(n.season) · E\(n.number) · \(n.title)").font(.subheadline.weight(.semibold)).lineLimit(1)
                HStack(spacing: 10) {
                    Button { playEpisode(n) } label: {
                        Label(Settings.binge ? "Começa em \(left) s" : "Assistir", systemImage: "play.fill").font(.caption.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 7).background(.white, in: Capsule()).foregroundColor(.black)
                    }
                    Button("Agora não") { upNextDismissed = true }.font(.caption.weight(.semibold)).foregroundColor(.white)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: 460)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .foregroundColor(.white)
    }

    private func bump() { hideAt = Date().addingTimeInterval(4) }

    // MARK: - Flow

    private func start() async {
        UIApplication.shared.isIdleTimerDisabled = true
        if request.streams.isEmpty {
            resolving = true
            request.streams = await model.streams(type: request.type, videoId: request.videoId)
            resolving = false
        }
        guard !request.streams.isEmpty else {
            note = "Nenhuma fonte encontrada nos seus addons"
            pc.buffering = false
            return
        }
        open()
    }

    private func open() {
        guard let s = stream else { return }
        savedAt = Date()
        upNextDismissed = false
        skippedAuto = []
        pc.onTracks = { tracksReady() }
        pc.open(s.url, at: request.startAt)
        let req = request
        Task {
            if let e = req.episode { segments = await Segments.load(tmdb: req.item.tmdb, season: e.season, episode: e.number) } else { segments = nil }
        }
        Task {
            let list = await model.subtitles(type: req.type, videoId: req.videoId, stream: s)
            guard request.id == req.id, stream == s else { return }
            // The preferred language on, unless the audio is already Portuguese and the subtitle would be too.
            let ptAudio = Settings.ptAudio && s.pt
            for (i, sub) in list.enumerated() {
                let on = i == 0 && Settings.subLang != 3 && !(ptAudio && sub.lang.hasPrefix("pt"))
                pc.addSubtitle(sub.url, label: (sub.lang == "en" ? "Inglês" : sub.label) + " · OpenSubtitles", select: on)
            }
            Demo.log("legendas: " + list.map { $0.label }.joined(separator: ", "))
        }
    }

    private func tracksReady() {
        guard Settings.ptAudio else { return }
        if let t = pc.audioTracks.first(where: { $0.1.range(of: "portug|\\bpor\\b|pt-br|brazil", options: [.regularExpression, .caseInsensitive]) != nil }) {
            pc.setAudio(t.0)
        }
    }

    private func tick() {
        if Demo.on && Int(Date().timeIntervalSince1970 * 2) % 4 == 0 {
            Demo.log("player: estado \(pc.vlc.state.rawValue) tocando=\(pc.playing) \(Int(pc.time))s/\(Int(pc.length))s pular=\(skip?.label ?? "-") próximo=\(upNext?.code ?? "-") áudio=\(pc.audioTracks.map { $0.1 }) legendas=\(pc.subTracks.map { $0.1 })")
        }
        if controls && pc.playing && scrubbing == nil && !showTracks && !showSources && Date() > hideAt && !Demo.on { controls = false }
        if Date().timeIntervalSince(savedAt) > 30 && pc.playing { save() }
        if let s = skip, Settings.intro == 1, !skippedAuto.contains(s.from) {
            skippedAuto.insert(s.from)
            pc.seek(to: s.to)
            flash(s.label.replacingOccurrences(of: "Pular", with: "Pulei"))
        }
        if let n = upNext, Settings.binge, pc.length - pc.time <= 5 { playEpisode(n) }
    }

    private func save() {
        guard pc.length > 0, pc.time > 0 else { return }
        let watched = max(0, Date().timeIntervalSince(savedAt)) * 1000
        savedAt = Date()
        library.saveProgress(request.item, videoId: request.videoId, pos: pc.time, dur: pc.length, watchedMs: watched)
    }

    /// A source broke: the next one, from the same point.
    private func fallback() {
        if request.streamIndex + 1 < request.streams.count {
            request.streamIndex += 1
            request.startAt = max(request.startAt, pc.time)
            flash("Essa fonte falhou. Tentando outra…")
            open()
        } else {
            flash("Nenhuma fonte tocou. Tente outra em Fontes.")
            pc.buffering = false
        }
    }

    private func finished() {
        save()
        if let n = request.next, Settings.binge, !upNextDismissed { playEpisode(n) } else { close() }
    }

    private func playEpisode(_ e: Episode) {
        save()
        let old = stream
        pc.stop()
        pc.length = 0
        pc.time = 0
        request = PlayRequest(item: request.item, episode: e, episodes: request.episodes)
        request.startAt = library.startAt(videoId: e.id, itemId: request.item.id)
        segments = nil
        Task {
            resolving = true
            var list = await model.streams(type: "series", videoId: e.id)
            // Same release as the last episode first (Stremio's bingeGroup).
            if let g = old?.bingeGroup, !g.isEmpty, let i = list.firstIndex(where: { $0.bingeGroup == g }) { list.insert(list.remove(at: i), at: 0) }
            request.streams = list
            resolving = false
            if list.isEmpty { flash("Nenhuma fonte para o próximo episódio") } else { open() }
        }
    }

    private func flash(_ s: String) {
        note = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { if note == s { note = "" } }
    }

    private func close() {
        save()
        pc.stop()
        model.playing = nil
        Task { await library.load() }
    }
}

/// A thin scrubber that grows while dragged, like the TV app's.
struct Scrubber: View {
    let time: Double
    let length: Double
    let change: (Double, Bool) -> Void
    @State private var dragging = false

    var body: some View {
        GeometryReader { g in
            let f = length > 0 ? min(1, max(0, time / length)) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.28)).frame(height: dragging ? 12 : 6)
                Capsule().fill(.white).frame(width: max(6, g.size.width * f), height: dragging ? 12 : 6)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    dragging = true
                    change(length * min(1, max(0, v.location.x / g.size.width)), false)
                }
                .onEnded { v in
                    dragging = false
                    change(length * min(1, max(0, v.location.x / g.size.width)), true)
                })
            .animation(.easeOut(duration: 0.15), value: dragging)
        }
    }
}

/// VLC's track names ("Track 3 - [Arabic]", "SDH - [English]") as people say them: "Árabe", "Inglês (SDH)".
enum TrackName {
    private static let en = Locale(identifier: "en_US"), pt = Locale(identifier: "pt_BR")
    private static let byName: [String: String] = {
        var m: [String: String] = [:]
        for c in Locale.isoLanguageCodes { if let n = en.localizedString(forLanguageCode: c) { m[n.lowercased()] = c } }
        return m
    }()

    static func pretty(_ raw: String) -> String {
        guard let open = raw.lastIndex(of: "["), let close = raw.lastIndex(of: "]"), open < close else { return raw }
        var lang = String(raw[raw.index(after: open)..<close])
        let base = lang.components(separatedBy: ",").first ?? lang
        if let c = byName[base.lowercased()], let n = pt.localizedString(forLanguageCode: c) { lang = n.prefix(1).uppercased() + n.dropFirst() }
        var label = raw[..<open].trimmingCharacters(in: .whitespaces)
        if label.hasSuffix("-") { label = String(label.dropLast()).trimmingCharacters(in: .whitespaces) }
        if label.range(of: #"^Track \d+$"#, options: .regularExpression) != nil || label.isEmpty
            || label.caseInsensitiveCompare(lang) == .orderedSame || label.caseInsensitiveCompare(base) == .orderedSame { return lang }
        return "\(lang) (\(label))"
    }
}
