import SwiftUI
import MobileVLCKit

/// VLC under SwiftUI. Polls the player twice a second instead of using its delegate: simpler, and it's all the UI needs.
@MainActor
final class PlayerController: ObservableObject {
    let vlc = VLCMediaPlayer()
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
        audioTracks = []; subTracks = []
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
        subTracks = pairs(vlc.videoSubTitlesIndexes, vlc.videoSubTitlesNames)
        audioTrack = vlc.currentAudioTrackIndex
        subTrack = vlc.currentVideoSubTitleIndex
    }

    func setAudio(_ i: Int32) { vlc.currentAudioTrackIndex = i; audioTrack = i }
    func setSub(_ i: Int32) { vlc.currentVideoSubTitleIndex = i; subTrack = i }
    func addSubtitle(_ url: URL, select: Bool) {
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

struct VLCSurface: UIViewRepresentable {
    let player: VLCMediaPlayer
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .black
        player.drawable = v
        return v
    }
    func updateUIView(_ v: UIView, context: Context) {}
}

struct PlayerView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var library: Library
    @Environment(\.scenePhase) private var phase
    @StateObject private var pc = PlayerController()

    @State var request: PlayRequest
    @State private var controls = true
    @State private var hideAt = Date()
    @State private var scrubbing: Double?
    @State private var note = ""
    @State private var subs: [AppModel.Subtitle] = []
    @State private var savedAt = Date()
    @State private var lastSave: Double = 0
    @State private var resolving = false
    @State private var showSources = false

    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var stream: Stream? { request.streams.indices.contains(request.streamIndex) ? request.streams[request.streamIndex] : nil }
    private var title: String {
        if let e = request.episode { return "\(request.item.name) · T\(e.season) E\(e.number)" }
        return request.item.name
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VLCSurface(player: pc.vlc).ignoresSafeArea()
                .onTapGesture(count: 2) { pc.toggle() }
                .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { controls.toggle() }; hideAt = Date().addingTimeInterval(4) }
            if pc.buffering || resolving {
                VStack(spacing: 14) {
                    ProgressView().scaleEffect(1.6).tint(.white)
                    if resolving { Text("Procurando a melhor fonte…").font(.callout).foregroundColor(Theme.dim) }
                }
                .allowsHitTesting(false)
            }
            if controls { overlay.transition(.opacity) }
            if !note.isEmpty {
                VStack { Spacer(); Text(note).font(.callout).padding(.horizontal, 18).padding(.vertical, 10).background(.ultraThinMaterial, in: Capsule()).padding(.bottom, 120) }
                    .allowsHitTesting(false)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task { await start() }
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
            SourcesSheet(streams: request.streams, loading: false) { i in
                showSources = false
                save()
                request.streamIndex = i
                request.startAt = pc.time
                open()
            }
        }
    }

    // MARK: - Overlay

    private var overlay: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.65), .clear, .clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea().allowsHitTesting(false)
            VStack {
                HStack(spacing: 16) {
                    Button { close() } label: { Image(systemName: "xmark").font(.title2.weight(.semibold)).frame(width: 44, height: 44) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline).lineLimit(1)
                        if let s = stream { Text(s.label).font(.caption).foregroundColor(Theme.dim).lineLimit(1) }
                    }
                    Spacer()
                    tracksMenu
                    Button { showSources = true } label: { Image(systemName: "list.bullet.rectangle").font(.title3).frame(width: 44, height: 44) }
                }
                .padding(.horizontal, 24).padding(.top, 14)
                Spacer()
                HStack(spacing: 64) {
                    Button { pc.jump(-10); bump() } label: { Image(systemName: "gobackward.10").font(.system(size: 38)) }
                    Button { pc.toggle(); bump() } label: { Image(systemName: pc.playing ? "pause.fill" : "play.fill").font(.system(size: 54)) }
                    Button { pc.jump(10); bump() } label: { Image(systemName: "goforward.10").font(.system(size: 38)) }
                }
                Spacer()
                VStack(spacing: 8) {
                    HStack {
                        Spacer()
                        if let n = request.next, pc.length > 0, pc.length - pc.time < 150 {
                            Button { playEpisode(n) } label: {
                                Label("Próximo episódio", systemImage: "forward.end.fill").font(.headline)
                                    .padding(.horizontal, 18).padding(.vertical, 10).background(.white, in: Capsule()).foregroundColor(.black)
                            }
                        }
                    }
                    Slider(value: Binding(get: { scrubbing ?? pc.time }, set: { scrubbing = $0; bump() }),
                           in: 0...max(1, pc.length), onEditingChanged: { editing in
                        if !editing, let s = scrubbing { pc.seek(to: s); scrubbing = nil }
                    })
                    HStack {
                        Text(Fmt.clock(scrubbing ?? pc.time))
                        Spacer()
                        Text("-" + Fmt.clock(max(0, pc.length - (scrubbing ?? pc.time))))
                    }
                    .font(.caption.monospacedDigit()).foregroundColor(Theme.dim)
                }
                .padding(.horizontal, 32).padding(.bottom, 22)
            }
        }
        .foregroundColor(.white)
    }

    private var tracksMenu: some View {
        Menu {
            Section("Áudio") {
                ForEach(pc.audioTracks, id: \.0) { t in
                    Button { pc.setAudio(t.0) } label: { if t.0 == pc.audioTrack { Label(t.1, systemImage: "checkmark") } else { Text(t.1) } }
                }
            }
            Section("Legendas") {
                ForEach(pc.subTracks, id: \.0) { t in
                    Button { pc.setSub(t.0) } label: { if t.0 == pc.subTrack { Label(t.1, systemImage: "checkmark") } else { Text(t.1) } }
                }
            }
        } label: {
            Image(systemName: "captions.bubble").font(.title3).frame(width: 44, height: 44)
        }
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
        lastSave = request.startAt
        savedAt = Date()
        pc.onTracks = { tracksReady() }
        pc.open(s.url, at: request.startAt)
        subs = []
        let req = request
        Task {
            let list = await model.subtitles(type: req.type, videoId: req.videoId, stream: s)
            guard request.id == req.id, stream == s else { return }
            subs = list
            // Portuguese subtitles on when the audio isn't Portuguese (the stream's tags say so).
            let want = Settings.subsPt && !s.pt
            for (i, sub) in list.enumerated() { pc.addSubtitle(sub.url, select: want && i == 0 && sub.lang.hasPrefix("pt")) }
        }
    }

    private func tracksReady() {
        guard Settings.ptAudio else { return }
        if let t = pc.audioTracks.first(where: { $0.1.range(of: "portug|\\bpor\\b|pt-br|brazil", options: [.regularExpression, .caseInsensitive]) != nil }) {
            pc.setAudio(t.0)
        }
    }

    private func tick() {
        if Demo.on && Int(Date().timeIntervalSince1970) % 2 == 0 {
            Demo.log("player: estado \(pc.vlc.state.rawValue) tocando=\(pc.playing) \(Int(pc.time))s/\(Int(pc.length))s falhou=\(pc.failed) áudio=\(pc.audioTracks.map { $0.1 }) legendas=\(pc.subTracks.map { $0.1 }) tamanho=\(pc.vlc.videoSize)")
        }
        if Demo.on { return }       // the screenshots want the controls
        if controls && pc.playing && scrubbing == nil && Date() > hideAt { withAnimation { controls = false } }
        if Date().timeIntervalSince(savedAt) > 30 && pc.playing { save() }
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
        if let n = request.next, Settings.binge { playEpisode(n) } else { close() }
    }

    private func playEpisode(_ e: Episode) {
        save()
        let old = stream
        request = PlayRequest(item: request.item, episode: e, episodes: request.episodes)
        request.startAt = library.startAt(videoId: e.id, itemId: request.item.id)
        Task {
            resolving = true
            var list = await model.streams(type: "series", videoId: e.id)
            // Same release group as the last episode first (Stremio's bingeGroup).
            if let g = old?.bingeGroup, !g.isEmpty, let i = list.firstIndex(where: { $0.bingeGroup == g }) { list.insert(list.remove(at: i), at: 0) }
            request.streams = list
            resolving = false
            if list.isEmpty { flash("Nenhuma fonte para o próximo episódio") } else { open() }
        }
    }

    private func flash(_ s: String) {
        note = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { if note == s { note = "" } }
    }

    private func close() {
        save()
        pc.stop()
        model.playing = nil
        Task { await library.load() }
    }
}
