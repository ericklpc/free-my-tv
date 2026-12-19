package io.sofa.player;

import org.libtorrent4j.AlertListener;
import org.libtorrent4j.Priority;
import org.libtorrent4j.SessionManager;
import org.libtorrent4j.SessionParams;
import org.libtorrent4j.SettingsPack;
import org.libtorrent4j.TorrentFlags;
import org.libtorrent4j.TorrentHandle;
import org.libtorrent4j.TorrentInfo;
import org.libtorrent4j.TorrentStatus;
import org.libtorrent4j.alerts.Alert;
import org.libtorrent4j.swig.settings_pack;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.RandomAccessFile;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.URLDecoder;
import java.net.URLEncoder;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * The backup sources: a torrent played straight from the swarm, for when the debrid (TorBox) is down.
 * A small HTTP server on 127.0.0.1 answers what Stremio's own streaming server answers, GET /<infoHash>/<fileIdx>
 * (with ?tr=<tracker> as often as needed), so Media3 plays it like any link, seeks included: each range asks the
 * engine for its pieces first (deadlines), and the download runs in order from there.
 * One torrent at a time, and its data is deleted when another starts or the film closes: the stick has little room.
 * Plain Java, no Android classes, so it runs on a computer too (the test drives it with libtorrent4j-linux).
 */
final class Torrents {
    interface Logger { void log(String m); }

    static final int PORT = 11470;
    private static final long PIECE_WAIT_MS = 45000, META_WAIT_S = 45;
    private static final String[] TRACKERS = {
        "udp://tracker.opentrackr.org:1337/announce", "udp://open.stealth.si:80/announce", "udp://tracker.torrent.eu.org:451/announce",
        "udp://exodus.desync.com:6969/announce", "udp://open.demonii.com:1337/announce", "udp://tracker.openbittorrent.com:6969/announce"};
    private static Torrents instance;

    private final File dir;
    private final Logger logger;
    private final int port;
    private SessionManager session;
    private ServerSocket server;
    private final Map<String, Active> active = new HashMap<String, Active>();
    private final Object metaLock = new Object();

    private static final class Active {
        String hash; TorrentHandle handle; TorrentInfo info; int file; long offset, size; int pieceLen; File path;
    }

    /** The engine, started on first use: the server answers right away, libtorrent starts with the first torrent. */
    static synchronized Torrents get(File dir, Logger logger) throws IOException {
        if (instance == null) instance = new Torrents(dir, logger, PORT);
        return instance;
    }

    static synchronized Torrents peek() { return instance; }

    Torrents(File dir, Logger logger, int port) throws IOException {
        this.dir = dir;
        this.logger = logger;
        wipe(dir);
        dir.mkdirs();
        server = new ServerSocket(port, 16, InetAddress.getByName("127.0.0.1"));
        this.port = server.getLocalPort();
        Thread t = new Thread(new Runnable() { @Override public void run() { accept(); } }, "torrents-http");
        t.setDaemon(true);
        t.start();
    }

    int port() { return port; }

    /** Free room for a download, in bytes: the page skips files that don't fit. */
    long free() { return dir.getUsableSpace(); }

    private synchronized SessionManager session() {
        if (session != null) return session;
        SettingsPack sp = new SettingsPack()
                .connectionsLimit(120).activeDownloads(2).activeSeeds(2)
                .uploadRateLimit(400 * 1024)
                .setString(settings_pack.string_types.dht_bootstrap_nodes.swigValue(),
                        "dht.libtorrent.org:25401,router.bittorrent.com:6881,router.utorrent.com:6881,dht.transmissionbt.com:6881")
                .setBoolean(settings_pack.bool_types.enable_dht.swigValue(), true)
                .setBoolean(settings_pack.bool_types.enable_lsd.swigValue(), true);
        session = new SessionManager(false);
        session.addListener(new AlertListener() {
            @Override public int[] types() { return null; }
            @Override public void alert(Alert<?> a) { }
        });
        session.start(new SessionParams(sp));
        logger.log("torrents: engine started");
        return session;
    }

    /** Stops the download and deletes its data (the film closed). The server keeps listening. */
    synchronized void release() {
        for (Active a : active.values()) drop(a);
        active.clear();
    }

    private void drop(Active a) {
        if (session == null) return;
        try { session.remove(a.handle, SessionManager_DELETE()); } catch (Throwable e) { logger.log("torrents: remove " + e); }
        logger.log("torrents: dropped " + a.hash);
    }

    private static org.libtorrent4j.swig.remove_flags_t SessionManager_DELETE() {
        return org.libtorrent4j.swig.session_handle.delete_files;
    }

    private static void wipe(File f) {
        File[] kids = f.listFiles();
        if (kids != null) for (File k : kids) wipe(k);
        if (f.exists()) f.delete();
    }

    // MARK: - Adding a torrent: the metadata from the swarm (a magnet), then only the one file, in order

    Active open(String hash, int fileIdx, List<String> trackers) throws IOException {
        hash = hash.toLowerCase(Locale.ROOT);
        synchronized (this) {
            Active a = active.get(hash);
            if (a != null) return a;
        }
        synchronized (metaLock) {   // two requests for the same new torrent: the second waits for the first
            synchronized (this) {
                Active a = active.get(hash);
                if (a != null) return a;
            }
            StringBuilder magnet = new StringBuilder("magnet:?xt=urn:btih:").append(hash);
            List<String> all = new ArrayList<String>(trackers);
            for (String t : TRACKERS) if (!all.contains(t)) all.add(t);
            for (String t : all) {
                if (t.startsWith("pe:")) magnet.append("&x.pe=").append(t.substring(3));
                else magnet.append("&tr=").append(URLEncoder.encode(t, "UTF-8"));
            }
            SessionManager s = session();
            synchronized (this) { release(); }   // one at a time: the last film's data goes before this one comes
            logger.log("torrents: metadata for " + hash + " (" + all.size() + " trackers)");
            long t0 = System.currentTimeMillis();
            byte[] data = s.fetchMagnet(magnet.toString(), (int) META_WAIT_S, dir);
            if (data == null) throw new IOException("no metadata in " + META_WAIT_S + " s (no peers)");
            TorrentInfo ti = TorrentInfo.bdecode(data);
            int n = ti.numFiles(), file = fileIdx;
            if (file < 0 || file >= n) {
                file = 0;
                for (int i = 1; i < n; i++) if (ti.files().fileSize(i) > ti.files().fileSize(file)) file = i;
            }
            long size = ti.files().fileSize(file);
            if (size > free() - 300L * 1024 * 1024) throw new IOException("no room: " + (size >> 20) + " MB, " + (free() >> 20) + " MB free");
            Priority[] p = Priority.array(Priority.IGNORE, n);
            p[file] = Priority.DEFAULT;
            s.download(ti, dir, null, p, null, TorrentFlags.SEQUENTIAL_DOWNLOAD);
            TorrentHandle h = s.find(ti.infoHash());
            if (h == null) throw new IOException("the engine refused it");
            Active a = new Active();
            a.hash = hash; a.handle = h; a.info = ti; a.file = file; a.size = size;
            a.offset = ti.files().fileOffset(file); a.pieceLen = ti.pieceLength();
            a.path = new File(dir, ti.files().filePath(file));
            logger.log("torrents: " + ti.files().fileName(file) + " · " + (size >> 20) + " MB · metadata in " + (System.currentTimeMillis() - t0) + " ms");
            synchronized (this) { active.put(hash, a); }
            return a;
        }
    }

    // MARK: - The HTTP side

    private void accept() {
        while (true) {
            final Socket c;
            try { c = server.accept(); } catch (IOException e) { return; }
            Thread t = new Thread(new Runnable() { @Override public void run() { serve(c); } }, "torrents-conn");
            t.setDaemon(true);
            t.start();
        }
    }

    private static final Pattern PATH = Pattern.compile("^/([0-9a-fA-F]{40})/(-?\\d+)(?:/[^?]*)?(?:\\?(.*))?$");
    private static final Pattern STATS = Pattern.compile("^/stats/([0-9a-fA-F]{40})");

    private void serve(Socket c) {
        try {
            c.setSoTimeout(60000);
            InputStream in = c.getInputStream();
            OutputStream out = c.getOutputStream();
            String line = readLine(in);
            if (line == null) return;
            String[] req = line.split(" ");
            Map<String, String> headers = new HashMap<String, String>();
            for (String h; (h = readLine(in)) != null && h.length() > 0; ) {
                int k = h.indexOf(':');
                if (k > 0) headers.put(h.substring(0, k).trim().toLowerCase(Locale.ROOT), h.substring(k + 1).trim());
            }
            if (req.length < 2) { status(out, 400, "text/plain", "bad request"); return; }
            boolean head = "HEAD".equals(req[0]);
            Matcher st = STATS.matcher(req[1]);
            if (st.find()) { stats(out, st.group(1).toLowerCase(Locale.ROOT)); return; }
            Matcher m = PATH.matcher(req[1]);
            if (!m.matches()) { status(out, 404, "text/plain", "not found"); return; }
            List<String> trackers = new ArrayList<String>();
            if (m.group(3) != null) for (String kv : m.group(3).split("&")) {
                if (kv.startsWith("tr=")) trackers.add(URLDecoder.decode(kv.substring(3), "UTF-8"));
                if (kv.startsWith("pe=")) trackers.add("pe:" + URLDecoder.decode(kv.substring(3), "UTF-8"));   // a known peer
            }
            Active a;
            try { a = open(m.group(1), Integer.parseInt(m.group(2)), trackers); }
            catch (IOException e) { logger.log("torrents: " + e.getMessage()); status(out, 503, "text/plain", String.valueOf(e.getMessage())); return; }
            long from = 0, to = a.size - 1;
            String range = headers.get("range");
            boolean partial = false;
            if (range != null) {
                Matcher r = Pattern.compile("bytes=(\\d*)-(\\d*)").matcher(range);
                if (r.find()) {
                    partial = true;
                    if (r.group(1).length() > 0) from = Long.parseLong(r.group(1));
                    if (r.group(2).length() > 0) to = Math.min(a.size - 1, Long.parseLong(r.group(2)));
                    if (r.group(1).length() == 0 && r.group(2).length() > 0) { from = Math.max(0, a.size - Long.parseLong(r.group(2))); to = a.size - 1; }
                }
            }
            if (from >= a.size || from > to) {
                out.write(("HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */" + a.size + "\r\nContent-Length: 0\r\n\r\n").getBytes("UTF-8"));
                return;
            }
            String name = a.path.getName().toLowerCase(Locale.ROOT);
            String type = name.endsWith(".mp4") || name.endsWith(".m4v") ? "video/mp4" : name.endsWith(".webm") ? "video/webm"
                    : name.endsWith(".avi") ? "video/x-msvideo" : "video/x-matroska";
            StringBuilder h = new StringBuilder(partial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n");
            h.append("Content-Type: ").append(type).append("\r\nAccept-Ranges: bytes\r\nContent-Length: ").append(to - from + 1).append("\r\n");
            if (partial) h.append("Content-Range: bytes ").append(from).append('-').append(to).append('/').append(a.size).append("\r\n");
            h.append("Connection: close\r\n\r\n");
            out.write(h.toString().getBytes("UTF-8"));
            if (!head) send(a, out, from, to);
            out.flush();
        } catch (IOException e) {
            // the player closed the connection (a seek, or the film stopped): nothing to do
        } finally {
            try { c.close(); } catch (IOException e) { /* closed */ }
        }
    }

    /** Copies the file's bytes as their pieces arrive, asking for the next ones first. */
    private void send(Active a, OutputStream out, long from, long to) throws IOException {
        byte[] buf = new byte[64 * 1024];
        long pos = from;
        int ahead = Math.max(4, (int) ((24L << 20) / a.pieceLen));   // ~24 MB in front of what plays
        int last = (int) ((a.offset + a.size - 1) / a.pieceLen), asked = -1;
        RandomAccessFile f = null;
        try {
            while (pos <= to) {
                int piece = (int) ((a.offset + pos) / a.pieceLen);
                if (piece > asked) {
                    if (asked < 0) a.handle.clearPieceDeadlines();
                    for (int i = Math.max(piece, asked + 1); i <= Math.min(last, piece + ahead); i++) a.handle.setPieceDeadline(i, 300 + (i - piece) * 250);
                    asked = Math.min(last, piece + ahead);
                }
                waitFor(a, piece);
                if (f == null) f = new RandomAccessFile(a.path, "r");
                long pieceEnd = (long) (piece + 1) * a.pieceLen - a.offset;   // first byte past this piece, in the file
                int n = (int) Math.min(buf.length, Math.min(to + 1, pieceEnd) - pos);
                f.seek(pos);
                f.readFully(buf, 0, n);
                out.write(buf, 0, n);
                pos += n;
            }
        } finally {
            if (f != null) f.close();
        }
    }

    private void waitFor(Active a, int piece) throws IOException {
        long t0 = System.currentTimeMillis();
        while (!a.handle.havePiece(piece)) {
            synchronized (this) { if (active.get(a.hash) != a) throw new IOException("dropped"); }
            if (System.currentTimeMillis() - t0 > PIECE_WAIT_MS) throw new IOException("piece " + piece + " didn't come in " + PIECE_WAIT_MS / 1000 + " s");
            try { Thread.sleep(40); } catch (InterruptedException e) { throw new IOException("interrupted"); }
        }
    }

    private void stats(OutputStream out, String hash) throws IOException {
        Active a;
        synchronized (this) { a = active.get(hash); }
        String body = "{}";
        if (a != null) {
            TorrentStatus s = a.handle.status();
            body = "{\"peers\":" + s.numPeers() + ",\"downloadSpeed\":" + s.downloadRate() + ",\"progress\":" + s.progress() + "}";
        }
        status(out, 200, "application/json", body);
    }

    private static void status(OutputStream out, int code, String type, String body) throws IOException {
        byte[] b = body.getBytes("UTF-8");
        out.write(("HTTP/1.1 " + code + " X\r\nContent-Type: " + type + "\r\nContent-Length: " + b.length + "\r\nConnection: close\r\n\r\n").getBytes("UTF-8"));
        out.write(b);
    }

    private static String readLine(InputStream in) throws IOException {
        StringBuilder sb = new StringBuilder();
        int ch;
        while ((ch = in.read()) >= 0) {
            if (ch == '\n') break;
            if (ch != '\r') sb.append((char) ch);
            if (sb.length() > 8192) throw new IOException("header too long");
        }
        return ch < 0 && sb.length() == 0 ? null : sb.toString();
    }
}
