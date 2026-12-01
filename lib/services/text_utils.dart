import 'dart:convert';

import 'package:html/parser.dart' as html_parser;

// ---------------------------------------------------------------------------
// Kata kunci & query
// ---------------------------------------------------------------------------

const Set<String> stopwords = {
  // English
  'a', 'an', 'the', 'is', 'are', 'was', 'were', 'be', 'been', 'of', 'to',
  'in', 'on', 'for', 'and', 'or', 'with', 'by', 'at', 'from', 'as', 'it',
  'this', 'that', 'these', 'those', 'what', 'which', 'who', 'how', 'why',
  'when', 'where', 'do', 'does', 'did', 'can', 'could', 'should', 'would',
  'you', 'your', 'i', 'me', 'my', 'we', 'our', 'all', 'any', 'about', 'into',
  'than', 'then', 'there', 'their', 'its', 'if', 'not', 'no', 'so', 'please',
  'tell', 'explain', 'give', 'find', 'search', 'show', 'vs',
  // Indonesia
  'yang', 'dan', 'di', 'ke', 'dari', 'untuk', 'dengan', 'pada', 'ini', 'itu',
  'apa', 'apakah', 'bagaimana', 'kenapa', 'mengapa', 'siapa', 'kapan',
  'dimana', 'adalah', 'ialah', 'atau', 'juga', 'saja', 'sudah', 'belum',
  'akan', 'bisa', 'dapat', 'tidak', 'tak', 'ada', 'saya', 'aku', 'kamu',
  'anda', 'kita', 'kami', 'mereka', 'dia', 'nya', 'tolong', 'coba', 'cari',
  'carikan', 'jelaskan', 'berikan', 'tentang', 'mengenai', 'secara', 'oleh',
  'sebagai', 'dalam', 'lebih', 'paling', 'sangat', 'agar', 'supaya', 'jika',
  'kalau', 'karena', 'lalu', 'kemudian', 'bahwa', 'hal', 'para', 'silahkan',
  'silakan', 'mohon', 'berapa', 'gimana', 'dong', 'ya', 'sih', 'aja', 'nih',
  'link', 'berikut', 'pelajari', 'baca', 'buka', 'lihat',
};

/// Kata yang jarang membantu mesin pencari (dibuang dari query ringkas).
const Set<String> noiseWords = {
  'table', 'tabel', 'score', 'scores', 'skor', 'parameter', 'parameters',
  'million', 'juta', 'billion', 'miliar', 'model', 'models', 'base', 'big',
  'result', 'results', 'hasil', 'angka', 'number', 'numbers', 'detail',
  'details', 'exact', 'persis', 'akurat', 'accurate', 'official', 'resmi',
  'lengkap', 'complete', 'full', 'data', 'info', 'informasi', 'information',
  'versi', 'version', 'section', 'bagian', 'figure', 'gambar',
};

const Set<String> _indoMarkers = {
  'yang', 'dan', 'di', 'dari', 'untuk', 'dengan', 'apa', 'bagaimana',
  'kenapa', 'adalah', 'tidak', 'harga', 'cara', 'terbaru', 'berapa',
};

List<String> keywords(String text) {
  final cleaned = text
      .toLowerCase()
      .replaceAll(RegExp(r'https?://\S+'), ' ')
      .replaceAll(RegExp(r'[^\p{L}\p{N}.\-\s]', unicode: true), ' ');
  final out = <String>[];
  for (var t in cleaned.split(RegExp(r'\s+'))) {
    t = t.replaceAll(RegExp(r'^[.\-]+|[.\-]+$'), '');
    if (t.length < 2 || stopwords.contains(t)) continue;
    if (!out.contains(t)) out.add(t);
  }
  return out;
}

bool looksIndonesian(String text) {
  final words = text.toLowerCase().split(RegExp(r'\W+'));
  return words.where(_indoMarkers.contains).isNotEmpty;
}

const Set<String> _connectors = {
  'of', 'the', 'a', 'an', 'and', 'for', 'in', 'on', 'to', 'are', 'is',
  'with', 'via', 'from', 'at', 'by',
};

/// Mencari frasa judul (rangkaian kata berhuruf kapital, mis. "Attention Is
/// All You Need") agar bisa dicari sebagai frasa persis.
String? findTitlePhrase(String q) {
  final words = q.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.length < 4) return null;

  bool isCap(String w) {
    final c = w.replaceAll(RegExp(r'^[^\p{L}]+', unicode: true), '');
    if (c.isEmpty) return false;
    final first = c.substring(0, 1);
    return first == first.toUpperCase() && first != first.toLowerCase();
  }

  List<String> trimTail(List<String> run) {
    final r = List<String>.of(run);
    while (r.isNotEmpty && _connectors.contains(r.last.toLowerCase())) {
      r.removeLast();
    }
    return r;
  }

  var best = <String>[];
  var cur = <String>[];
  for (final w in words) {
    if (isCap(w)) {
      cur.add(w);
    } else if (cur.isNotEmpty && _connectors.contains(w.toLowerCase())) {
      cur.add(w);
    } else {
      cur = [];
    }
    final t = trimTail(cur);
    if (t.length > best.length) best = t;
  }
  if (best.length < 3 || best.length > words.length * 0.7) return null;
  final phrase = best
      .join(' ')
      .replaceAll(RegExp(r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$', unicode: true), '');
  return phrase.isEmpty ? null : phrase;
}

bool _isBareNumber(String k) =>
    RegExp(r'^\d+([.,]\d+)?$').hasMatch(k) &&
    !RegExp(r'^(19|20)\d{2}$').hasMatch(k) &&
    !RegExp(r'^\d{4}\.\d{4,5}$').hasMatch(k);

/// Membuat variasi query: (1) versi asli yang dirapikan, (2) versi ringkas
/// berisi frasa judul + maksimal beberapa kata kunci inti.
List<String> buildQueryVariants(String q) {
  final clean = q.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (clean.isEmpty) return [];
  final words = clean.split(' ');
  final v1 = words.length > 10 ? words.take(10).join(' ') : clean;

  final phrases = <String>[];
  final used = <String>{};
  for (final m in RegExp(r'"([^"]+)"').allMatches(clean)) {
    final p = m.group(1)!.trim();
    if (p.isNotEmpty && used.add(p.toLowerCase())) phrases.add(p);
  }
  final title = findTitlePhrase(clean);
  if (title != null && used.add(title.toLowerCase())) phrases.add(title);

  final phraseWords = used.expand((p) => p.split(' ')).toSet();
  final kws = keywords(clean)
      .where((k) =>
          !phraseWords.contains(k) && !noiseWords.contains(k) && !_isBareNumber(k))
      .toList();

  final parts = <String>[for (final p in phrases) '"$p"'];
  parts.addAll(kws.take(phrases.isEmpty ? 6 : 3));
  final v2 = parts.join(' ');

  final out = <String>[v1];
  if (v2.isNotEmpty && v2.toLowerCase() != v1.toLowerCase()) out.add(v2);
  return out;
}

// ---------------------------------------------------------------------------
// URL
// ---------------------------------------------------------------------------

final RegExp _urlRe = RegExp(
  r'''(https?://[^\s<>"'\])]+)|(\b(?:[a-z0-9-]+\.)+(?:com|org|net|io|ai|dev|id|co|edu|gov|info|app|me|ly|to|xyz|tech|site|news|wiki)(?:/[^\s<>"'\])]*)?)''',
  caseSensitive: false,
);

List<String> extractUrls(String text) {
  final out = <String>[];
  for (final m in _urlRe.allMatches(text)) {
    var u = m.group(0)!;
    u = u.replaceAll(RegExp(r'[.,;:!?]+$'), '');
    if (!u.startsWith('http')) {
      // Hindari salah tangkap seperti "file.io" di tengah kalimat tanpa path.
      if (!u.contains('/') && u.split('.').length < 2) continue;
      u = 'https://$u';
    }
    if (!out.contains(u)) out.add(u);
  }
  return out;
}

String normalizeUrl(String u) {
  final p = Uri.tryParse(u.trim());
  if (p == null || p.host.isEmpty) return '';
  var host = p.host.toLowerCase();
  if (host.startsWith('www.')) host = host.substring(4);
  var path = p.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  final q = p.hasQuery ? '?${p.query}' : '';
  return '$host$path$q';
}

// ---------------------------------------------------------------------------
// Teks
// ---------------------------------------------------------------------------

String stripTags(String s) {
  if (!s.contains('<') && !s.contains('&')) return s.trim();
  return collapseWs(html_parser.parseFragment(s).text ?? '');
}

String collapseWs(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

String capText(String s, int max) =>
    s.length <= max ? s : '${s.substring(0, max)}\n…(dipotong)';

class ThinkSplit {
  const ThinkSplit(this.reasoning, this.visible);
  final String reasoning;
  final String visible;
}

/// Memisahkan blok <think>…</think> dari jawaban (untuk model seperti Qwen).
ThinkSplit splitThink(String raw) {
  final open = raw.indexOf('<think>');
  final close = raw.indexOf('</think>');
  if (open == -1 && close == -1) return ThinkSplit('', raw);
  if (open == -1) {
    return ThinkSplit(raw.substring(0, close).trim(),
        raw.substring(close + 8).trimLeft());
  }
  if (close == -1 || close < open) {
    return ThinkSplit(raw.substring(open + 7).trim(), raw.substring(0, open));
  }
  return ThinkSplit(
    raw.substring(open + 7, close).trim(),
    (raw.substring(0, open) + raw.substring(close + 8)).trimLeft(),
  );
}

final RegExp _toolCallRe = RegExp(r'<tool_call>\s*([\s\S]*?)\s*</tool_call>');

class ParsedCall {
  ParsedCall(this.name, this.arguments);
  final String name;
  final String arguments;
}

/// Cadangan jika server tidak mem-parsing tool call dan model menulisnya
/// sebagai teks <tool_call>{...}</tool_call>.
List<ParsedCall> parseTextToolCalls(String text) {
  final out = <ParsedCall>[];
  // Format XML ala Qwen: <function=nama><parameter=x>nilai</parameter></function>
  for (final m in _xmlFnRe.allMatches(text)) {
    final args = <String, String>{
      for (final p in _xmlParamRe.allMatches(m.group(2)!))
        p.group(1)!: p.group(2)!.trim(),
    };
    out.add(ParsedCall(m.group(1)!, jsonEncode(args)));
  }
  if (out.isNotEmpty) return out;
  for (final m in _toolCallRe.allMatches(text)) {
    try {
      final j = jsonDecode(m.group(1)!);
      if (j is! Map) continue;
      final name = j['name']?.toString() ?? '';
      final args = j['arguments'] ?? j['parameters'] ?? {};
      if (name.isEmpty) continue;
      out.add(ParsedCall(name, args is String ? args : jsonEncode(args)));
    } catch (_) {}
  }
  return out;
}

final RegExp _xmlFnRe = RegExp(r'<function=([\w.\-]+)>([\s\S]*?)</function>');
final RegExp _xmlParamRe = RegExp(r'<parameter=([\w.\-]+)>([\s\S]*?)</parameter>');

String stripToolCallText(String s) => s
    .replaceAll(_toolCallRe, '')
    .replaceAll(_xmlFnRe, '')
    .replaceAll(RegExp(r'<tool_call>[\s\S]*$'), '')
    .replaceAll(RegExp(r'<function=[\s\S]*$'), '')
    .replaceAll('</tool_call>', '');

// ---------------------------------------------------------------------------
// Token
// ---------------------------------------------------------------------------

/// Perkiraan kasar: ±3,5 karakter per token (campuran Indonesia/Inggris).
int estimateTokens(String s) => s.isEmpty ? 0 : (s.length / 3.5).ceil();

/// 850 → "850", 3240 → "3.2K", 12800 → "13K".
String fmtTokens(int n) {
  if (n < 1000) return '$n';
  if (n < 10000) return '${(n / 1000).toStringAsFixed(1)}K';
  return '${(n / 1000).round()}K';
}


final RegExp _needsWebRe = RegExp(
  r'\b(kapan|siapa|berapa|dimana|di mana|kemana|apa itu|apakah|apa saja|apa yang|bagaimana|kenapa|mengapa|when|who|whom|what|where|which|how much|how many|how long|harga|rilis|release|versi|terbaru|terkini|latest|skor|jadwal|cuaca|kurs|berita|news|update|ranking|peringkat|review|spesifikasi|specs?)\b',
  caseSensitive: false,
);

/// Perkiraan kasar: apakah pesan ini pertanyaan fakta yang perlu dicari di web.
/// Sengaja hati-hati agar obrolan biasa, kode, dan tugas menulis tidak memicu pencarian.
bool looksLikeWebQuestion(String text) {
  final s = text.trim();
  if (s.length < 10 || s.contains('```')) return false;
  if (RegExp(
          r'^(tulis|tuliskan|buatkan|buat|terjemahkan|translate|rangkum|ringkas|perbaiki|refactor|koreksi|write|fix|rewrite|summari[sz]e)\b',
          caseSensitive: false)
      .hasMatch(s)) {
    return false;
  }
  // Pesan yang ditujukan ke asisten sendiri ("kamu bisa...", "can you...").
  if (RegExp(r'\b(kamu|anda|kau|you)\b', caseSensitive: false).hasMatch(s)) return false;
  return s.contains('?') || _needsWebRe.hasMatch(s);
}

/// Membaca balasan model berformat "EN: ...\nID: ..." menjadi daftar query.
List<String> parseRewrittenQueries(String reply) {
  final out = <String>[];
  final seen = <String>{};
  for (final line in reply.split('\n')) {
    final m = RegExp(r'^\s*(?:EN|ID)\s*[:：]\s*(.+)$', caseSensitive: false).firstMatch(line);
    if (m == null) continue;
    var q = m.group(1)!.trim().replaceAll(RegExp(r'^[`"\u0027<]+|[`"\u0027>.]+$'), '').trim();
    final words = q.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.length < 2) continue;
    if (words.length > 10) q = words.take(10).join(' ');
    if (seen.add(q.toLowerCase())) out.add(q);
  }
  return out;
}

/// Jawaban yang pada dasarnya menyerah ("tidak ditemukan", "not found", dst).
final RegExp giveUpRe = RegExp(
  r'(tidak (berhasil |dapat |bisa )?(ditemukan|menemukan|disebutkan|tersedia|memuat|terdapat)|belum (ditemukan|tersedia|dirilis secara)|tidak ada informasi|could not find|couldn.t find|not (been )?found|no information)',
  caseSensitive: false,
);
