import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lentera/models.dart';
import 'package:lentera/services/text_utils.dart';
import 'package:lentera/services/web_tools.dart';
import 'package:lentera/settings.dart';
import 'package:lentera/storage.dart';
import 'package:lentera/ui/message_view.dart';

void main() {
  test('query ringkas memakai frasa judul', () {
    final v = buildQueryVariants(
        'Attention Is All You Need arxiv 1706.03762 Table 2 BLEU scores WMT 2014 En-De En-Fr transformer base big');
    expect(v.length, 2);
    expect(v[1].startsWith('"Attention Is All You Need"'), isTrue);
  });

  test('link tanpa https terdeteksi', () {
    expect(
        extractUrls('Berikut link papernya arxiv.org/abs/1706.03762 silahkan pelajari'),
        ['https://arxiv.org/abs/1706.03762']);
  });

  group('AppSettings host & URL', () {
    test('IP polos menghasilkan port 1234 dan 8888', () {
      final s = AppSettings()..serverUrl = '192.168.1.14';
      expect(s.pcHost, '192.168.1.14');
      expect(s.apiBase, 'http://192.168.1.14:1234/v1');
      expect(s.helperBase, 'http://192.168.1.14:8888');
    });

    test('port kustom, skema http/v1, dan https didukung', () {
      final s1 = AppSettings()..serverUrl = '192.168.1.14:5000';
      expect(s1.pcHost, '192.168.1.14');
      expect(s1.apiBase, 'http://192.168.1.14:5000/v1');
      expect(s1.helperBase, 'http://192.168.1.14:8888');

      final s2 = AppSettings()..serverUrl = 'http://10.0.0.5:1234/v1';
      expect(s2.pcHost, '10.0.0.5');
      expect(s2.apiBase, 'http://10.0.0.5:1234/v1');
      expect(s2.helperBase, 'http://10.0.0.5:8888');

      final s3 = AppSettings()..serverUrl = 'https://lm.example.com:8443/v1';
      expect(s3.pcHost, 'lm.example.com');
      expect(s3.apiBase, 'https://lm.example.com:8443/v1');
    });
  });

  group('text_utils', () {
    test('splitThink menangani tag lengkap, parsial, dan teks polos', () {
      final full = splitThink('<think>cek fakta</think>Jawabannya 42.');
      expect(full.reasoning, 'cek fakta');
      expect(full.visible, 'Jawabannya 42.');

      final noOpen = splitThink('pertimbangan awal</think>Hasil akhir');
      expect(noOpen.reasoning, 'pertimbangan awal');
      expect(noOpen.visible, 'Hasil akhir');

      final noClose = splitThink('<think>sedang berpikir...');
      expect(noClose.reasoning, 'sedang berpikir...');
      expect(noClose.visible, '');

      final plain = splitThink('Langsung jawab');
      expect(plain.reasoning, '');
      expect(plain.visible, 'Langsung jawab');
    });

    test('parseTextToolCalls dan stripToolCallText', () {
      const xml =
          'Sebentar saya cari.\n<function=web_search><parameter=query>harga rtx 5070</parameter></function>';
      final xmlCalls = parseTextToolCalls(xml);
      expect(xmlCalls.length, 1);
      expect(xmlCalls.first.name, 'web_search');
      expect(xmlCalls.first.arguments, '{"query":"harga rtx 5070"}');
      expect(stripToolCallText(xml).trim(), 'Sebentar saya cari.');

      const jsonCall =
          'Hasilnya:\n<tool_call>{"name":"fetch_url","arguments":{"url":"https://example.com"}}</tool_call>';
      final jsonCalls = parseTextToolCalls(jsonCall);
      expect(jsonCalls.length, 1);
      expect(jsonCalls.first.name, 'fetch_url');
      expect(stripToolCallText(jsonCall).trim(), 'Hasilnya:');
    });

    test('looksLikeWebQuestion membedakan pertanyaan fakta dan tugas menulis/kode', () {
      expect(looksLikeWebQuestion('Berapa harga RTX 5070 terbaru di Indonesia?'), isTrue);
      expect(looksLikeWebQuestion('Tuliskan puisi tentang senja'), isFalse);
      expect(looksLikeWebQuestion('Perbaiki kode ```dart\nvoid main() {}\n```'), isFalse);
      expect(looksLikeWebQuestion('Apakah kamu bisa membantu saya?'), isFalse);
    });

    test('parseRewrittenQueries dan normalizeUrl', () {
      final qs = parseRewrittenQueries('EN: Claude Sonnet release date\nID: tanggal rilis Claude Sonnet');
      expect(qs, ['Claude Sonnet release date', 'tanggal rilis Claude Sonnet']);
      expect(normalizeUrl('https://www.Example.com/path/to/page/?a=1'),
          'example.com/path/to/page?a=1');
    });
  });

  test('focusText memilih bagian yang mengandung kata kunci dalam urutan asli', () {
    final p1 = List.filled(25, 'Paragraf pengantar umum tentang sejarah komputer modern.').join(' ');
    final p2 = List.filled(25, 'Detail benchmark BLEU table transformer mencapai 28.4 pada WMT14.').join(' ');
    final p3 = List.filled(25, 'Kesimpulan penutup artikel tanpa angka khusus.').join(' ');
    final res = focusText('$p1\n$p2\n$p3', ['bleu', '28.4', 'wmt14'], 1600);
    expect(res.contains('28.4'), isTrue);
    expect(res.length <= 1850, isTrue);
  });

  group('message_view helpers', () {
    test('splitMarkdownTables memisahkan tabel GFM dan mengabaikan pipe di blok kode', () {
      const md = '''
Paragraf pembuka.

| Model | Skor |
| --- | --- |
| A | 90 |
| B | 95 |

```bash
echo "a | b"
| bukan | tabel |
| --- | --- |
```
''';
      final segs = splitMarkdownTables(md);
      final tables = segs.where((s) => s.isTable).toList();
      expect(tables.length, 1);
      expect(tables.first.header, ['Model', 'Skor']);
      expect(tables.first.rows, [
        ['A', '90'],
        ['B', '95'],
      ]);
    });

    test('dropTrailingSources, citedSources, stripCitations, dan siteName', () {
      final s1 = SourceRef(
          n: 1,
          title: 'Transformer - Wikipedia',
          url: 'https://en.wikipedia.org/wiki/Transformer');
      final s2 = SourceRef(
          n: 2,
          title: 'Artikel Lain',
          url: 'https://example.co.id/artikel');
      const raw = 'Model ini sangat cepat [1].\n\nSumber:\n- [1] Wikipedia\n- [2] Example\n';
      final cleaned = dropTrailingSources(raw);
      expect(cleaned, 'Model ini sangat cepat [1].');
      expect(citedSources(cleaned, [s1, s2]), [s1]);
      expect(stripCitations(cleaned), 'Model ini sangat cepat.');
      expect(siteName(s1), 'Wikipedia');
      expect(siteName(s2), 'Example');
    });
  });

  group('ConversationStore', () {
    test('simpan, muat berurutan, tahan file korup, hapus, dan bersihkan lampiran yatim', () async {
      final tmp = await Directory.systemTemp.createTemp('lentera_store_test_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });

      final attDir = Directory('${tmp.path}/attachments')..createSync(recursive: true);
      final usedImg = File('${attDir.path}/used.jpg')..writeAsStringSync('img');
      final pendingImg = File('${attDir.path}/pending.jpg')..writeAsStringSync('pending');
      final orphanImg = File('${attDir.path}/orphan.jpg')..writeAsStringSync('orphan');

      final store = ConversationStore(baseDir: tmp, enableLegacyMigration: false);
      final c1 = Conversation(
        id: 'c1',
        title: 'Lama',
        updated: DateTime(2026, 1, 1),
        messages: [
          ChatMessage(
            role: 'user',
            content: 'Halo',
            attachments: [
              Attachment(name: 'u.jpg', kind: AttachmentKind.image, imagePaths: [usedImg.path]),
            ],
          ),
        ],
      );
      final c2 = Conversation(
        id: 'c2',
        title: 'Baru',
        updated: DateTime(2026, 2, 1),
        messages: [
          ChatMessage(role: 'user', content: 'Apa kabar?', generationMs: 1200),
        ],
      );

      await store.saveOne(c1);
      await store.saveOne(c2);

      // Tambah satu file korup untuk memastikan loadAll tetap berhasil.
      await File('${tmp.path}/conversations/corrupt.json').writeAsString('{broken json');

      final loaded = await store.loadAll();
      expect(loaded.map((c) => c.id).toList(), ['c2', 'c1']);

      await store.cleanupOrphanAttachments(loaded, keepPaths: [pendingImg.path], attachmentsDir: attDir);
      expect(await usedImg.exists(), isTrue);
      expect(await pendingImg.exists(), isTrue);
      expect(await orphanImg.exists(), isFalse);

      await store.deleteOne('c1');
      final afterDelete = await store.loadAll();
      expect(afterDelete.map((c) => c.id).toList(), ['c2']);

      // Uji pruneExcess
      final list = [c2, c1];
      await store.pruneExcess(list, maxCount: 1);
      expect(list.length, 1);
      expect(list.first.id, 'c2');
    });
  });
}
