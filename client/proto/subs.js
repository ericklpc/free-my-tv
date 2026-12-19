/*
 * Subtitles the page draws itself (OpenSubtitles' files, on both TVs), and their auto-sync.
 *  - clean: one cue's text as plain lines. Every way a file or a player marks a line break (a newline, <br>, ASS's
 *    \N and \n) becomes a newline, so two words never end up glued where a line ended.
 *  - parse: SRT and WebVTT → [{a, b, t}] in ms, sorted.
 *  - sync: lines a subtitle up against what the film says. The signal is the voice band's loudness every 100 ms
 *    (the Fire TV hears the audio: Playback's Speech), or the times of the file's own subtitle track (Samsung: the
 *    track the release came with is in sync, whatever its language). It tries every delay within a minute, and
 *    the frame-rate mixups (a 25 fps subtitle on a 23.976 film, and back), and keeps the one that fits best, only
 *    when it stands out clearly from the rest.
 * Plain ES5, like the rest of the page.
 */
var Subs = (function () {
  'use strict';

  var STEP = 100;                                    // ms per bin, the signal's and the mask's
  var RATIOS = [1, 25 / 23.976, 23.976 / 25];

  function clean(t) {
    return String(t == null ? '' : t)
      .replace(/\r\n?/g, '\n').replace(/\u2028|\u2029/g, '\n')
      .replace(/<br\s*\/?>/gi, '\n').replace(/\\[Nn]/g, '\n').replace(/\\h/g, ' ')
      .replace(/\{\\[^}]*\}/g, '').replace(/<[^>]+>/g, '')
      .replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;/g, "'")
      .replace(/[ \t]+/g, ' ').replace(/ *\n */g, '\n').replace(/\n{2,}/g, '\n').replace(/^\s+|\s+$/g, '');
  }

  function time(t) {
    var m = /(\d+):(\d+):(\d+)[,.](\d+)/.exec(t), f;
    if (m) { f = (m[4] + '00').slice(0, 3); return ((+m[1]) * 3600 + (+m[2]) * 60 + (+m[3])) * 1000 + (+f); }
    m = /(\d+):(\d+)[,.](\d+)/.exec(t);
    if (m) { f = (m[3] + '00').slice(0, 3); return ((+m[1]) * 60 + (+m[2])) * 1000 + (+f); }
    return -1;
  }

  function parse(text) {
    var cues = [], blocks = String(text || '').replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n').split(/\n[ \t]*\n/);
    for (var i = 0; i < blocks.length; i++) {
      var lines = blocks[i].split('\n'), k = 0;
      while (k < lines.length && lines[k].indexOf('-->') < 0) k++;
      if (k >= lines.length) continue;
      var p = lines[k].split('-->'), a = time(p[0]), b = time(p[1] || '');
      var t = clean(lines.slice(k + 1).join('\n'));
      if (a < 0 || b <= a || !t) continue;
      cues.push({a: a, b: b, t: t});
    }
    cues.sort(function (x, y) { return x.a - y.a; });
    return cues;
  }

  /** The text on screen at ms, for cues shifted by off and stretched by ratio (shown at a × ratio + off). */
  function at(cues, ms, off, ratio) {
    var u = (ms - (off || 0)) / (ratio || 1), lo = 0, hi = cues.length - 1, first = -1;
    while (lo <= hi) {                               // the last cue that starts by u
      var mid = (lo + hi) >> 1;
      if (cues[mid].a <= u) { first = mid; lo = mid + 1; } else hi = mid - 1;
    }
    var out = [];
    for (var i = first; i >= 0 && i > first - 6; i--) if (cues[i].b > u) out.unshift(cues[i].t);
    return out.join('\n');
  }

  // MARK: - Signals

  /** The Fire TV's hex string (Speech.range, from fromMs) → {start, v: [dB or NaN]}. */
  function fromHex(hex, fromMs) {
    var v = [];
    for (var i = 0; i + 1 < hex.length; i += 2) {
      var b = parseInt(hex.substr(i, 2), 16);
      v.push(b ? (b - 1) / 2 - 100 : NaN);
    }
    return {start: Math.floor(fromMs / STEP) * STEP, v: v};
  }

  /** Loudness → how far above its own surroundings (30 s) each moment is: the voice stands out, the noise floor doesn't. */
  function feature(sig) {
    var v = sig.v, n = v.length, out = new Array(n), half = 150, sum = 0, cnt = 0, lo = 0, hi = -1, i;
    for (i = 0; i < n; i++) {
      while (hi < Math.min(n - 1, i + half)) { hi++; if (v[hi] === v[hi]) { sum += v[hi]; cnt++; } }
      while (lo < i - half) { if (v[lo] === v[lo]) { sum -= v[lo]; cnt--; } lo++; }
      out[i] = v[i] === v[i] && cnt ? Math.max(-12, Math.min(12, v[i] - sum / cnt)) : NaN;
    }
    return {start: sig.start, v: out};
  }

  /** The times of a subtitle track that is known to be in sync (Samsung: the file's own) → a 0/1 signal. */
  function fromCues(list, fromMs, toMs) {
    var start = Math.floor(fromMs / STEP) * STEP, n = Math.max(0, Math.ceil((toMs - start) / STEP)), v = new Array(n), i;
    for (i = 0; i < n; i++) v[i] = 0;
    for (i = 0; i < list.length; i++) {
      var a = Math.max(0, Math.floor((list[i].a - start) / STEP)), b = Math.min(n, Math.ceil((list[i].b - start) / STEP));
      for (var j = a; j < b; j++) v[j] = 1;
    }
    return {start: start, v: v};
  }

  // MARK: - Lining up

  function mask(cues, upToMs) {
    var n = Math.ceil(upToMs / STEP) + 1, m = new Array(n), i;
    for (i = 0; i < n; i++) m[i] = 0;
    for (i = 0; i < cues.length; i++) {
      var a = Math.floor(cues[i].a / STEP), b = Math.min(n, Math.ceil(cues[i].b / STEP));
      for (var j = Math.max(0, a); j < b; j++) m[j] = 1;
    }
    return m;
  }

  /**
   * {off, ratio, z, score, heard} for cues against sig ({start, v} with NaN where nothing was heard), or null when
   * there's too little to go on (under a minute heard, or no lines in that stretch).
   * z: how far the best fit stands above the others (in standard deviations); good is at least 5.
   */
  function sync(sig, cues, opt) {
    opt = opt || {};
    var range = opt.range || 60000, v = sig.v, idx = [], x = [], i, j;
    for (i = 0; i < v.length; i++) if (v[i] === v[i]) { idx.push(i); x.push(v[i]); }
    if (idx.length < (opt.minHeard || 600) || !cues.length) return null;
    var mean = 0;
    for (i = 0; i < x.length; i++) mean += x[i];
    mean /= x.length;
    var sx = 0;
    for (i = 0; i < x.length; i++) { x[i] -= mean; sx += x[i] * x[i]; }
    if (sx <= 0) return null;
    var last = cues[cues.length - 1].b, m = mask(cues, last + range * 2), best = null;
    var lineStart = 0, lineEnd = 0;
    for (var ri = 0; ri < RATIOS.length; ri++) {
      var r = RATIOS[ri], scores = [], offs = [];
      // Coarse: every 200 ms. Then around the best one, every 50 ms.
      for (var off = -range; off <= range; off += 200) { offs.push(off); scores.push(score(sig.start, idx, x, sx, m, r, off)); }
      var k = 0;
      for (i = 1; i < scores.length; i++) if (scores[i] > scores[k]) k = i;
      var peak = scores[k], at0 = offs[k];
      var c0 = at0;
      for (j = -150; j <= 150; j += 50) { var s2 = j ? score(sig.start, idx, x, sx, m, r, c0 + j) : -1; if (s2 > peak) { peak = s2; at0 = c0 + j; } }
      // The others, away from the peak: how much it stands out.
      var mu = 0, cnt = 0, sd = 0;
      for (i = 0; i < scores.length; i++) if (Math.abs(offs[i] - at0) > 2000) { mu += scores[i]; cnt++; }
      mu /= Math.max(1, cnt);
      for (i = 0; i < scores.length; i++) if (Math.abs(offs[i] - at0) > 2000) sd += (scores[i] - mu) * (scores[i] - mu);
      sd = Math.sqrt(sd / Math.max(1, cnt - 1)) || 1e-9;
      var z = (peak - mu) / sd;
      if (!best || z > best.z) best = {off: at0, ratio: r, z: z, score: peak, heard: idx.length * STEP / 1000};
      if (ri === 0 && z >= 7) break;                 // a clear fit at the same frame rate: no need to try the others
    }
    // Lines in the stretch heard: with none, there's nothing to line up.
    lineStart = sig.start; lineEnd = sig.start + v.length * STEP;
    var lines = 0;
    for (i = 0; i < cues.length; i++) { var shown = cues[i].a * best.ratio + best.off; if (shown >= lineStart && shown <= lineEnd) lines++; }
    if (lines < 8) return null;
    best.lines = lines;
    return best;
  }

  // Correlation of the signal with the subtitle's lines placed at a × r + off.
  function score(start, idx, x, sx, m, r, off) {
    var sm = 0, smm = 0, sxm = 0, n = idx.length, mi, val, i;
    for (i = 0; i < n; i++) {
      mi = Math.round(((start + idx[i] * STEP) - off) / r / STEP);
      val = mi >= 0 && mi < m.length ? m[mi] : 0;
      sm += val; smm += val; sxm += x[i] * val;
    }
    var mbar = sm / n, varM = smm / n - mbar * mbar;   // m is 0/1: m² = m
    if (varM <= 1e-6) return 0;
    return sxm / Math.sqrt(sx * varM * n);             // Σx = 0, so Σx(m − m̄) = Σxm
  }

  return {clean: clean, parse: parse, at: at, fromHex: fromHex, feature: feature, fromCues: fromCues, sync: sync, STEP: STEP};
})();
if (typeof module !== 'undefined') module.exports = Subs;
