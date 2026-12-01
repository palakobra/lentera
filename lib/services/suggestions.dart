import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'text_utils.dart';

/// Satu saran di layar awal. [label] yang tampil, [prompt] yang diisi ke kolom input.
class Suggestion {
  const Suggestion(this.label, this.prompt, {this.fresh = false});
  final String label;
  final String prompt;

  /// true = diambil dari berita terbaru hari ini.
  final bool fresh;
}

/// Saran topik yang berganti setiap kali dibuka: campuran berita terkini
/// (Google News Indonesia) dan ide pertanyaan umum yang diacak.
class SuggestionService {
  static final _rnd = Random();

  static const _evergreen = [
    'Jelaskan cara kerja AI generatif dengan bahasa sederhana',
    'Buatkan rencana belajar Flutter 30 hari',
    'Apa perbedaan reksa dana, saham, dan deposito?',
    'Ide bisnis sampingan modal kecil yang realistis',
    'Tips produktif kerja dari rumah',
    'Rangkum paper arxiv.org/abs/1706.03762',
    'Bandingkan Flutter dan React Native untuk aplikasi Android',
    'Resep masakan rumahan cepat untuk makan malam',
    'Cara membuat test case yang baik untuk aplikasi mobile',
    'Jelaskan inflasi dan dampaknya ke harga kebutuhan sehari-hari',
    'Apa saja tanda HP perlu ganti baterai?',
    'Ide konten TikTok untuk jualan online',
    'Cara menulis caption produk yang menarik',
    'Jelaskan perbedaan RAM, VRAM, dan penyimpanan',
    'Tips latihan vokal untuk pemula',
    'Rekomendasi buku pengembangan diri dan alasannya',
    'Cara mengatur keuangan gaji bulanan',
    'Apa itu model bahasa lokal dan kelebihannya?',
    'Buatkan checklist sebelum rilis aplikasi',
    'Jelaskan cara kerja internet dari HP sampai server',
    'Tempat wisata alam yang cocok untuk keluarga di Jawa',
    'Bagaimana cara kerja mesin pencari?',
    'Buatkan template email profesional untuk follow-up',
    'Apa itu GGUF dan kuantisasi model AI?',
  ];

  /// Saran awal tanpa internet: 4 ide acak.
  static List<Suggestion> offline() {
    final pool = List.of(_evergreen)..shuffle(_rnd);
    return [for (final t in pool.take(4)) Suggestion(t, t)];
  }

  /// 2 berita terbaru + 2 ide acak. Jika berita gagal diambil, 4 ide acak.
  static Future<List<Suggestion>> load() async {
    final ideas = List.of(_evergreen)..shuffle(_rnd);
    List<String> heads = [];
    try {
      heads = await _headlines();
    } catch (_) {}
    heads.shuffle(_rnd);
    final news = [
      for (final h in heads.take(2))
        Suggestion(h, 'Jelaskan berita ini dan konteksnya: "$h"', fresh: true),
    ];
    return [
      ...news,
      for (final t in ideas.take(4 - news.length)) Suggestion(t, t),
    ];
  }

  static Future<List<String>> _headlines() async {
    final r = await http
        .get(
          Uri.https('news.google.com', '/rss', {'hl': 'id', 'gl': 'ID', 'ceid': 'ID:id'}),
          headers: {'User-Agent': 'Mozilla/5.0'},
        )
        .timeout(const Duration(seconds: 6));
    if (r.statusCode != 200) return [];
    final xml = utf8.decode(r.bodyBytes, allowMalformed: true);
    final out = <String>[];
    for (final m in RegExp(r'<item>[\s\S]*?<title>([\s\S]*?)</title>').allMatches(xml)) {
      var t = stripTags(m.group(1)!.replaceAll(RegExp(r'<!\[CDATA\[|\]\]>'), ''));
      // "Judul berita - Nama Media" → buang nama media
      final dash = t.lastIndexOf(' - ');
      if (dash > 20) t = t.substring(0, dash);
      if (t.length >= 15) out.add(t);
    }
    return out.take(20).toList();
  }
}
