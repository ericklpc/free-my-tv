package io.sofa.player;

import androidx.media3.common.C;
import androidx.media3.common.audio.BaseAudioProcessor;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;

/**
 * Listens to the film for the subtitles' auto-sync: the loudness of the voice band (250 Hz to 3 kHz) every 100 ms of
 * the film's own time, which the page lines up against the subtitle's lines (Subs.sync in proto.js).
 * The audio passes through untouched. The film's time is where the audio started (rebase: the start, each seek, a new
 * audio track) plus the samples since; a flush with no rebase leaves the time unknown until the next one.
 */
final class Speech extends BaseAudioProcessor {
    static final int BIN_MS = 100;
    private static final int MAX_BINS = 6 * 3600 * 1000 / BIN_MS;

    private final byte[] bins = new byte[MAX_BINS];   // 0: not heard; else 1 + 2 × (dB + 100), capped
    private volatile long nextBase = -1;
    private long base = -1, frames, sinceFlush;
    private int channels, rate, binFrames, inBin;
    private double hp, hpIn, lp, sum, aHp, aLp;

    /** Where the audio after the next flush starts, in the film's milliseconds. */
    void rebase(long ms) { nextBase = ms; }

    @Override protected AudioFormat onConfigure(AudioFormat in) {
        if (in.encoding != C.ENCODING_PCM_16BIT) return AudioFormat.NOT_SET;
        channels = in.channelCount; rate = in.sampleRate;
        binFrames = Math.max(1, rate * BIN_MS / 1000);
        aHp = Math.exp(-2 * Math.PI * 250.0 / rate);
        aLp = 1 - Math.exp(-2 * Math.PI * 3000.0 / rate);
        return in;
    }

    @Override public void queueInput(ByteBuffer input) {
        int n = input.remaining();
        if (n == 0) return;
        ByteBuffer out = replaceOutputBuffer(n);
        input.order(ByteOrder.LITTLE_ENDIAN);
        int start = input.position();
        if (base >= 0) {
            for (int at = start; at + 2 * channels <= input.limit(); at += 2 * channels) {
                double x = 0;
                for (int c = 0; c < channels; c++) x += input.getShort(at + 2 * c);
                x /= 32768.0 * channels;
                hp = aHp * (hp + x - hpIn); hpIn = x;     // one-pole high-pass, then low-pass: the voice band
                lp += aLp * (hp - lp);
                sum += lp * lp;
                if (++inBin >= binFrames) closeBin();
                frames++;
            }
        }
        sinceFlush += n / (2 * Math.max(1, channels));
        out.put(input);
        out.flip();
    }

    private void closeBin() {
        long ms = base + frames * 1000L / rate;
        int i = (int) (ms / BIN_MS);
        double db = 10 * Math.log10(sum / inBin + 1e-12);
        if (i >= 0 && i < MAX_BINS) bins[i] = (byte) Math.max(1, Math.min(255, 1 + (int) Math.round((db + 100) * 2)));
        sum = 0; inBin = 0;
    }

    @Override protected void onFlush() {
        long nb = nextBase;
        nextBase = -1;
        if (nb >= 0) base = nb;
        else if (sinceFlush > 0) base = -1;   // moved without telling us where to: not heard until the next rebase
        frames = 0; sinceFlush = 0; sum = 0; inBin = 0; hp = 0; hpIn = 0; lp = 0;
    }

    @Override protected void onReset() {
        base = -1; nextBase = -1; frames = 0; sinceFlush = 0;
    }

    /** The bins from..to (ms) as hex, two characters each ("00": not heard). */
    String range(long fromMs, long toMs) {
        int a = (int) Math.max(0, fromMs / BIN_MS), b = (int) Math.min(MAX_BINS - 1, toMs / BIN_MS);
        StringBuilder sb = new StringBuilder(Math.max(0, b - a + 1) * 2);
        final String hex = "0123456789abcdef";
        for (int i = a; i <= b; i++) { int v = bins[i] & 0xff; sb.append(hex.charAt(v >> 4)).append(hex.charAt(v & 15)); }
        return sb.toString();
    }
}
