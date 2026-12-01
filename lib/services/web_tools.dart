import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import '../settings.dart';
import 'text_utils.dart';

class SearchHit {
  SearchHit({
    required this.title,
    required this.url,
    this.snippet = '',
    this.origin = '',
    this.engine = '',
  });

  final String title;
  String url;
  String snippet;
  final String origin; // web | news | wikipedia | arxiv | arxiv-id
  final String engine; // nama mesin yang menemukan hasil ini
  double score = 0;
  String? pageText;
}

class SearchOutcome {
  SearchOutcome({
    required this.variants,
    required this.hits,
    required this.dropped,
    required this.errors,
    required this.summary,
    this.searchMs = 0,
    this.readMs = 0,
  });

  /// Lama tahap pencarian dan tahap membaca halaman (milidetik).
  final int searchMs;
  final int readMs;

  final List<String> variants;
  final List<SearchHit> hits;
  final int dropped;
  final List<String> errors;

  /// Status tiap sumber, mis. "DuckDuckGo ✓8 · Berita ✓5 · Wikipedia ✓2".
  final String summary;
}

class PageContent {
  PageContent({
    required this.url,
    required this.title,
    required this.text,
    this.via = '',
  });

  final String url;
  final String title;
  final String text;
  final String via;
}

class ArxivEntry {
  ArxivEntry({
    required this.id,
    required this.version,
    required this.title,
    required this.summary,
    required this.authors,
    required this.published,
    required this.updated,
  });

  final String id;
  final String version;
  final String title;
  final String summary;
  final List<String> authors;
  final String published;
  final String updated;

  String get absUrl => 'https://arxiv.org/abs/$id';
}

final RegExp arxivIdRe = RegExp(r'\b(\d{4}\.\d{4,5})(?:v\d+)?\b');

/// Pencarian web + pembaca halaman.
///
/// Yang membuatnya lebih akurat daripada "kirim query model apa adanya":
///  * query dipecah jadi versi asli + versi ringkas (frasa judul + kata kunci)
///  * beberapa sumber dijalankan paralel (backend web, Wikipedia, arXiv)
///  * hasil yang tidak nyambung dibuang lewat skor relevansi
///  * halaman teratas dibuka dan hanya bagian relevan yang dikirim ke model
class WebTools {
  WebTools(this.settings);

  final AppSettings settings;
  final http.Client _client = http.Client();

  void dispose() => _client.close();

  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  Map<String, String> get _baseHeaders => {
        'User-Agent': _ua,
        'Accept-Language': 'id-ID,id;q=0.9,en-US;q=0.8,en;q=0.7',
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      };

  Future<http.Response> _get(
    Uri u, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 15),
  }) =>
      _client.get(u, headers: {..._baseHeaders, ...?headers}).timeout(timeout);

  String _body(http.Response r) => utf8.decode(r.bodyBytes, allowMalformed: true);

  /// Menunggu semua [fs], tetapi tidak lebih lama dari [d]. Yang belum selesai
  /// ditinggalkan (hasilnya diabaikan), jadi satu sumber lambat tidak menahan jawaban.
  Future<void> _upTo(Iterable<Future<void>> fs, Duration d) {
    final list = [for (final f in fs) f.then<void>((_) {}, onError: (_) {})];
    if (list.isEmpty) return Future.value();
    return Future.any([Future.wait(list), Future.delayed(d)]);
  }

  /// Menunggu sampai semua selesai, atau [hard] habis, atau sudah ada [minDone]
  /// yang selesai lalu [grace] berlalu. Dipakai untuk membaca beberapa halaman:
  /// halaman yang masih lambat dilewati dan cuplikan hasil cari dipakai sebagai gantinya.
  Future<void> _waitSoft(
    List<Future<void>> fs, {
    required Duration hard,
    required int minDone,
    required Duration grace,
  }) {
    if (fs.isEmpty) return Future.value();
    final c = Completer<void>();
    Timer? graceTimer;
    late final Timer hardTimer;
    void finish() {
      graceTimer?.cancel();
      hardTimer.cancel();
      if (!c.isCompleted) c.complete();
    }

    hardTimer = Timer(hard, finish);
    var done = 0;
    for (final f in fs) {
      f.then<void>((_) {}, onError: (_) {}).whenComplete(() {
        done++;
        if (done >= fs.length) {
          finish();
        } else if (done >= minDone) {
          graceTimer ??= Timer(grace, finish);
        }
      });
    }
    return c.future;
  }

  // -------------------------------------------------------------------------
  // SEARCH
  // -------------------------------------------------------------------------

  /// [context] = pesan user, dipakai untuk deteksi bahasa & kebutuhan berita terkini.
  Future<SearchOutcome> search(String query, {String context = ''}) async {
    final sw = Stopwatch()..start();
    final q = query.trim();
    final variants = buildQueryVariants(q);
    // Kata seperti "terbaru"/"minggu ini" jarang muncul di judul berita,
    // jadi tidak dipakai untuk menilai relevansi.
    final allKws = keywords(q);
    final topical = allKws.where((k) => !_recencyWords.contains(k)).toList();
    final kws = topical.isEmpty ? allKws : topical;
    final phrase = findTitlePhrase(q) ??
        RegExp(r'"([^"]+)"').firstMatch(q)?.group(1);
    final recent = _recentRe.hasMatch('$q $context');
    final indo = looksIndonesian('$q $context');
    final errors = <String>[];
    final failed = <String>{};

    Future<List<SearchHit>> guard(
        String label, Future<List<SearchHit>> Function() f) async {
      try {
        // Batas waktu per sumber: sumber yang macet tidak boleh menahan pencarian.
        return await f().timeout(Duration(seconds: label == 'Web' ? 10 : 6));
      } catch (e) {
        failed.add(label);
        errors.add('$label: $e');
        return <SearchHit>[];
      }
    }

    final wikiQuery = phrase ?? kws.take(4).join(' ');
    final newsQuery = variants.length > 1 ? variants.last : q;
    final arxivId = arxivIdRe.firstMatch(q)?.group(1);

    // Web = sumber utama (ditunggu); sumber tambahan (berita, Wikipedia, arXiv, ...)
    // jalan paralel dan hanya diberi waktu tambahan singkat setelah Web selesai.
    final webFutures = <Future<List<SearchHit>>>[
      // Tavily/Brave berkuota: cukup 1 panggilan per pencarian (bukan per variasi query).
      for (final v in (_quotaBackend ? variants.take(1) : variants))
        guard('Web', () => _webSearch(v, recent)),
    ];
    final extraFutures = <Future<List<SearchHit>>>[
      guard('Berita', () => _bingNews(newsQuery.replaceAll('"', ''), indo)),
      if (recent) guard('GDELT', () => _gdelt(kws, indo)),
      if (recent)
        guard('Google News', () => _googleNews(newsQuery.replaceAll('"', ''), indo)),
      if (wikiQuery.isNotEmpty && !recent)
        guard('Wikipedia', () => _wikipedia(wikiQuery, indo)),
      if (arxivId != null)
        guard('arXiv', () => _arxivById(arxivId))
      else if (_looksAcademic(q))
        guard('arXiv', () => _arxivSearch(phrase, kws)),
    ];

    final webLists = await Future.wait(webFutures);
    final extraLists = List<List<SearchHit>>.generate(extraFutures.length, (_) => []);
    await _upTo([
      for (var i = 0; i < extraFutures.length; i++)
        extraFutures[i].then((v) => extraLists[i] = v),
    ], const Duration(milliseconds: 1200));

    final lists = [...webLists, ...extraLists];

    // Hitung hasil mentah per mesin untuk ditampilkan.
    final counts = <String, int>{};
    for (final list in lists) {
      for (final h in list) {
        counts[h.engine] = (counts[h.engine] ?? 0) + 1;
      }
    }

    // Gabungkan & hilangkan duplikat.
    final seen = <String, SearchHit>{};
    for (final list in lists) {
      for (final h in list) {
        final key = normalizeUrl(h.url);
        if (key.isEmpty) continue;
        final existing = seen[key];
        if (existing == null) {
          seen[key] = h;
        } else if (existing.snippet.length < h.snippet.length) {
          existing.snippet = h.snippet;
        }
      }
    }

    final all = seen.values.toList();
    for (final h in all) {
      h.score = _score(h, kws, phrase, recent);
    }
    final threshold = kws.length <= 2 ? 0.5 : 0.3;
    final kept = all
        .where((h) => h.score >= (h.origin == 'news' ? threshold - 0.12 : threshold))
        .toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    final top = kept.take(8).toList();

    // Ubah link Google News jadi URL artikel asli agar isinya bisa dibaca.
    final gn = top.where((h) => h.url.contains('news.google.com')).take(4).toList();
    await _upTo([
      for (final h in gn)
        decodeGoogleNews(h.url).then((real) {
          if (real != null) h.url = real;
        }),
    ], const Duration(seconds: 4));

    final searchMs = sw.elapsedMilliseconds;

    // Buka beberapa halaman teratas dan ambil bagian yang relevan.
    final readable = top.where((h) => !h.url.contains('news.google.com')).toList();
    // Baca 1 halaman lebih banyak dari target, lalu berhenti begitu target tercapai
    // (+ jeda singkat). Halaman yang lambat dilewati; cuplikan hasil cari tetap dipakai.
    final want = min(settings.pagesToRead, readable.length);
    final n = want == 0 ? 0 : min(want + 1, readable.length);
    await _waitSoft(
      [for (var i = 0; i < n; i++) _fillPage(readable[i], kws)],
      hard: const Duration(seconds: 9),
      minDone: want,
      grace: const Duration(milliseconds: 1500),
    );

    final parts = <String>[
      for (final e in counts.entries) '${e.key} ✓${e.value}',
      for (final f in failed)
        if (!(f == 'Web'
            ? counts.keys.any(_webEngines.contains)
            : counts.containsKey(f)))
          '$f ✗',
    ];

    return SearchOutcome(
      variants: variants,
      hits: top,
      dropped: all.length - kept.length,
      searchMs: searchMs,
      readMs: sw.elapsedMilliseconds - searchMs,
      errors: errors,
      summary: parts.join(' · ') +
          (errors.isEmpty ? '' : '\nDetail error: ${errors.join(' | ')}'),
    );
  }

  static const _recencyWords = {
    'berita', 'terbaru', 'terkini', 'minggu', 'hari', 'bulan', 'tahun', 'sekarang',
    'saat', 'kabar', 'update', 'latest', 'news', 'today', 'week', 'this', 'breaking',
    'current', 'recent', 'kemarin', 'barusan', 'yesterday',
  };

  bool get _quotaBackend =>
      settings.searchBackend == 'tavily' || settings.searchBackend == 'brave';

  static const _webEngines = {'DuckDuckGo', 'Bing', 'SearXNG', 'Brave', 'Tavily'};


  static final RegExp _recentRe = RegExp(
    r'\b(terbaru|terkini|hari ini|kemarin|minggu ini|bulan ini|tahun ini|sekarang|saat ini|barusan|berita|kabar|isu|viral|update|latest|today|yesterday|this week|news|breaking|current|20(2[5-9]))\b',
    caseSensitive: false,
  );

  bool _looksAcademic(String q) => RegExp(
        r'\b(arxiv|paper|jurnal|journal|preprint|makalah|penelitian|research|study|studi|benchmark|dataset)\b',
        caseSensitive: false,
      ).hasMatch(q);

  double _score(SearchHit h, List<String> kws, String? phrase, bool recent) {
    if (h.origin == 'arxiv-id') return 10;
    if (kws.isEmpty) return 1;
    final title = h.title.toLowerCase();
    final text = '$title ${h.snippet.toLowerCase()} ${h.url.toLowerCase()}';
    var matched = 0;
    var inTitle = 0;
    for (final k in kws) {
      if (text.contains(k)) matched++;
      if (title.contains(k)) inTitle++;
    }
    final denom = min(kws.length, 6);
    var s = min(1.0, matched / denom) + 0.2 * min(1.0, inTitle / denom);
    if (phrase != null && text.contains(phrase.toLowerCase())) s += 0.6;
    if (h.origin == 'arxiv') s += 0.1;
    // Situs resmi biasanya memuat nama produk/organisasi di domainnya.
    final host = (Uri.tryParse(h.url)?.host ?? '').toLowerCase();
    for (final k in kws) {
      if (k.length >= 4 && host.contains(k)) {
        s += 0.25;
        break;
      }
    }
    if (h.origin == 'news' && recent) s += 0.2;
    if (h.origin == 'wikipedia' && recent) s -= 0.1;
    return s;
  }

  Future<void> _fillPage(SearchHit h, List<String> kws) async {
    try {
      final p = await fetchPage(h.url, focus: kws, budget: 1800, quick: true)
          .timeout(const Duration(seconds: 10));
      h.pageText = p.text;
    } catch (_) {
      // Snippet tetap dipakai jika halaman gagal dibuka.
    }
  }

  /// Mencoba mesin pilihan, lalu DuckDuckGo, lalu Bing, sampai ada hasil.
  Future<List<SearchHit>> _webSearch(String q, bool recent) async {
    final chain = <String>[
      if (const ['searxng', 'brave', 'tavily'].contains(settings.searchBackend))
        settings.searchBackend,
      'duckduckgo',
      'bing',
    ];
    final errs = <String>[];
    for (final engine in chain) {
      try {
        final List<SearchHit> r;
        switch (engine) {
          case 'searxng':
            r = await _searxng(q);
            break;
          case 'brave':
            r = await _brave(q);
            break;
          case 'tavily':
            r = await _tavily(q);
            break;
          case 'duckduckgo':
            r = await _duckduckgo(q, recent);
            break;
          default:
            r = await _bing(q, recent);
        }
        if (r.isNotEmpty) return r;
        errs.add('$engine kosong');
      } catch (e) {
        errs.add('$engine: $e');
      }
    }
    throw Exception(errs.join('; '));
  }

  Future<List<SearchHit>> _duckduckgo(String q, bool recent) async {
    final out = <SearchHit>[];
    try {
      final r = await _client
          .post(
            Uri.parse('https://html.duckduckgo.com/html/'),
            headers: {
              ..._baseHeaders,
              'Content-Type': 'application/x-www-form-urlencoded',
            },
            body: {'q': q, 'kl': 'wt-wt', if (recent) 'df': 'm'},
          )
          .timeout(const Duration(seconds: 12));
      final doc = html_parser.parse(_body(r));
      for (final res in doc.querySelectorAll('.result')) {
        if (res.classes.contains('result--ad')) continue;
        final a = res.querySelector('a.result__a');
        if (a == null) continue;
        final url = _unwrapDdg(a.attributes['href'] ?? '');
        if (url.isEmpty) continue;
        out.add(SearchHit(
          title: collapseWs(a.text),
          url: url,
          snippet: collapseWs(res.querySelector('.result__snippet')?.text ?? ''),
          origin: 'web',
          engine: 'DuckDuckGo',
        ));
      }
    } catch (_) {}
    if (out.isNotEmpty) return out;

    // Cadangan: versi "lite".
    final r = await _get(
        Uri.https('lite.duckduckgo.com', '/lite/', {'q': q, if (recent) 'df': 'm'}),
        timeout: const Duration(seconds: 12));
    final doc = html_parser.parse(_body(r));
    final links = doc.querySelectorAll('a.result-link');
    final snippets = doc.querySelectorAll('td.result-snippet');
    for (var i = 0; i < links.length; i++) {
      final url = _unwrapDdg(links[i].attributes['href'] ?? '');
      if (url.isEmpty) continue;
      out.add(SearchHit(
        title: collapseWs(links[i].text),
        url: url,
        snippet: i < snippets.length ? collapseWs(snippets[i].text) : '',
        origin: 'web',
        engine: 'DuckDuckGo',
      ));
    }
    if (out.isEmpty) throw Exception('diblokir atau tanpa hasil');
    return out;
  }

  String _unwrapDdg(String href) {
    var h = href.trim();
    if (h.isEmpty) return '';
    if (h.startsWith('//')) h = 'https:$h';
    final u = Uri.tryParse(h);
    if (u == null) return '';
    if (u.host.contains('duckduckgo.com')) {
      final target = u.queryParameters['uddg'];
      if (target == null || target.isEmpty) return '';
      if (target.contains('duckduckgo.com/y.js')) return '';
      return target;
    }
    return h.startsWith('http') ? h : '';
  }

  Future<List<SearchHit>> _bing(String q, bool recent) async {
    final r = await _get(
      Uri.https('www.bing.com', '/search', {
        'q': q,
        'setlang': 'id',
        'cc': 'ID',
        if (recent) 'filters': 'ex1:"ez3"', // sebulan terakhir
      }),
      headers: {'Accept': 'text/html'},
      timeout: const Duration(seconds: 12),
    );
    final doc = html_parser.parse(_body(r));
    final out = <SearchHit>[];
    for (final li in doc.querySelectorAll('li.b_algo')) {
      final a = li.querySelector('h2 a');
      if (a == null) continue;
      final url = _unwrapBing(a.attributes['href'] ?? '');
      if (url.isEmpty) continue;
      final p = li.querySelector('.b_caption p') ?? li.querySelector('p');
      out.add(SearchHit(
        title: collapseWs(a.text),
        url: url,
        snippet: collapseWs(p?.text ?? ''),
        origin: 'web',
        engine: 'Bing',
      ));
    }
    return out;
  }

  /// Link Bing berbentuk bing.com/ck/a?...&u=a1<base64 url>; kembalikan URL aslinya.
  String _unwrapBing(String href) {
    final u = Uri.tryParse(href.trim());
    if (u == null) return '';
    if (u.host.endsWith('bing.com')) {
      var p = u.queryParameters['u'] ?? u.queryParameters['url'] ?? '';
      if (p.startsWith('http')) return p;
      if (p.startsWith('a1')) p = p.substring(2);
      if (p.isEmpty) return '';
      try {
        final url = utf8.decode(base64Url.decode(base64Url.normalize(p)));
        return url.startsWith('http') ? url : '';
      } catch (_) {
        return '';
      }
    }
    return href.startsWith('http') ? href : '';
  }

  // -------------------------------------------------------------------------
  // BERITA
  // -------------------------------------------------------------------------

  static List<Map<String, String>> _parseRss(String xml) {
    final out = <Map<String, String>>[];
    for (final m in RegExp(r'<item>([\s\S]*?)</item>').allMatches(xml)) {
      final e = m.group(1)!;
      String tag(String t) {
        final raw = RegExp('<$t(?:\\s[^>]*)?>([\\s\\S]*?)</$t>')
                .firstMatch(e)
                ?.group(1) ??
            '';
        return stripTags(raw.replaceAll(RegExp(r'<!\[CDATA\[|\]\]>'), ''));
      }

      out.add({
        'title': tag('title'),
        'link': tag('link'),
        'description': tag('description'),
        'pubDate': tag('pubDate'),
        'source': tag('News:Source').isNotEmpty ? tag('News:Source') : tag('source'),
      });
    }
    return out;
  }

  static String _shortDate(String pubDate) {
    final m = RegExp(r'(\d{1,2}) (\w{3}) (\d{4})').firstMatch(pubDate);
    return m == null ? '' : '${m.group(1)} ${m.group(2)} ${m.group(3)}';
  }

  Future<List<SearchHit>> _bingNews(String q, bool indo) async {
    final r = await _get(
      Uri.https('www.bing.com', '/news/search', {
        'q': q,
        'format': 'rss',
        if (indo) 'setlang': 'id',
        if (indo) 'cc': 'ID',
      }),
      timeout: const Duration(seconds: 12),
    );
    if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
    final out = <SearchHit>[];
    for (final it in _parseRss(_body(r)).take(10)) {
      final link = it['link'] ?? '';
      final real = Uri.tryParse(link)?.queryParameters['url'] ?? link;
      if (!real.startsWith('http')) continue;
      final date = _shortDate(it['pubDate'] ?? '');
      final src = it['source'] ?? '';
      out.add(SearchHit(
        title: it['title'] ?? real,
        url: real,
        snippet: [
          if (date.isNotEmpty || src.isNotEmpty)
            '(${[src, date].where((x) => x.isNotEmpty).join(', ')})',
          it['description'] ?? '',
        ].join(' ').trim(),
        origin: 'news',
        engine: 'Berita',
      ));
    }
    return out;
  }

  /// GDELT: indeks berita global gratis (tanpa key) dengan URL artikel asli.
  Future<List<SearchHit>> _gdelt(List<String> kws, bool indo) async {
    final terms = kws
        .map((k) => k.replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), ''))
        .where((k) => k.length >= 3)
        .take(3)
        .toList();
    if (terms.isEmpty) return [];
    final query = '${terms.join(' ')}${indo ? ' sourcelang:indonesian' : ''}';
    final r = await _get(
      Uri.https('api.gdeltproject.org', '/api/v2/doc/doc', {
        'query': query,
        'mode': 'artlist',
        'format': 'json',
        'maxrecords': '15',
        'timespan': '7d',
        'sort': 'datedesc',
      }),
      timeout: const Duration(seconds: 15),
    );
    if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
    dynamic j;
    try {
      j = jsonDecode(_body(r));
    } catch (_) {
      final t = collapseWs(_body(r));
      throw Exception(t.length > 120 ? t.substring(0, 120) : t);
    }
    final arts = (j is Map ? j['articles'] : null) as List? ?? [];
    final out = <SearchHit>[];
    for (final a in arts) {
      if (a is! Map) continue;
      final url = a['url']?.toString() ?? '';
      if (!url.startsWith('http')) continue;
      final d = a['seendate']?.toString() ?? '';
      final date = d.length >= 8
          ? '${d.substring(0, 4)}-${d.substring(4, 6)}-${d.substring(6, 8)}'
          : '';
      final dom = a['domain']?.toString() ?? '';
      out.add(SearchHit(
        title: collapseWs(a['title']?.toString() ?? url),
        url: url,
        snippet: '(${[dom, date].where((x) => x.isNotEmpty).join(', ')})',
        origin: 'news',
        engine: 'GDELT',
      ));
    }
    return out;
  }

  /// Mengubah link news.google.com/rss/articles/… menjadi URL artikel asli
  /// (lewat endpoint internal Google News; bisa berubah sewaktu-waktu).
  Future<String?> decodeGoogleNews(String url) async {
    try {
      final u = Uri.parse(url);
      final segs = u.pathSegments;
      final i = segs.indexOf('articles');
      if (i < 0 || i + 1 >= segs.length) return null;
      final id = segs[i + 1];

      final page = await _get(Uri.parse('https://news.google.com/articles/$id'),
          timeout: const Duration(seconds: 10));
      final doc = html_parser.parse(_body(page));
      final el = doc.querySelector('[data-n-a-sg]');
      final sg = el?.attributes['data-n-a-sg'];
      final ts = el?.attributes['data-n-a-ts'];
      if (sg == null || ts == null) return null;

      final inner =
          '["garturlreq",[["X","X",["X","X"],null,null,1,1,"US:en",null,1,null,null,null,null,null,0,1],"X","X",1,[1,1,1],1,1,null,0,0,null,0],"$id",$ts,"$sg"]';
      final freq = jsonEncode([
        [
          ['Fbv4je', inner]
        ]
      ]);
      final r = await _client
          .post(
            Uri.parse('https://news.google.com/_/DotsSplashUi/data/batchexecute'),
            headers: {
              ..._baseHeaders,
              'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8',
            },
            body: 'f.req=${Uri.encodeQueryComponent(freq)}',
          )
          .timeout(const Duration(seconds: 10));
      final parts = _body(r).split('\n\n');
      if (parts.length < 2) return null;
      final data = jsonDecode(parts[1]) as List;
      final payload = (data.first as List)[2] as String;
      final real = (jsonDecode(payload) as List)[1] as String;
      return real.startsWith('http') ? real : null;
    } catch (_) {
      return null;
    }
  }

  /// Google News: sangat terkini, tapi link-nya redirect Google sehingga
  /// isi artikel tidak dibaca (hanya judul, sumber, tanggal).
  Future<List<SearchHit>> _googleNews(String q, bool indo) async {
    final params = indo
        ? {'q': '$q when:30d', 'hl': 'id', 'gl': 'ID', 'ceid': 'ID:id'}
        : {'q': '$q when:30d', 'hl': 'en-US', 'gl': 'US', 'ceid': 'US:en'};
    final r = await _get(Uri.https('news.google.com', '/rss/search', params),
        timeout: const Duration(seconds: 12));
    if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
    final out = <SearchHit>[];
    for (final it in _parseRss(_body(r)).take(8)) {
      final link = it['link'] ?? '';
      if (!link.startsWith('http')) continue;
      final date = _shortDate(it['pubDate'] ?? '');
      final src = it['source'] ?? '';
      out.add(SearchHit(
        title: it['title'] ?? link,
        url: link,
        snippet: '(${[src, date].where((x) => x.isNotEmpty).join(', ')})',
        origin: 'news',
        engine: 'Google News',
      ));
    }
    return out;
  }

  Future<List<SearchHit>> _searxng(String q) async {
    // Pencarian "SearXNG" memakai Lentera Server di PC (alamat dari satu kolom "Alamat PC").
    var base = settings.helperBase;
    if (base.isEmpty) throw Exception('Alamat PC belum diisi');
    if (!base.startsWith('http')) base = 'http://$base';
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (!await _ensurePcUp(base)) {
      throw Exception('Lentera Server tidak terjangkau');
    }
    final u = Uri.parse('$base/search')
        .replace(queryParameters: {'q': q, 'format': 'json'});
    final r = await _get(u, timeout: const Duration(seconds: 8));
    if (r.statusCode != 200) {
      throw Exception('SearXNG HTTP ${r.statusCode} (pastikan format json aktif)');
    }
    final j = jsonDecode(_body(r));
    final results = (j is Map ? j['results'] : null) as List? ?? [];
    return [
      for (final e in results.take(10))
        if (e is Map && e['url'] != null)
          SearchHit(
            title: collapseWs(e['title']?.toString() ?? ''),
            url: e['url'].toString(),
            snippet: collapseWs(e['content']?.toString() ?? ''),
            origin: 'web',
            engine: 'SearXNG',
          ),
    ];
  }

  Future<List<SearchHit>> _brave(String q) async {
    final key = settings.braveKey.trim();
    if (key.isEmpty) throw Exception('API key Brave belum diisi');
    final r = await _get(
      Uri.https('api.search.brave.com', '/res/v1/web/search', {'q': q, 'count': '10'}),
      headers: {'Accept': 'application/json', 'X-Subscription-Token': key},
    );
    if (r.statusCode != 200) throw Exception('Brave HTTP ${r.statusCode}');
    final j = jsonDecode(_body(r));
    final web = j is Map ? j['web'] : null;
    final results = (web is Map ? web['results'] : null) as List? ?? [];
    return [
      for (final e in results)
        if (e is Map && e['url'] != null)
          SearchHit(
            title: stripTags(e['title']?.toString() ?? ''),
            url: e['url'].toString(),
            snippet: stripTags(e['description']?.toString() ?? ''),
            origin: 'web',
            engine: 'Brave',
          ),
    ];
  }

  Future<List<SearchHit>> _tavily(String q) async {
    final key = settings.tavilyKey.trim();
    if (key.isEmpty) throw Exception('API key Tavily belum diisi');
    final r = await _client
        .post(
          Uri.parse('https://api.tavily.com/search'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $key',
          },
          body: jsonEncode({
            'api_key': key,
            'query': q,
            'max_results': 10,
            'search_depth': 'basic',
          }),
        )
        .timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) throw Exception('Tavily HTTP ${r.statusCode}');
    final j = jsonDecode(_body(r));
    final results = (j is Map ? j['results'] : null) as List? ?? [];
    return [
      for (final e in results)
        if (e is Map && e['url'] != null)
          SearchHit(
            title: collapseWs(e['title']?.toString() ?? ''),
            url: e['url'].toString(),
            snippet: collapseWs(e['content']?.toString() ?? ''),
            origin: 'web',
            engine: 'Tavily',
          ),
    ];
  }

  Future<List<SearchHit>> _wikipedia(String q, bool indo) async {
    final langs = indo ? ['id', 'en'] : ['en'];

    Future<List<SearchHit>> one(String lang) async {
      final out = <SearchHit>[];
      final u = Uri.https('$lang.wikipedia.org', '/w/api.php', {
        'action': 'query',
        'list': 'search',
        'srsearch': q.replaceAll('"', ''),
        'format': 'json',
        'srlimit': '3',
        'utf8': '1',
      });
      final r = await _get(u, timeout: const Duration(seconds: 6));
      if (r.statusCode != 200) return out;
      final j = jsonDecode(_body(r));
      final query = j is Map ? j['query'] : null;
      final list = (query is Map ? query['search'] : null) as List? ?? [];
      for (final s in list) {
        if (s is! Map) continue;
        final title = s['title']?.toString() ?? '';
        if (title.isEmpty) continue;
        out.add(SearchHit(
          title: '$title — Wikipedia',
          url:
              'https://$lang.wikipedia.org/wiki/${Uri.encodeComponent(title.replaceAll(' ', '_'))}',
          snippet: stripTags(s['snippet']?.toString() ?? ''),
          origin: 'wikipedia',
          engine: 'Wikipedia',
        ));
      }
      return out;
    }

    // Bahasa dicari paralel (sebelumnya berurutan).
    final results = await Future.wait([
      for (final l in langs) one(l).then((v) => v, onError: (_) => <SearchHit>[]),
    ]);
    return [for (final r in results) ...r];
  }

  // -------------------------------------------------------------------------
  // arXiv
  // -------------------------------------------------------------------------

  Future<List<ArxivEntry>> _arxivQuery(Map<String, String> params) async {
    final r = await _get(Uri.https('export.arxiv.org', '/api/query', params),
        timeout: const Duration(seconds: 20));
    if (r.statusCode != 200) throw Exception('arXiv HTTP ${r.statusCode}');
    return parseArxivFeed(_body(r));
  }

  Future<List<SearchHit>> _arxivById(String id) async {
    final entries = await _arxivQuery({'id_list': id});
    return [
      for (final e in entries)
        SearchHit(
          title: '${e.title} (arXiv:${e.id})',
          url: e.absUrl,
          snippet: e.summary,
          origin: 'arxiv-id',
          engine: 'arXiv',
        ),
    ];
  }

  Future<List<SearchHit>> _arxivSearch(String? phrase, List<String> kws) async {
    final terms = kws
        .where((k) => !{'arxiv', 'paper', 'jurnal', 'journal', 'makalah'}.contains(k))
        .take(5)
        .toList();
    final sq = phrase != null
        ? 'ti:"$phrase"'
        : terms.map((k) => 'all:$k').join(' AND ');
    if (sq.isEmpty) return [];
    final entries = await _arxivQuery({'search_query': sq, 'max_results': '3'});
    return [
      for (final e in entries)
        SearchHit(
          title: '${e.title} (arXiv:${e.id})',
          url: e.absUrl,
          snippet: e.summary,
          origin: 'arxiv',
          engine: 'arXiv',
        ),
    ];
  }

  static List<ArxivEntry> parseArxivFeed(String xml) {
    final out = <ArxivEntry>[];
    for (final m in RegExp(r'<entry>([\s\S]*?)</entry>').allMatches(xml)) {
      final e = m.group(1)!;
      String tag(String t) => stripTags(
          RegExp('<$t(?:\\s[^>]*)?>([\\s\\S]*?)</$t>').firstMatch(e)?.group(1) ?? '');
      final idUrl = tag('id');
      final idm = RegExp(r'abs/(\S+?)(?:v(\d+))?$').firstMatch(idUrl);
      final title = tag('title');
      if (idm == null || title.isEmpty || title == 'Error') continue;
      out.add(ArxivEntry(
        id: idm.group(1)!,
        version: idm.group(2) != null ? 'v${idm.group(2)}' : '',
        title: title,
        summary: tag('summary'),
        authors: RegExp(r'<name>([\s\S]*?)</name>')
            .allMatches(e)
            .map((a) => stripTags(a.group(1)!))
            .toList(),
        published: tag('published'),
        updated: tag('updated'),
      ));
    }
    return out;
  }

  // -------------------------------------------------------------------------
  // FETCH
  // -------------------------------------------------------------------------

  Future<PageContent> fetchPage(
    String rawUrl, {
    List<String> focus = const [],
    int budget = 8000,
    bool quick = false, // true = dipakai saat pencarian: batas waktu pendek, tanpa Jina
  }) async {
    var url = rawUrl.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'https://$url';
    }

    final ax = RegExp(r'arxiv\.org/(?:abs|pdf|html)/(\S+?)(?:v\d+)?(?:\.pdf)?/?$')
        .firstMatch(url.split('?').first.split('#').first);
    if (ax != null) return _fetchArxivPaper(ax.group(1)!, focus, budget);

    // Utamakan pembaca di PC (Trafilatura → Crawl4AI): lebih bersih, bisa membaca
    // halaman yang isinya dimuat JavaScript, dan tidak diblokir seperti dari HP.
    final viaPc = await _readViaPc(url, focus, budget, quick);
    if (viaPc != null) return viaPc;

    http.Response r;
    try {
      r = await _get(Uri.parse(url), timeout: Duration(seconds: quick ? 7 : 20));
    } catch (e) {
      if (settings.useJina && !quick) return _jina(url, focus, budget);
      rethrow;
    }

    if (r.statusCode >= 400) {
      if (settings.useJina && !quick) return _jina(url, focus, budget);
      throw Exception('HTTP ${r.statusCode}');
    }

    final ct = (r.headers['content-type'] ?? '').toLowerCase();
    if (ct.contains('pdf')) {
      if (settings.useJina && !quick) return _jina(url, focus, budget);
      throw Exception(
          'Halaman berupa PDF. Aktifkan Jina Reader di Pengaturan untuk membaca PDF.');
    }

    final body = _body(r);
    if (ct.contains('html') || body.trimLeft().startsWith('<')) {
      final doc = html_parser.parse(body);
      final title = collapseWs(doc.querySelector('title')?.text ?? '');
      final text = extractMainText(doc);
      if (text.length < 400 && settings.useJina && !quick) {
        try {
          return await _jina(url, focus, budget);
        } catch (_) {}
      }
      return PageContent(
        url: url,
        title: title.isEmpty ? url : title,
        text: focusText(text, focus, budget),
      );
    }

    return PageContent(url: url, title: url, text: focusText(body, focus, budget));
  }

  /// Jika PC tidak terjangkau (mis. di luar rumah), lewati PC selama 2 menit
  /// supaya setiap bacaan tidak menunggu timeout.
  static DateTime? _pcDownUntil;

  /// Server PC terakhir terbukti hidup sampai waktu ini; selama itu cek 2 detik
  /// sebelum tiap bacaan dilewati.
  static DateTime? _pcUpUntil;

  /// Hasil mentah /read per URL (10 menit). Dua query yang menemukan URL yang sama,
  /// atau pertanyaan lanjutan, tidak membaca halaman dua kali.
  static final Map<String, ({DateTime at, Future<Map<String, dynamic>?> f})> _pcRaw = {};

  /// Mengosongkan cache status & bacaan PC (dipanggil saat alamat PC diganti atau dites).
  static void resetPcStatus() {
    _pcDownUntil = null;
    _pcUpUntil = null;
    _pcRaw.clear();
  }

  /// Mengecek apakah Lentera Server di PC terjangkau (hasilnya di-cache 60 detik
  /// jika hidup, atau 2 menit jika sedang tidak terjangkau).
  Future<bool> _ensurePcUp(String base) async {
    final down = _pcDownUntil;
    if (down != null && DateTime.now().isBefore(down)) return false;
    final up = _pcUpUntil;
    if (up != null && DateTime.now().isBefore(up)) return true;
    try {
      final r = await _client
          .get(Uri.parse('$base/'))
          .timeout(const Duration(seconds: 2));
      if (r.statusCode == 200) {
        _pcUpUntil = DateTime.now().add(const Duration(seconds: 60));
        _pcDownUntil = null;
        return true;
      }
    } catch (_) {}
    _pcDownUntil = DateTime.now().add(const Duration(minutes: 2));
    _pcUpUntil = null;
    return false;
  }

  /// Cek koneksi & fitur aktif Lentera Server (:8888) untuk halaman Pengaturan.
  Future<({bool ok, List<String> features, Map<String, bool> capabilities, String? error})>
      checkHelperServer() async {
    final base = settings.helperBase;
    if (base.isEmpty) {
      return (
        ok: false,
        features: const <String>[],
        capabilities: const <String, bool>{},
        error: 'Alamat PC belum diisi.',
      );
    }
    try {
      final r = await _client
          .get(Uri.parse('$base/'))
          .timeout(const Duration(seconds: 3));
      if (r.statusCode != 200) {
        return (
          ok: false,
          features: const <String>[],
          capabilities: const <String, bool>{},
          error: 'HTTP ${r.statusCode}',
        );
      }
      _pcDownUntil = null;
      _pcUpUntil = DateTime.now().add(const Duration(seconds: 60));
      final j = jsonDecode(_body(r));
      final features = <String>[
        if (j is Map && j['features'] is List)
          for (final f in j['features'] as List) f.toString(),
      ];
      final caps = <String, bool>{};
      if (j is Map && j['capabilities'] is Map) {
        for (final e in (j['capabilities'] as Map).entries) {
          caps[e.key.toString()] = e.value == true;
        }
      }
      return (ok: true, features: features, capabilities: caps, error: null);
    } catch (e) {
      return (
        ok: false,
        features: const <String>[],
        capabilities: const <String, bool>{},
        error: '$e',
      );
    }
  }

  Future<PageContent?> _readViaPc(
      String url, List<String> focus, int budget, bool quick) async {
    final base = settings.helperBase;
    if (base.isEmpty || url.contains('news.google.com')) return null;
    if (!await _ensurePcUp(base)) return null;

    final key = '${quick ? 'q' : 'f'}|$url';
    final now = DateTime.now();
    final hit = _pcRaw[key];
    Future<Map<String, dynamic>?> raw;
    if (hit != null && now.difference(hit.at) < const Duration(minutes: 10)) {
      raw = hit.f;
    } else {
      if (_pcRaw.length > 120) _pcRaw.clear();
      raw = _pcReadRaw(base, url, quick).then((v) {
        if (v == null) _pcRaw.remove(key); // kegagalan tidak disimpan
        return v;
      });
      _pcRaw[key] = (at: now, f: raw);
    }

    final j = await raw;
    if (j == null) return null; // PC tidak terjangkau / gagal → baca langsung dari HP
    final text = j['text']?.toString() ?? '';
    final title = j['title']?.toString() ?? '';
    return PageContent(
      url: url,
      title: title.isEmpty ? url : title,
      text: focusText(text, focus, budget),
      via: j['via']?.toString() ?? 'PC',
    );
  }

  Future<Map<String, dynamic>?> _pcReadRaw(String base, String url, bool quick) async {
    if (!await _ensurePcUp(base)) return null;
    try {
      final r = await _get(
        Uri.parse('$base/read').replace(queryParameters: {
          'url': url,
          if (quick) 'fast': '1', // tanpa Crawl4AI/browser: lebih cepat
        }),
        timeout: Duration(seconds: quick ? 12 : 45),
      );
      if (r.statusCode != 200) return null; // server lama tanpa /read → 404
      final j = jsonDecode(_body(r));
      if (j is! Map) return null;
      final text = j['text']?.toString() ?? '';
      if (text.trim().length < 200) return null;
      return Map<String, dynamic>.from(j);
    } catch (_) {
      return null;
    }
  }

  Future<String> _jinaRaw(String url) async {
    final r = await _get(Uri.parse('https://r.jina.ai/$url'),
        headers: {'Accept': 'text/plain'},
        timeout: const Duration(seconds: 45));
    if (r.statusCode != 200) throw Exception('Jina Reader HTTP ${r.statusCode}');
    return _body(r);
  }

  Future<PageContent> _jina(String url, List<String> focus, int budget) async {
    final text = await _jinaRaw(url);
    final title =
        RegExp(r'^Title:\s*(.+)$', multiLine: true).firstMatch(text)?.group(1)?.trim();
    return PageContent(
      url: url,
      title: title ?? url,
      text: focusText(text, focus, budget),
      via: 'Jina Reader',
    );
  }

  Future<PageContent> _fetchArxivPaper(
      String id, List<String> focus, int budget) async {
    ArxivEntry? meta;
    try {
      final list = await _arxivQuery({'id_list': id});
      if (list.isNotEmpty) meta = list.first;
    } catch (_) {}

    var body = '';
    var via = '';
    for (final cand in [
      'https://arxiv.org/html/$id',
      'https://ar5iv.labs.arxiv.org/html/$id',
    ]) {
      try {
        final r = await _get(Uri.parse(cand), timeout: const Duration(seconds: 30));
        if (r.statusCode != 200) continue;
        final t = extractMainText(html_parser.parse(_body(r)));
        if (t.length > 2000) {
          body = t;
          via = Uri.parse(cand).host;
          break;
        }
      } catch (_) {}
    }
    if (body.isEmpty && settings.useJina) {
      try {
        body = await _jinaRaw('https://arxiv.org/pdf/$id');
        via = 'PDF via Jina Reader';
      } catch (_) {}
    }

    final head = StringBuffer();
    if (meta != null) {
      head.writeln('Judul: ${meta.title}');
      if (meta.authors.isNotEmpty) head.writeln('Penulis: ${meta.authors.join(', ')}');
      head.writeln('arXiv: ${meta.id}'
          '${meta.version.isNotEmpty ? ' (versi terbaru: ${meta.version}, diperbarui ${meta.updated.split('T').first})' : ''}'
          ', pertama terbit ${meta.published.split('T').first}');
      head.writeln('\nAbstrak (versi terbaru):\n${meta.summary}');
    }
    if (body.isEmpty) {
      head.writeln('\n(Teks lengkap paper tidak berhasil diambil; hanya abstrak.)');
    } else {
      head.writeln('\nIsi paper (sumber: $via; bagian yang paling relevan):');
    }
    final headText = head.toString();
    final rest = max(1500, budget - headText.length);

    return PageContent(
      url: 'https://arxiv.org/abs/$id',
      title: meta != null ? '${meta.title} (arXiv:$id)' : 'arXiv:$id',
      text: body.isEmpty ? headText : '$headText\n${focusText(body, focus, rest)}',
      via: via.isEmpty ? 'arXiv API' : via,
    );
  }
}

// ---------------------------------------------------------------------------
// Ekstraksi teks halaman
// ---------------------------------------------------------------------------

bool _inside(dom.Element e, String tag) {
  var p = e.parent;
  while (p != null) {
    if (p.localName == tag) return true;
    p = p.parent;
  }
  return false;
}

String extractMainText(dom.Document doc) {
  const junk = [
    'script', 'style', 'noscript', 'svg', 'nav', 'footer', 'aside', 'form',
    'iframe', 'button', 'select', '[role=navigation]', '[aria-hidden=true]',
    '.sidebar', '.navbar', '.menu', '.footer', '.cookie', '.cookies',
    '.advert', '.ads', '.share', '.related', '.comments', '.mw-editsection',
    '.reference', '.ltx_page_footer', '.ltx_page_header',
  ];
  for (final sel in junk) {
    try {
      for (final e in doc.querySelectorAll(sel)) {
        e.remove();
      }
    } catch (_) {}
  }

  final root = doc.querySelector('article') ??
      doc.querySelector('main') ??
      doc.querySelector('[role=main]') ??
      doc.querySelector('#content') ??
      doc.body;
  if (root == null) return '';

  // Rumus MathML → teks alternatif (penting untuk paper di arXiv/ar5iv).
  for (final m in root.querySelectorAll('math')) {
    final alt = m.attributes['alttext'];
    m.replaceWith(dom.Text(' ${alt ?? collapseWs(m.text)} '));
  }

  final blocks = <String>[];
  for (final el in root.querySelectorAll(
      'h1, h2, h3, h4, p, li, pre, blockquote, table, figcaption, dt, dd, .ltx_para')) {
    final tag = el.localName ?? '';
    if (tag != 'table' && _inside(el, 'table')) continue;
    if (tag == 'table') {
      if (_inside(el, 'table')) continue;
      final rows = <String>[];
      for (final tr in el.querySelectorAll('tr')) {
        final cells = tr
            .querySelectorAll('th, td')
            .map((c) => collapseWs(c.text))
            .toList();
        if (cells.any((c) => c.isNotEmpty)) rows.add(cells.join(' | '));
      }
      if (rows.isNotEmpty) blocks.add(rows.join('\n'));
      continue;
    }
    if (el.classes.contains('ltx_para')) {
      if (el.querySelector('p') != null) continue; // p di dalamnya sudah diambil
    }
    if ((tag == 'li' || tag == 'blockquote' || tag == 'dd') &&
        el.querySelector('p') != null) {
      continue;
    }
    if (tag == 'p' && _inside(el, 'li')) continue;
    final t = tag == 'pre' ? el.text.trim() : collapseWs(el.text);
    if (t.isEmpty) continue;
    if (tag.startsWith('h') && tag.length == 2) {
      blocks.add('## $t');
    } else if (tag == 'li') {
      blocks.add('• $t');
    } else {
      blocks.add(t);
    }
  }

  var text = blocks.join('\n');
  if (text.length < 300) text = collapseWs(root.text);
  return text;
}

int _count(String hay, String needle) {
  var c = 0;
  var i = hay.indexOf(needle);
  while (i != -1) {
    c++;
    i = hay.indexOf(needle, i + needle.length);
  }
  return c;
}

/// Jika teks terlalu panjang, ambil potongan yang paling relevan dengan kata
/// kunci (tetap dalam urutan aslinya) sampai batas karakter.
String focusText(String text, List<String> kws, int budget) {
  final t = text.trim();
  if (t.length <= budget) return t;
  if (kws.isEmpty) return capText(t, budget);

  // Pecah baris yang sangat panjang.
  final lines = <String>[];
  for (final l in t.split('\n')) {
    final s = l.trim();
    if (s.isEmpty) continue;
    for (var i = 0; i < s.length; i += 700) {
      lines.add(s.substring(i, min(s.length, i + 700)));
    }
  }

  // Gabungkan jadi potongan ±700 karakter.
  final chunks = <String>[];
  var buf = StringBuffer();
  for (final l in lines) {
    if (buf.isNotEmpty && buf.length + l.length > 700) {
      chunks.add(buf.toString());
      buf = StringBuffer();
    }
    buf.writeln(l);
  }
  if (buf.isNotEmpty) chunks.add(buf.toString());

  final scores = List<double>.filled(chunks.length, 0);
  for (var i = 0; i < chunks.length; i++) {
    final lc = chunks[i].toLowerCase();
    var s = 0.0;
    for (final k in kws) {
      final c = _count(lc, k);
      if (c > 0) s += 1 + 0.3 * min(c, 5);
    }
    if (chunks[i].contains(' | ')) s *= 1.25; // tabel sering berisi angka
    scores[i] = s;
  }

  final order = List<int>.generate(chunks.length, (i) => i)
    ..sort((a, b) => scores[b].compareTo(scores[a]));

  final picked = <int>{0};
  var used = chunks[0].length;
  for (final i in order) {
    if (scores[i] <= 0) break;
    if (picked.contains(i)) continue;
    if (used + chunks[i].length > budget) continue;
    picked.add(i);
    used += chunks[i].length;
  }

  final sorted = picked.toList()..sort();
  final sb = StringBuffer();
  int? prev;
  for (final i in sorted) {
    if (prev != null && i != prev + 1) sb.writeln('[…]');
    sb.write(chunks[i]);
    prev = i;
  }
  return capText(sb.toString().trim(), budget + 200);
}
