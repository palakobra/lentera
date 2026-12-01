import 'dart:convert';

import '../models.dart';
import '../settings.dart';
import 'attachments.dart';
import 'llm_client.dart';
import 'text_utils.dart';
import 'web_tools.dart';

/// Menjalankan satu giliran jawaban: auto-baca link, loop tool call, streaming.
class Agent {
  Agent(this.settings)
      : llm = LlmClient(settings),
        web = WebTools(settings);

  final AppSettings settings;
  final LlmClient llm;
  final WebTools web;
  bool _cancelled = false;

  // Catatan waktu per tahap (milidetik) untuk ditampilkan di bawah pill pencarian.
  int _searchMs = 0;
  int _readMs = 0;
  int _genMs = 0;
  int _thinkMs = 0;
  int _writeMs = 0;

  static String _sec(int ms) => (ms / 1000).toStringAsFixed(1);

  /// Batas panjang "berpikir" per langkah di mode singkat (±1.000 token).
  static const thinkBudgetChars = 3500;

  void cancel() {
    _cancelled = true;
    llm.cancel();
  }

  void dispose() => web.dispose();

  static final List<Map<String, dynamic>> toolSpecs = [
    {
      'type': 'function',
      'function': {
        'name': 'web_search',
        'description':
            'Cari informasi terkini di web. Aplikasi otomatis membuka beberapa halaman teratas '
                'dan mengembalikan cuplikan yang relevan beserta nomor sumber. '
                'Tulis query 2-6 kata kunci inti, seperti orang mengetik di Google.',
        'parameters': {
          'type': 'object',
          'properties': {
            'query': {
              'type': 'string',
              'description':
                  'Kata kunci singkat, mis. "Attention Is All You Need paper" atau "harga RTX 5070 Indonesia". '
                      'Jangan masukkan angka yang ingin diverifikasi atau kalimat panjang.',
            },
          },
          'required': ['query'],
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'fetch_url',
        'description':
            'Buka dan baca isi sebuah halaman web, artikel, atau paper (arXiv didukung penuh, '
                'termasuk tabel). Gunakan jika user memberi link atau kamu tahu URL sumber yang tepat.',
        'parameters': {
          'type': 'object',
          'properties': {
            'url': {'type': 'string', 'description': 'URL lengkap halaman.'},
            'focus': {
              'type': 'string',
              'description':
                  'Opsional: hal spesifik yang dicari di halaman, mis. "BLEU English-French Table 2".',
            },
          },
          'required': ['url'],
        },
      },
    },
  ];

  String _systemPrompt([String summary = '']) {
    final now = DateTime.now();
    final date =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final b = StringBuffer()
      ..writeln('Kamu adalah asisten yang teliti, jujur, dan to the point. Tanggal hari ini: $date.');
    if (settings.webEnabled) {
      b.writeln('''
Kamu punya dua tool:
- web_search(query): mencari di web. Tulis 2-6 kata kunci inti. Jangan masukkan angka yang ingin kamu cek, nomor tabel, atau kalimat panjang. Jika hasilnya tidak relevan, ganti kata kunci; jangan ulangi query yang sama.
- fetch_url(url, focus): membuka dan membaca halaman. Lebih akurat daripada search jika URL-nya sudah diketahui (mis. arxiv.org/abs/ID, halaman Wikipedia, dokumentasi resmi).

Aturan:
- Gunakan tool untuk fakta yang bisa berubah, angka spesifik, kutipan, atau hal setelah data latihanmu. Untuk pengetahuan umum yang stabil, jawab langsung.
- Untuk topik terkini (berita, kebijakan, harga), utamakan sumber berita terbaru dan sebutkan tanggalnya jika ada. Judul berita beserta nama media dan tanggalnya sudah cukup sebagai sumber untuk merangkum berita; tidak perlu membuka setiap artikel.
- Jangan mengklaim tool gagal atau kosong jika hasilnya ada. Periksa kembali hasil tool sebelum menyimpulkan.
- Jika pesan user sudah berisi isi halaman yang dibuka otomatis, gunakan isi itu dan jangan mencari ulang.
- Angka, nama, dan kutipan hanya boleh diambil dari isi sumber. Jika sumber tidak memuatnya, katakan tidak ditemukan. Jangan menebak.
- Jangan menjawab "tidak ditemukan" sebelum kamu mencari minimal dua kali dengan kata kunci berbeda atau membuka satu halaman dengan fetch_url. Untuk produk, teknologi, dan topik global, cari dengan kata kunci bahasa Inggris dan tulis nama/versi persis seperti yang ditanyakan (mis. "Claude Sonnet 5" bukan "Sonnet 5.5").
- Tandai klaim dari sumber dengan nomornya, mis. [1] atau [2], sesuai nomor di hasil tool. Letakkan nomor di akhir kalimat atau poin, cukup satu nomor per klaim (paling banyak dua). Aplikasi mengubah nomor itu menjadi label nama situs.
- Jangan menulis daftar sumber, URL, atau bagian "Sumber:" di akhir jawaban; aplikasi menampilkannya otomatis.
- Maksimal beberapa kali pemanggilan tool; setelah bahan cukup, langsung jawab.''');
    }
    b.writeln('Jawab dalam bahasa yang dipakai user. Gunakan Markdown seperlunya.');
    if (settings.thinking == 'short') {
      b.writeln('Berpikirlah singkat dan langsung ke inti: cukup beberapa kalimat sebelum '
          'memanggil tool atau menjawab. Jangan mengulang-ulang pertimbangan.');
    }
    if (settings.thinking == 'off') b.writeln('/no_think');
    if (settings.customInstructions.trim().isNotEmpty) {
      b.writeln('\nInstruksi tambahan dari user:\n${settings.customInstructions.trim()}');
    }
    if (summary.trim().isNotEmpty) {
      b.writeln('\nRingkasan percakapan sebelumnya (pesan lama sudah diringkas untuk menghemat konteks):\n${summary.trim()}');
    }
    return b.toString();
  }

  List<ChatMessage> _historyFor(Conversation conv, int endExclusive) {
    final start = conv.summaryIndex.clamp(0, endExclusive).toInt();
    final history = conv.messages
        .sublist(start, endExclusive)
        .where((m) => m.error == null && m.content.trim().isNotEmpty)
        .toList();
    // Buang pesan lama per blok (3 pasang user+assistant) agar prefix KV cache
    // di LM Studio tetap stabil pada percakapan panjang.
    const maxHistory = 20;
    const dropChunk = 6;
    if (history.length <= maxHistory) return history;
    final excess = history.length - maxHistory;
    final drop = ((excess + dropChunk - 1) ~/ dropChunk) * dropChunk;
    return history.sublist(drop.clamp(0, history.length - 2));
  }

  /// Teks lampiran untuk model. File panjang dipangkas ke bagian paling relevan.
  String _attachmentDigest(List<Attachment> att, List<String> focus, int perFile) {
    final b = StringBuffer();
    for (final a in att) {
      final label = switch (a.kind) {
        AttachmentKind.image => 'Gambar',
        AttachmentKind.video => 'Video',
        AttachmentKind.audio => 'Audio',
        _ => 'File',
      };
      b.writeln('[$label terlampir: ${a.name}${a.note.isNotEmpty ? ' — ${a.note}' : ''}]');
      if (a.kind == AttachmentKind.video && a.imagePaths.isNotEmpty) {
        b.writeln('(Video ini ikut dikirim ke model, utuh atau sebagai frame berurutan.)');
      }
      final t = a.text.trim();
      if (t.isNotEmpty) {
        if (t.length > perFile) {
          b.writeln(focus.isEmpty ? capText(t, perFile) : focusText(t, focus, perFile));
          b.writeln('(Isi dipotong: ${t.length} karakter, yang dikirim hanya bagian paling relevan.)');
        } else {
          b.writeln(a.kind == AttachmentKind.video || a.kind == AttachmentKind.audio
              ? 'Transkrip suara:\n$t'
              : t);
        }
      }
      b.writeln();
    }
    return b.toString().trim();
  }

  /// Perkiraan token yang akan dikirim pada permintaan berikutnya.
  int estimateContext(Conversation conv, String draft) {
    var n = estimateTokens(_systemPrompt(conv.summary));
    if (settings.webEnabled) n += 450; // definisi tool
    for (final m in _historyFor(conv, conv.messages.length)) {
      n += estimateTokens(m.content) + 4;
      for (final a in m.attachments) {
        n += estimateTokens(a.text.length > 1500 ? a.text.substring(0, 1500) : a.text);
      }
    }
    return n + estimateTokens(draft);
  }

  /// Meringkas seluruh percakapan (termasuk ringkasan lama) jadi satu ringkasan baru.
  /// [contextTokens] = batas konteks model; transkrip dipangkas agar muat.
  Future<String> summarize(Conversation conv, {int? contextTokens}) async {
    final sb = StringBuffer();
    final start = conv.summaryIndex.clamp(0, conv.messages.length).toInt();
    for (final m in conv.messages.sublist(start)) {
      if (m.error != null || m.content.trim().isEmpty) continue;
      final who = m.role == 'user' ? 'User' : 'Asisten';
      sb.writeln('$who: ${m.content.trim()}');
      if (m.attachments.isNotEmpty) {
        sb.writeln('(Lampiran: ${m.attachments.map((a) => a.name).join(', ')})');
      }
      if (m.role == 'assistant' && m.sources.isNotEmpty) {
        sb.writeln('(Sumber: ${m.sources.take(6).map((x) => x.url).join(', ')})');
      }
      sb.writeln();
    }

    // Sisakan ±40% konteks untuk instruksi + ringkasan yang ditulis model.
    final ctx = contextTokens ?? 8192;
    final prev = conv.summary.trim();
    var budget = ((ctx * 0.6 - 700) * 3.5).round() - prev.length;
    if (budget < 3000) budget = 3000;
    var transcript = sb.toString();
    if (transcript.length > budget) {
      // Simpan awal percakapan (konteks tujuan) + bagian terbaru.
      final head = (budget * 0.25).round();
      final tail = budget - head;
      transcript = '${transcript.substring(0, head)}\n[…bagian tengah dilewati…]\n'
          '${transcript.substring(transcript.length - tail)}';
    }
    final body = '${prev.isEmpty ? '' : '[Ringkasan sebelumnya]\n$prev\n\n'}$transcript';

    final messages = [
      {
        'role': 'system',
        'content': 'Tugasmu meringkas percakapan agar bisa dilanjutkan tanpa membaca ulang. '
            'Pertahankan: pertanyaan dan tujuan user, fakta, angka, nama, keputusan, '
            'preferensi user, URL sumber penting, dan hal yang belum selesai. '
            'Buang basa-basi dan pengulangan. Tulis dalam bentuk poin, '
            'bahasa yang sama dengan percakapan, maksimal sekitar 350 kata.',
      },
      {'role': 'user', 'content': 'Ringkas percakapan berikut:\n\n$body'},
    ];

    var result = await llm.complete(messages);
    if (result.isEmpty) {
      // Coba sekali lagi dengan mode berpikir normal.
      result = await llm.complete(messages, noThink: false);
    }
    if (result.isEmpty) {
      throw Exception('Model tidak menulis ringkasan. Kemungkinan konteks penuh; '
          'coba naikkan panjang konteks di LM Studio.');
    }
    return result;
  }

  Future<void> run(
    Conversation conv,
    ChatMessage out,
    void Function() onUpdate, {
    bool sendImages = true,
  }) async {
    _cancelled = false;
    _searchMs = 0;
    _readMs = 0;
    _genMs = 0;
    _thinkMs = 0;
    _writeMs = 0;
    final sw = Stopwatch()..start();
    int? firstLlmStartAt;
    int? firstLlmTokenAt;
    final msgs = conv.messages;
    final userIdx = msgs.lastIndexWhere((m) => m.role == 'user');
    final user = msgs[userIdx];

    final api = <Map<String, dynamic>>[
      {'role': 'system', 'content': _systemPrompt(conv.summary)},
    ];
    for (final m in _historyFor(conv, userIdx)) {
      api.add({
        'role': m.role,
        'content': m.role == 'user' && m.attachments.isNotEmpty
            ? '${m.content}\n\n${_attachmentDigest(m.attachments, const [], 1500)}'
            : m.content,
      });
    }

    final focus = keywords(user.content);
    final cache = <String, String>{};
    var userContent = user.content;

    // 1) Buka link di pesan user secara otomatis, tanpa menunggu model.
    if (settings.webEnabled && settings.autoFetchUrls) {
      final urls = extractUrls(user.content).take(3).toList();
      if (urls.isNotEmpty) {
        final blocks = <String>[];
        for (final url in urls) {
          if (_cancelled) break;
          final r = await _fetch(url, focus, out, onUpdate, cache);
          out.tools.last.output = r;
          blocks.add(r);
        }
        userContent = '$userContent\n\n---\n'
            '[Aplikasi sudah membuka link di pesan ini secara otomatis. '
            'Isinya di bawah; tidak perlu mencari ulang.]\n\n${blocks.join('\n\n')}';
      }
    }
    // 1b) Riset otomatis: untuk pertanyaan fakta, cari dan baca sumber dulu
    // supaya model tidak bisa menyerah setelah satu pencarian.
    final pastQueries = <String>[];
    var researchQueries = <String>[];
    if (settings.webEnabled &&
        settings.autoResearch &&
        user.attachments.isEmpty &&
        extractUrls(user.content).isEmpty &&
        looksLikeWebQuestion(user.content)) {
      // Kata kunci disusun langsung di HP (tanpa memanggil model) supaya pencarian
      // mulai seketika dan cache konteks LM Studio tidak tertimpa permintaan lain.
      // Penyusunan kata kunci oleh model tetap dipakai pada percobaan kedua (_retryDeeper).
      researchQueries = _localQueries(user.content);
      if (!_cancelled && researchQueries.isNotEmpty) {
        pastQueries.addAll(researchQueries);
        final block = await _autoResearch(user.content, researchQueries, out, onUpdate);
        if (block != null) {
          userContent = '$userContent\n\n---\n'
              '[Aplikasi sudah mencari di web untuk pertanyaan ini. Hasilnya di bawah. '
              'Jika detail yang dicari belum ada, buka sumber yang paling tepat dengan '
              'fetch_url atau cari dengan kata kunci lain; jangan langsung menyimpulkan '
              '"tidak ditemukan".]\n\n$block';
        }
      }
    }
    // Lampiran: teks masuk ke pesan, gambar/frame video dikirim sebagai image_url.
    final att = user.attachments;
    if (att.isNotEmpty) {
      final perFile = (settings.maxFetchChars ~/ att.length).clamp(2500, 20000).toInt();
      userContent = '$userContent\n\n---\n${_attachmentDigest(att, focus, perFile)}';
      if (!sendImages && att.any((a) => a.imagePaths.isNotEmpty)) {
        userContent = '$userContent\n\n[Catatan aplikasi: gambar tidak dikirim karena model '
            'yang aktif tidak mendukung gambar.]';
      }
    }
    if (settings.thinking == 'off') userContent = '$userContent /no_think';
    // Versi "frame": gambar + frame video sebagai image_url (didukung semua model vision).
    Future<Map<String, dynamic>> framesMessage() async {
      final paths = sendImages
          ? [for (final a in att) ...a.imagePaths].take(8).toList()
          : <String>[];
      if (paths.isEmpty) return {'role': 'user', 'content': userContent};
      return {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': userContent},
          for (final p in paths)
            {'type': 'image_url', 'image_url': {'url': await AttachmentService.toDataUrl(p)}},
        ],
      };
    }

    // Versi "video langsung": video utuh sebagai video_url (untuk model seperti
    // Qwen3.8 yang memahami video). Jika server menolak, otomatis kembali ke frame.
    Future<Map<String, dynamic>> nativeMessage() async => {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': userContent},
            for (final a in att)
              if (a.kind == AttachmentKind.video && a.videoPath.isNotEmpty)
                {'type': 'video_url', 'video_url': {'url': await AttachmentService.videoDataUrl(a.videoPath)}}
              else
                for (final p in a.imagePaths)
                  {'type': 'image_url', 'image_url': {'url': await AttachmentService.toDataUrl(p)}},
          ],
        };

    var nativeVideo = sendImages &&
        settings.nativeVideo &&
        att.any((a) => a.kind == AttachmentKind.video && a.videoPath.isNotEmpty);
    final userMsgIndex = api.length;
    api.add(nativeVideo ? await nativeMessage() : await framesMessage());

    // 2) Loop: model → tool → model … sampai model menjawab.
    final useTools = settings.webEnabled;
    var committed = '';
    var committedReasoning = '';
    final maxSteps = settings.maxSteps < 1 ? 1 : settings.maxSteps;
    // Batas total pemanggilan tool per jawaban (model kadang minta beberapa sekaligus).
    final maxToolCalls = maxSteps < 2 ? 1 : maxSteps;
    var toolCallsUsed = 0;
    var forceAnswer = false;
    var nudged = false;

    void addFinalNudge() {
      if (nudged) return;
      nudged = true;
      const nudgeText = '[Pesan aplikasi] Pencarian sudah cukup. Jangan memanggil tool lagi. '
          'Tulis jawaban akhir sekarang berdasarkan hasil di atas, beri nomor sumber, '
          'dan katakan jika ada yang tidak ditemukan.';
      if (api.isNotEmpty && api.last['role'] == 'user' && api.last['content'] is String) {
        api.last['content'] = '${api.last['content']}\n\n$nudgeText';
      } else {
        api.add({'role': 'user', 'content': nudgeText});
      }
    }

    for (var step = 0; step < maxSteps && !_cancelled; step++) {
      final lastStep = step == maxSteps - 1 || forceAnswer;
      if (lastStep && useTools && step > 0) addFinalNudge();
      var raw = '';
      var rawReasoning = '';

      void refresh() {
        final sp = splitThink(raw);
        out.content = committed + stripToolCallText(sp.visible);
        out.reasoning = [committedReasoning, rawReasoning, sp.reasoning]
            .where((x) => x.trim().isNotEmpty)
            .join('\n\n');
        onUpdate();
      }

      // Mode "singkat": jika pemikiran melewati batas sebelum ada jawaban,
      // hentikan dan minta model langsung lanjut tanpa berpikir.
      var noThink = settings.thinking == 'off';
      var cut = false;
      late StreamResult res;
      while (true) {
        final stepStart = sw.elapsedMilliseconds;
        firstLlmStartAt ??= stepStart;
        int? stepFirstToken;
        int? stepFirstVisible;
        try {
          res = await llm.streamChat(
            messages: api,
            tools: useTools && !lastStep ? toolSpecs : null,
            noThink: noThink,
            onDelta: (c, r) {
              raw += c;
              rawReasoning += r;
              final nowMs = sw.elapsedMilliseconds;
              stepFirstToken ??= nowMs;
              firstLlmTokenAt ??= nowMs;
              if (stepFirstVisible == null &&
                  stripToolCallText(splitThink(raw).visible).trim().isNotEmpty) {
                stepFirstVisible = nowMs;
              }
              refresh();
              if (!cut && !noThink && settings.thinking == 'short') {
                final sp = splitThink(raw);
                final thinkLen = rawReasoning.length + sp.reasoning.length;
                if (thinkLen > thinkBudgetChars && sp.visible.trim().isEmpty) {
                  cut = true;
                  llm.cancel();
                }
              }
            },
          );
        } on LlmException {
          // Server/model menolak video utuh → kirim ulang sebagai frame gambar.
          if (nativeVideo && raw.isEmpty && rawReasoning.isEmpty) {
            nativeVideo = false;
            api[userMsgIndex] = await framesMessage();
            committedReasoning =
                '[Video langsung tidak didukung server; dikirim sebagai frame gambar.]';
            onUpdate();
            continue;
          }
          rethrow;
        }
        final stepEnd = sw.elapsedMilliseconds;
        if (stepFirstToken != null) {
          _genMs += stepEnd - stepFirstToken!;
          if (stepFirstVisible != null) {
            if (stepFirstVisible! > stepFirstToken!) {
              _thinkMs += stepFirstVisible! - stepFirstToken!;
            }
            _writeMs += stepEnd - stepFirstVisible!;
          } else {
            _thinkMs += stepEnd - stepFirstToken!;
          }
        }
        if (cut && !noThink && !_cancelled) {
          final partialRaw = rawReasoning.trim().isNotEmpty
              ? rawReasoning.trim()
              : splitThink(raw).reasoning.trim();
          final partial = capText(partialRaw, 1200);
          committedReasoning = '${out.reasoning}\n\n[…dipotong: terlalu panjang]';
          raw = '';
          rawReasoning = '';
          noThink = true;
          if (api.isNotEmpty && api.last['role'] == 'user') {
            api.add({
              'role': 'assistant',
              'content': partial.isEmpty
                  ? '(Pemikiran dipotong karena terlalu panjang.)'
                  : '(Ringkasan pertimbangan sementara: $partial)',
            });
          }
          api.add({
            'role': 'user',
            'content': '[Pesan aplikasi] Pertimbanganmu sudah cukup. Berhenti berpikir dan '
                'langsung lanjutkan: panggil tool jika perlu, atau tulis jawaban. /no_think',
          });
          continue;
        }
        break;
      }
      refresh();
      out.promptTokens = res.promptTokens > 0
          ? res.promptTokens
          : estimateTokens(jsonEncode(api));
      out.completionTokens += res.completionTokens > 0
          ? res.completionTokens
          : estimateTokens(raw + rawReasoning);
      if (_cancelled) break;

      var calls = res.toolCalls;
      if (calls.isEmpty && useTools && !lastStep) {
        calls = [
          for (final p in parseTextToolCalls(raw))
            ToolCall(name: p.name, arguments: p.arguments),
        ];
      }
      if (calls.isEmpty) break;

      final visible = stripToolCallText(splitThink(raw).visible).trim();
      committed = out.content.trim().isEmpty ? '' : '${out.content.trimRight()}\n\n';
      committedReasoning = out.reasoning;

      for (var i = 0; i < calls.length; i++) {
        if (calls[i].id.isEmpty) calls[i].id = 'call_${step}_$i';
      }
      if (settings.toolCompat) {
        // Mode kompatibilitas: tanpa format tool_calls, hasil dikirim sebagai pesan user.
        api.add({
          'role': 'assistant',
          'content': [
            if (visible.isNotEmpty) visible,
            for (final c in calls) '(memanggil ${c.name}: ${c.arguments})',
          ].join('\n'),
        });
      } else {
      api.add({
        'role': 'assistant',
        'content': visible,
        'tool_calls': [
          for (final c in calls)
            {
              'id': c.id,
              'type': 'function',
              'function': {
                'name': c.name,
                'arguments': c.arguments.trim().isEmpty ? '{}' : c.arguments,
              },
            },
        ],
      });
      }

      for (final c in calls) {
        if (_cancelled) break;
        String result;
        if (toolCallsUsed >= maxToolCalls) {
          result = 'Batas pencarian untuk pertanyaan ini sudah tercapai. '
              'Jangan memanggil tool lagi; jawab dengan bahan yang ada.';
          forceAnswer = true;
        } else {
          toolCallsUsed++;
          result = await _execute(c, focus, user.content, out, onUpdate, cache, pastQueries);
        }
        if (out.tools.isNotEmpty && out.tools.last.output.isEmpty) {
          out.tools.last.output = result;
        }
        if (settings.toolCompat) {
          api.add({
            'role': 'user',
            'content': '[Hasil ${c.name} dari aplikasi — gunakan ini sebagai bahan]\n\n$result',
          });
        } else {
          api.add({'role': 'tool', 'tool_call_id': c.id, 'content': result});
        }
      }
    }

    // Jika model berhenti tanpa jawaban (mis. masih mencoba memanggil tool
    // dalam bentuk teks), paksa satu jawaban akhir tanpa tool.
    if (!_cancelled && stripToolCallText(out.content).trim().isEmpty && useTools) {
      addFinalNudge();
      final text = await _finalAnswer(api, out, onUpdate, committed);
      if (text.isNotEmpty) out.content = '$committed$text';
    }

    // Jika jawabannya menyerah ("tidak ditemukan"), coba sekali lagi lebih dalam:
    // kata kunci baru + baca halaman teratas, lalu jawab ulang dengan bahan segar.
    if (!_cancelled &&
        useTools &&
        settings.autoResearch &&
        user.attachments.isEmpty &&
        out.content.trim().length < 1500 &&
        giveUpRe.hasMatch(out.content) &&
        looksLikeWebQuestion(user.content)) {
      await _retryDeeper(user.content, researchQueries, out, onUpdate, cache);
    }

    // Ringkasan waktu: ditaruh di baris pertama catatan pill pencarian pertama.
    out.generationMs = _genMs;
    final firstSearch = out.tools.where((t) => t.kind == ToolKind.search).firstOrNull;
    if (firstSearch != null) {
      final total = sw.elapsedMilliseconds;
      final llmStart = firstLlmStartAt;
      final llmFirstTok = firstLlmTokenAt;
      final parts = <String>[
        if (_searchMs > 0) 'cari ${_sec(_searchMs)}',
        if (_readMs > 0) 'baca ${_sec(_readMs)}',
        if (llmStart != null && llmFirstTok != null && llmFirstTok >= llmStart)
          'model mulai ${_sec(llmFirstTok - llmStart)}',
        if (_thinkMs > 0) 'berpikir ${_sec(_thinkMs)}',
        if (_writeMs > 0) 'menulis ${_sec(_writeMs)}',
      ];
      final line = '⏱ ${_sec(total)} dtk (${parts.join(' · ')})';
      final old = firstSearch.note ?? '';
      firstSearch.note = old.isEmpty ? line : '$line\n$old';
    }

    out.content = stripToolCallText(out.content).trim();
    if (_cancelled && out.content.isEmpty) out.content = '_(Dihentikan)_';
    if (!_cancelled && out.content.isEmpty) {
      out.content = '_(Model tidak memberi jawaban akhir. Coba naikkan batas konteks '
          'di LM Studio atau turunkan "Maks. langkah tool".)_';
    }
    out.streaming = false;
    onUpdate();
  }

  /// Satu jawaban akhir tanpa tool. Jika model hanya menulis di kolom "reasoning"
  /// (karena berpikir dimatikan tetapi templatenya tetap membuka <think>), pakai itu.
  Future<String> _finalAnswer(List<Map<String, dynamic>> api, ChatMessage out,
      void Function() onUpdate, String prefix) async {
    var raw = '';
    var rr = '';
    final stepSw = Stopwatch()..start();
    int? firstToken;
    int? firstVisible;
    final res = await llm.streamChat(
      messages: api,
      noThink: true,
      onDelta: (c, r) {
        raw += c;
        rr += r;
        final nowMs = stepSw.elapsedMilliseconds;
        firstToken ??= nowMs;
        if (firstVisible == null &&
            stripToolCallText(splitThink(raw).visible).trim().isNotEmpty) {
          firstVisible = nowMs;
        }
        out.content = prefix + stripToolCallText(splitThink(raw).visible);
        onUpdate();
      },
    );
    final endMs = stepSw.elapsedMilliseconds;
    if (firstToken != null) {
      _genMs += endMs - firstToken!;
      if (firstVisible != null) {
        if (firstVisible! > firstToken!) _thinkMs += firstVisible! - firstToken!;
        _writeMs += endMs - firstVisible!;
      } else {
        _thinkMs += endMs - firstToken!;
      }
    }
    out.completionTokens += res.completionTokens;
    final sp = splitThink(raw);
    var text = stripToolCallText(sp.visible).trim();
    if (text.isEmpty) {
      text = [rr, sp.reasoning].where((x) => x.trim().isNotEmpty).join('\n').trim();
    }
    return text;
  }

  /// Kata kunci cepat tanpa model: kata penting dari pertanyaan (maks. 8 kata).
  List<String> _localQueries(String question) {
    final q = question.trim().length > 500 ? question.trim().substring(0, 500) : question.trim();
    final k = keywords(q).take(8).join(' ');
    return [k.isEmpty ? q : k];
  }

  /// Meminta model menyusun kata kunci pencarian (Inggris + Indonesia).
  /// Jika gagal atau terlalu lama, dipakai kata kunci hasil ekstraksi biasa.
  Future<List<String>> _rewriteQueries(String question,
      {List<String> avoid = const []}) async {
    final q = question.trim().length > 500 ? question.trim().substring(0, 500) : question.trim();
    List<String> fallback() {
      final k = keywords(q).take(8).join(' ');
      return [k.isEmpty ? q : k];
    }

    try {
      final prompt = StringBuffer('Ubah pertanyaan ini menjadi kata kunci pencarian web.\n\n'
          'Pertanyaan: $q\n');
      if (avoid.isNotEmpty) {
        prompt.writeln('\nQuery berikut sudah dicoba dan gagal, jadi buat yang BERBEDA '
            '(nama resmi, sinonim, istilah lain): ${avoid.join(' | ')}');
      }
      prompt.write('\nBalas tepat dua baris, tanpa penjelasan:\n'
          'EN: <3-8 kata, bahasa Inggris, nama produk/orang/versi persis seperti di pertanyaan, tanpa kata tanya>\n'
          'ID: <3-8 kata, bahasa Indonesia>');
      final reply = await llm.complete([
        {'role': 'system', 'content': 'Kamu hanya menulis kata kunci pencarian web.'},
        {'role': 'user', 'content': prompt.toString()},
      ]).timeout(const Duration(seconds: 8), onTimeout: () {
        llm.cancel();
        return '';
      });
      final parsed = parseRewrittenQueries(reply);
      return parsed.isEmpty ? fallback() : parsed;
    } catch (_) {
      return fallback();
    }
  }

  /// Menjalankan pencarian untuk beberapa query sekaligus, menggabungkan hasilnya,
  /// dan mengembalikan blok teks untuk model (null jika tidak ada hasil relevan).
  Future<String?> _autoResearch(
    String question,
    List<String> queries,
    ChatMessage out,
    void Function() onUpdate, {
    int cap = 10000,
  }) async {
    final ev = ToolEvent(kind: ToolKind.search, label: queries.join(' · '));
    out.tools.add(ev);
    onUpdate();

    final outcomes = await Future.wait([
      for (final q in queries)
        web.search(q, context: question).then<SearchOutcome?>((v) => v, onError: (_) => null),
    ]);
    if (_cancelled) return null;
    var maxSearch = 0;
    var maxRead = 0;
    for (final r in outcomes) {
      if (r == null) continue;
      if (r.searchMs > maxSearch) maxSearch = r.searchMs;
      if (r.readMs > maxRead) maxRead = r.readMs;
    }
    _searchMs += maxSearch;
    _readMs += maxRead;

    final merged = <String, SearchHit>{};
    final summaries = <String>[];
    var dropped = 0;
    for (final r in outcomes) {
      if (r == null) continue;
      summaries.add(r.summary.split('\n').first);
      dropped += r.dropped;
      for (final h in r.hits) {
        final key = normalizeUrl(h.url);
        final old = merged[key];
        if (old == null) {
          merged[key] = h;
        } else {
          if (h.score > old.score) old.score = h.score;
          if ((h.pageText ?? '').length > (old.pageText ?? '').length) old.pageText = h.pageText;
          if (h.snippet.length > old.snippet.length) old.snippet = h.snippet;
        }
      }
    }
    final hits = merged.values.toList()..sort((a, b) => b.score.compareTo(a.score));
    final top = hits.take(8).toList();

    if (top.isEmpty) {
      ev
        ..status = ToolStatus.done
        ..note = 'Tidak ada hasil relevan${dropped > 0 ? ' ($dropped dibuang)' : ''}';
      onUpdate();
      return null;
    }

    final sb = StringBuffer('Hasil pencarian otomatis (${queries.map((q) => '«$q»').join(', ')})\n');
    final refs = <SearchHit, SourceRef>{};
    for (final h in top) {
      final src = out.addSource(h.title, h.url, h.snippet);
      refs[h] = src;
      ev.results.add(src);
      sb.writeln('\n[${src.n}] ${h.title}\nURL: ${h.url}');
      if (h.snippet.isNotEmpty) sb.writeln('Cuplikan: ${h.snippet}');
    }
    // Isi halaman ditambahkan dari yang paling relevan sampai batas konteks.
    for (final h in top) {
      final page = h.pageText;
      if (page == null || page.isEmpty) continue;
      final chunk = '\n[${refs[h]!.n}] Isi relevan dari halaman:\n$page\n';
      if (sb.length + chunk.length > cap) continue;
      sb.write(chunk);
    }
    sb.writeln('\nKutip dengan nomor sumber.');

    final block = capText(sb.toString(), cap);
    ev
      ..status = ToolStatus.done
      ..output = block
      ..note = '${summaries.join(' | ')}\n${top.length} hasil relevan'
          '${dropped > 0 ? ' · $dropped tidak nyambung dibuang' : ''}';
    onUpdate();
    return block;
  }

  /// Percobaan kedua bila jawaban pertama menyerah: kata kunci berbeda, baca dua
  /// halaman teratas lebih dalam, lalu jawab ulang dengan konteks yang ringkas.
  Future<void> _retryDeeper(
    String question,
    List<String> triedQueries,
    ChatMessage out,
    void Function() onUpdate,
    Map<String, String> cache,
  ) async {
    final previousAnswer = out.content;
    final tried = [
      ...triedQueries,
      for (final t in out.tools)
        if (t.kind == ToolKind.search) t.label,
    ];
    var queries = await _rewriteQueries(question, avoid: tried);
    if (_cancelled) return;
    // Pastikan benar-benar berbeda dari yang sudah dicoba.
    final triedNorm = tried.map((t) => t.toLowerCase().trim()).toSet();
    queries = queries.where((q) => !triedNorm.contains(q.toLowerCase().trim())).toList();
    if (queries.isEmpty) {
      final base = triedQueries.isNotEmpty ? triedQueries.first : keywords(question).take(6).join(' ');
      queries = ['$base ${looksIndonesian(question) ? 'resmi' : 'official announcement'}'];
    }

    final focus = keywords('$question ${queries.join(' ')}');
    final block = await _autoResearch(question, queries, out, onUpdate, cap: 5500);
    if (_cancelled) return;

    // Baca lebih dalam dua sumber yang paling relevan dan belum pernah dibuka.
    final opened = out.tools.where((t) => t.kind == ToolKind.fetch).map((t) => t.label).toSet();
    final candidates = [
      for (final r in (out.tools.isNotEmpty ? out.tools.last.results : <SourceRef>[]))
        if (!opened.contains(r.url) && !r.url.contains('news.google.com')) r,
    ].take(2).toList();
    final deep = <String>[];
    for (final r in candidates) {
      if (_cancelled) return;
      deep.add(await _fetch(r.url, focus, out, onUpdate, cache, budget: 3200));
    }
    if (block == null && deep.isEmpty) return;

    final evidence = [if (block != null) block, ...deep].join('\n\n');
    final api = <Map<String, dynamic>>[
      {'role': 'system', 'content': _systemPrompt('')},
      {
        'role': 'user',
        'content': '$question\n\n---\n'
            '[Aplikasi mencari lagi dengan kata kunci berbeda karena jawaban pertama '
            'menyatakan tidak ditemukan. Bahan baru di bawah. Jawab dari bahan ini dengan '
            'nomor sumber. Jika memang tetap tidak ada, katakan apa yang sudah dicari dan '
            'apa yang paling dekat dengan pertanyaan.]\n\n${capText(evidence, 9500)}',
      },
    ];
    out.content = '';
    onUpdate();
    final text = await _finalAnswer(api, out, onUpdate, '');
    out.content = text.isNotEmpty ? text : previousAnswer;
    onUpdate();
  }

  Future<String> _execute(
    ToolCall c,
    List<String> focus,
    String context,
    ChatMessage out,
    void Function() onUpdate,
    Map<String, String> cache,
    List<String> pastQueries,
  ) async {
    var args = <String, dynamic>{};
    try {
      final d = jsonDecode(c.arguments.trim().isEmpty ? '{}' : c.arguments);
      if (d is Map) args = Map<String, dynamic>.from(d);
    } catch (_) {}

    switch (c.name) {
      case 'web_search':
        final q = (args['query'] ?? args['q'] ?? '').toString();
        final similar = _similarQuery(q, pastQueries);
        if (similar != null) {
          return 'Query "$q" hampir sama dengan "$similar" yang sudah dicari. '
              'Gunakan hasil sebelumnya. Jika bahan sudah cukup, jawab sekarang; '
              'jika belum, coba kata kunci yang benar-benar berbeda.';
        }
        pastQueries.add(q);
        return _search(q, context, out, onUpdate);
      case 'fetch_url':
        final url = (args['url'] ?? args['link'] ?? '').toString();
        final f = (args['focus'] ?? '').toString();
        final kw = f.trim().isEmpty ? focus : {...keywords(f), ...focus}.toList();
        return _fetch(url, kw, out, onUpdate, cache);
      default:
        return 'Tool "${c.name}" tidak tersedia. Tool yang ada: web_search, fetch_url.';
    }
  }

  /// Mengembalikan query lama yang mirip (≥60% kata kunci sama), atau null.
  String? _similarQuery(String q, List<String> past) {
    final a = keywords(q).toSet();
    if (a.isEmpty) return null;
    for (final p in past) {
      final b = keywords(p).toSet();
      if (b.isEmpty) continue;
      final inter = a.intersection(b).length;
      final union = a.union(b).length;
      if (inter / union >= 0.6) return p;
    }
    return null;
  }

  Future<String> _search(
      String q, String context, ChatMessage out, void Function() onUpdate) async {
    final ev = ToolEvent(kind: ToolKind.search, label: q.trim());
    out.tools.add(ev);
    onUpdate();

    if (q.trim().isEmpty) {
      ev
        ..status = ToolStatus.error
        ..note = 'Query kosong';
      onUpdate();
      return 'Query kosong. Isi parameter "query".';
    }

    try {
      final r = await web.search(q, context: context);
      _searchMs += r.searchMs;
      _readMs += r.readMs;
      final sb = StringBuffer('Hasil pencarian untuk "$q"');
      if (r.variants.length > 1) {
        sb.write(' (dijalankan sebagai: ${r.variants.map((v) => '«$v»').join(', ')})');
      }
      sb.writeln();

      if (r.hits.isEmpty) {
        ev
          ..status = ToolStatus.done
          ..note = '${r.summary}\n'
            '${r.dropped > 0 ? 'Tidak ada yang relevan (${r.dropped} hasil tidak nyambung dibuang)' : 'Tidak ada hasil'}';
        sb.writeln('Tidak ada hasil yang relevan. ${r.dropped} hasil dibuang karena tidak cocok dengan kata kunci.');
        if (r.errors.isNotEmpty) sb.writeln('Catatan: ${r.errors.join('; ')}');
        sb.writeln('Saran: coba 2-5 kata kunci lain, atau gunakan fetch_url jika kamu tahu URL sumbernya.');
        onUpdate();
        return sb.toString();
      }

      for (final h in r.hits) {
        final src = out.addSource(h.title, h.url, h.snippet);
        ev.results.add(src);
        sb.writeln('\n[${src.n}] ${h.title}\nURL: ${h.url}');
        if (h.snippet.isNotEmpty) sb.writeln('Cuplikan: ${h.snippet}');
        final page = h.pageText;
        if (page != null && page.isNotEmpty) {
          sb.writeln('Isi relevan dari halaman:\n$page');
        }
      }
      sb.writeln('\nKutip dengan nomor sumber. Jika detail yang dicari tidak ada di sini, '
          'buka sumber yang paling tepat dengan fetch_url.');

      ev
        ..status = ToolStatus.done
        ..note = '${r.summary}\n${r.hits.length} hasil relevan'
            '${r.dropped > 0 ? ' · ${r.dropped} tidak nyambung dibuang' : ''}';
      onUpdate();
      return capText(sb.toString(), 16000);
    } catch (e) {
      ev
        ..status = ToolStatus.error
        ..note = '$e';
      onUpdate();
      return 'Pencarian gagal: $e';
    }
  }

  Future<String> _fetch(
    String url,
    List<String> focus,
    ChatMessage out,
    void Function() onUpdate,
    Map<String, String> cache, {
    int? budget,
  }) async {
    final ev = ToolEvent(kind: ToolKind.fetch, label: url.trim());
    out.tools.add(ev);
    onUpdate();

    if (url.trim().isEmpty) {
      ev
        ..status = ToolStatus.error
        ..note = 'URL kosong';
      onUpdate();
      return 'URL kosong. Isi parameter "url".';
    }

    if (url.contains('news.google.com')) {
      final real = await web.decodeGoogleNews(url);
      if (real == null) {
        ev
          ..status = ToolStatus.error
          ..note = 'Link Google News tidak bisa diurai';
        onUpdate();
        return 'Link Google News ini tidak bisa dibuka. Judul, media, dan tanggal dari '
            'hasil pencarian tetap sah dipakai sebagai sumber; jawab dengan bahan itu.';
      }
      url = real;
    }

    final key = normalizeUrl(url.startsWith('http') ? url : 'https://$url');
    final cached = cache[key];
    if (cached != null) {
      ev
        ..status = ToolStatus.done
        ..note = 'Sudah dibaca sebelumnya';
      onUpdate();
      return cached;
    }

    try {
      final p = await web.fetchPage(url, focus: focus, budget: budget ?? settings.maxFetchChars);
      final src = out.addSource(p.title, p.url, '');
      ev.results.add(src);
      ev
        ..status = ToolStatus.done
        ..note = '${p.text.length} karakter dibaca${p.via.isNotEmpty ? ' · ${p.via}' : ''}';
      final res = '[${src.n}] ${p.title}\nURL: ${p.url}\n\n${p.text}';
      cache[key] = res;
      onUpdate();
      return res;
    } catch (e) {
      ev
        ..status = ToolStatus.error
        ..note = '$e';
      onUpdate();
      return 'Gagal membuka $url: $e';
    }
  }
}
