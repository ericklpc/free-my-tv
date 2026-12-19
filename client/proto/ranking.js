/*
 * Picks the stream to play from what AIOStreams returns, for what this TV can actually play.
 * AIOStreams already sorts (cached first, your own setup); this pass only removes what the TV can't play and
 * reorders for this screen and this Wi-Fi. The Android app will port this file as it is.
 *  1. Out: not cached in the debrid, AV1, Dolby Vision without an HDR10 base layer (profile 5), 3D, and anything
 *     above the Wi-Fi's budget.
 *  2. Score: resolution up to the TV's (2160p on a 1080p TV is fine, not better), audio the stick decodes in
 *     hardware, Portuguese audio or subtitles, a bitrate near the sweet spot, a good source.
 */
var Ranking = (function () {
  'use strict';

  function audioKind(a) {
    if (/TrueHD/i.test(a)) return 'TrueHD';
    if (/DTS/i.test(a)) return 'DTS';
    if (/DD\+|E-?AC-?3/i.test(a)) return 'DD+';
    if (/DD|AC-?3/i.test(a)) return 'DD';
    if (/AAC/i.test(a)) return 'AAC';
    if (/Opus/i.test(a)) return 'Opus';
    return 'other';
  }

  // MARK: - Languages: every way a file, a player or TMDB names one → ISO 639-1 ('en', 'pt'...), '' when unknown.

  var LANG3 = {eng: 'en', por: 'pt', pob: 'pt', spa: 'es', fre: 'fr', fra: 'fr', ger: 'de', deu: 'de', ita: 'it', jpn: 'ja',
    kor: 'ko', chi: 'zh', zho: 'zh', yue: 'zh', cmn: 'zh', rus: 'ru', hin: 'hi', ara: 'ar', tur: 'tr', pol: 'pl', ukr: 'uk',
    swe: 'sv', dan: 'da', nor: 'no', nob: 'no', nno: 'no', fin: 'fi', dut: 'nl', nld: 'nl', cze: 'cs', ces: 'cs', hun: 'hu',
    gre: 'el', ell: 'el', heb: 'he', tha: 'th', ind: 'id', vie: 'vi', may: 'ms', msa: 'ms', tam: 'ta', tel: 'te', mal: 'ml',
    kan: 'kn', ben: 'bn', mar: 'mr', per: 'fa', fas: 'fa', rum: 'ro', ron: 'ro', bul: 'bg', hrv: 'hr', srp: 'sr', slv: 'sl',
    slo: 'sk', slk: 'sk', cat: 'ca', est: 'et', lav: 'lv', lit: 'lt', ice: 'is', isl: 'is', fil: 'tl', tgl: 'tl', lat: 'la'};
  var NAMES = {en: 'Inglês', pt: 'Português', es: 'Espanhol', fr: 'Francês', de: 'Alemão', it: 'Italiano', ja: 'Japonês',
    ko: 'Coreano', zh: 'Chinês', ru: 'Russo', hi: 'Hindi', ar: 'Árabe', tr: 'Turco', pl: 'Polonês', uk: 'Ucraniano',
    sv: 'Sueco', da: 'Dinamarquês', no: 'Norueguês', fi: 'Finlandês', nl: 'Holandês', cs: 'Tcheco', hu: 'Húngaro', el: 'Grego',
    he: 'Hebraico', th: 'Tailandês', id: 'Indonésio', vi: 'Vietnamita', ta: 'Tâmil', te: 'Telugo', fa: 'Persa', ro: 'Romeno'};
  function lang(code) {
    var c = String(code || '').toLowerCase().replace(/_/g, '-').split('-')[0];
    if (!c || c === 'und' || c === 'mul' || c === 'zxx' || c === 'mis') return '';
    if (c === 'cn') return 'zh';                          // TMDB's Cantonese
    return c.length === 3 ? LANG3[c] || c : c;
  }
  function langName(c) { return NAMES[c] || ''; }
  // What a stream's name says about its audio: flags (AIOStreams, Torrentio) and the usual release tags.
  var FLAGS = {GB: 'en', US: 'en', BR: 'pt', PT: 'pt', RU: 'ru', IT: 'it', FR: 'fr', ES: 'es', MX: 'es', DE: 'de', JP: 'ja',
    KR: 'ko', IN: 'hi', UA: 'uk', PL: 'pl', CN: 'zh', TW: 'zh', HK: 'zh', TR: 'tr', NL: 'nl', SE: 'sv', DK: 'da', NO: 'no',
    FI: 'fi', CZ: 'cs', HU: 'hu', GR: 'el', IL: 'he', TH: 'th', ID: 'id', VN: 'vi', IR: 'fa', RO: 'ro', SA: 'ar', AE: 'ar'};
  var WORDS = [['en', /\b(ENG|English)\b/i], ['pt', /\b(PT-?BR|Portugu[eê]s|Dublado|DUAL)\b/i], ['ru', /\b(RUS|Russian)\b/i],
    ['it', /\b(ITA|Italian)\b/i], ['fr', /\b(FRENCH|TRUEFRENCH|VFF|VFQ|VF2)\b/i], ['es', /\b(SPA|Spanish|Latino|Castellano|ESP)\b/i],
    ['de', /\b(GER|German)\b/i], ['hi', /\b(HIN|Hindi)\b/i], ['ta', /\b(TAM|Tamil)\b/i], ['te', /\b(TEL|Telugu)\b/i],
    ['ja', /\b(JPN|Japanese)\b/i], ['ko', /\b(KOR|Korean)\b/i], ['pl', /\b(POL|Polish|PLDUB)\b/i], ['uk', /\b(UKR|Ukrainian)\b/i]];
  function langs(text) {
    var out = [], re = /\uD83C([\uDDE6-\uDDFF])\uD83C([\uDDE6-\uDDFF])/g, m;
    while ((m = re.exec(text))) {
      var cc = String.fromCharCode(65 + m[1].charCodeAt(0) - 0xDDE6, 65 + m[2].charCodeAt(0) - 0xDDE6), l = FLAGS[cc];
      if (l && out.indexOf(l) < 0) out.push(l);
    }
    for (var i = 0; i < WORDS.length; i++) if (WORDS[i][1].test(text) && out.indexOf(WORDS[i][0]) < 0) out.push(WORDS[i][0]);
    return out;
  }

  /** Why the TV can't play this stream, or '' when it can. */
  function blocked(s, caps) {
    if (!s.cached && !s.p2p) return 'Não está no cache do TorBox';
    if (s.codec === 'AV1' && !caps.av1) return 'AV1: o stick não decodifica';
    if (caps.audioNone && s.audio.length) {             // Samsung: no DTS or TrueHD decoder at all
      var none = true;
      for (var i = 0; i < s.audio.length; i++) if (caps.audioNone.indexOf(audioKind(s.audio[i])) < 0) none = false;
      if (none) return 'Áudio ' + audioKind(s.audio[0]) + ': a TV não decodifica';
    }
    if (s.hdr.indexOf('DV') >= 0 && s.hdr.indexOf('HDR10') < 0) return 'Só Dolby Vision (perfil ' + (s.dvProfile || 5) + '): a TV não exibe';
    if (s.p2p && s.seeds < 3) return 'Só ' + s.seeds + ' pessoa' + (s.seeds === 1 ? '' : 's') + ' compartilhando: não começa';
    if (s.p2p && caps.p2pMaxGb && s.gb > caps.p2pMaxGb) return String(s.gb).replace('.', ',') + ' GB: não cabe no espaço livre do stick';
    if (s.mbps && s.mbps > caps.maxMbps) return Math.round(s.mbps) + ' Mbps: acima do que o Wi-Fi aguenta';
    if (caps.limit && s.res > caps.limit) return 'Acima da qualidade máxima dos Ajustes';
    return '';
  }

  function score(s, caps) {
    var p = 0;
    p += Math.min(s.res, caps.maxHeight) / 10;            // 1080p and 2160p tie on a 1080p TV
    if (s.res > caps.maxHeight) p -= 30;                  // a 4K file on a 1080p TV: twice the data, slower start, same picture
    var hw = false, soft = false;
    for (var i = 0; i < s.audio.length; i++) {
      var k = audioKind(s.audio[i]);
      if (caps.audioHw.indexOf(k) >= 0) hw = true; else soft = true;
    }
    p += hw ? 30 : soft ? -25 : -60;                      // DTS/TrueHD only: ffmpeg works, but costs CPU and TTFF
    if (s.pt) p += caps.ptAudio ? 40 : 18;
    // A release whose name says its audio is only in a third language (a Russian or Italian dub): last resort.
    if (s.langs.length) {
      var want = [caps.lang, 'en', 'pt'], ok = false;
      for (i = 0; i < s.langs.length; i++) if (s.langs[i] && want.indexOf(s.langs[i]) >= 0) ok = true;
      if (!ok) p -= caps.lang ? 45 : 30;                 // only a third language: a dub nobody here asked for
      if (caps.lang && s.langs.indexOf(caps.lang) >= 0) p += 6;
    }
    var mbps = s.mbps || (s.gb ? s.gb * 8192 / 7200 : 12);  // unknown bitrate: from the size, as if 2 hours long
    var aim = caps.maxHeight >= 2160 ? 25 : 12;           // 8–16 Mbps starts fast and looks good at 1080p; 4K wants more
    p -= Math.abs(mbps - aim) * 0.8;
    p += /REMUX/.test(s.source) ? 2 : /BluRay/.test(s.source) ? 6 : /WEB-DL/.test(s.source) ? 5 : 0;
    if (s.hdr.indexOf('HDR10') >= 0) p += caps.preferSdr ? -20 : 3;
    return p;
  }

  /** {play: [best first], out: [{stream, why}]} */
  function rank(list, caps) {
    var play = [], out = [];
    for (var i = 0; i < list.length; i++) {
      var why = blocked(list[i], caps);
      if (why) out.push({stream: list[i], why: why});
      else { list[i].score = score(list[i], caps); play.push(list[i]); }
    }
    play.sort(function (a, b) { return b.score - a.score; });
    return {play: play, out: out};
  }

  /** The backup sources (torrents): the same rules, plus enough people sharing it and a file that fits the stick. */
  function rankP2P(list, caps) {
    var r = rank(list, caps);
    for (var i = 0; i < r.play.length; i++) {
      var s = r.play[i];
      s.score += Math.log(1 + s.seeds) * 10 - Math.max(0, s.gb - 4) * 5;   // more peers start faster; a smaller file, too
      if (s.res > 1080) s.score -= 25;
    }
    r.play.sort(function (a, b) { return b.score - a.score; });
    return r;
  }

  function resLabel(r) { return r >= 2160 ? '4K' : r + 'p'; }

  /** One line for the menu and the details page: "4K · HDR10 · DD+ 5.1 · 15,8 GB". */
  function label(s) {
    var parts = [resLabel(s.res)];
    if (s.hdr.length) parts.push(s.hdr.join(' + '));
    parts.push(s.audio[0]);
    parts.push(String(s.gb).replace('.', ',') + ' GB');
    return parts.join(' · ');
  }

  /**
   * An AIOStreams stream (its name and description, whatever the formatter) → the fields above, plus what the
   * player needs (url, bingeGroup, file name, size). Tags are read as words, so it works with other formatters too.
   */
  function parse(st) {
    var h = st.behaviorHints || {}, text = (st.name || '') + '\n' + (st.description || st.title || '') + '\n' + (h.filename || '');
    var res = /2160p|\b4K\b|UHD/i.test(text) ? 2160 : /1080p/i.test(text) ? 1080 : /720p/i.test(text) ? 720 : /480p|\bSD\b/i.test(text) ? 480 : 1080;
    var hdr = [];
    if (/\bDV\b|Dolby ?Vision|\bDoVi\b/i.test(text)) hdr.push('DV');
    if (/HDR10\+/i.test(text)) hdr.push('HDR10+');
    if (/HDR10(?!\+)|\bHDR\b/i.test(text)) hdr.push('HDR10');
    var audio = [], tags = [['TrueHD', /TrueHD/i], ['DTS-HD MA', /DTS-HD ?MA/i], ['DTS:X', /DTS[:-]?X/i], ['DTS', /\bDTS\b(?!-HD|:X)/i],
      ['DD+', /DD\+|DDP|E-?AC-?3/i], ['DD', /\bDD\b(?!\+)|\bAC-?3\b/i], ['AAC', /\bAAC\b/i], ['Opus', /\bOpus\b/i]];
    var ch = /\b([257]\.[01])\b/.exec(text), atmos = /Atmos/i.test(text);
    for (var i = 0; i < tags.length; i++) if (tags[i][1].test(text)) audio.push(tags[i][0] + (atmos && i < 5 ? ' Atmos' : '') + (ch ? ' ' + ch[1] : ''));
    if (!audio.length) audio.push('Áudio ' + (ch ? ch[1] : ''));
    var size = /([\d.,]+)\s*(GB|MB)\b/i.exec(text), gb = size ? parseFloat(size[1].replace(',', '.')) / (/MB/i.test(size[2]) ? 1024 : 1) : (h.videoSize || 0) / 1073741824;
    var rate = /([\d.,]+)\s*Mbps/i.exec(text);
    var group = /-([A-Za-z0-9]+)(?:\.\w{2,4})?$/.exec(h.filename || '') || /·\s*([A-Za-z0-9]+)\s*$/m.exec(text);
    return {
      res: res, hdr: hdr, audio: audio, gb: Math.round(gb * 10) / 10,
      mbps: rate ? parseFloat(rate[1].replace(',', '.')) : 0,
      codec: /AV1/i.test(text) ? 'AV1' : /HEVC|[xh]\.?265/i.test(text) ? 'HEVC' : /AVC|[xh]\.?264/i.test(text) ? 'AVC' : '',
      source: /REMUX/i.test(text) ? 'BluRay REMUX' : /Blu-?Ray|BDRip/i.test(text) ? 'BluRay' : /WEB-?DL/i.test(text) ? 'WEB-DL' : /WEB-?Rip/i.test(text) ? 'WEBRip' : '',
      cached: /⚡|\+\]|cached/i.test(st.name || '') || /⚡/.test(text),
      pt: /🇧🇷|\bPT-?BR\b|Portugu[eê]s|\bPOR\b|\bPT\b/i.test(text), langs: langs(text),
      seeds: +((/👤\s*(\d+)/.exec(text) || [])[1] || 0),
      group: group ? group[1] : '', url: st.url, bingeGroup: h.bingeGroup || '', filename: h.filename || '',
      videoHash: h.videoHash || '', videoSize: h.videoSize || 0, raw: st
    };
  }

  return {rank: rank, rankP2P: rankP2P, lang: lang, langName: langName, langs: langs, label: label, resLabel: resLabel, audioKind: audioKind, parse: parse};
})();
