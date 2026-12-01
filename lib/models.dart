import 'dart:math';

class SourceRef {
  SourceRef({
    required this.n,
    required this.title,
    required this.url,
    this.snippet = '',
  });

  final int n;
  final String title;
  final String url;
  final String snippet;

  String get domain {
    final host = Uri.tryParse(url)?.host ?? '';
    if (host.isEmpty) return url;
    return host.startsWith('www.') ? host.substring(4) : host;
  }

  Map<String, dynamic> toJson() =>
      {'n': n, 'title': title, 'url': url, 'snippet': snippet};

  factory SourceRef.fromJson(Map<String, dynamic> j) => SourceRef(
        n: (j['n'] as num?)?.toInt() ?? 0,
        title: j['title']?.toString() ?? '',
        url: j['url']?.toString() ?? '',
        snippet: j['snippet']?.toString() ?? '',
      );
}

enum ToolKind { search, fetch }

enum ToolStatus { running, done, error }

class ToolEvent {
  ToolEvent({
    required this.kind,
    required this.label,
    this.status = ToolStatus.running,
    List<SourceRef>? results,
    this.note,
    this.output = '',
  }) : results = results ?? [];

  final ToolKind kind;
  final String label;
  ToolStatus status;
  final List<SourceRef> results;
  String? note;

  /// Teks persis yang dikirim ke model sebagai hasil tool (untuk diperiksa).
  String output;

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        'label': label,
        'status': status.name,
        'results': results.map((r) => r.toJson()).toList(),
        'note': note,
        'output': output.length > 6000 ? output.substring(0, 6000) : output,
      };

  factory ToolEvent.fromJson(Map<String, dynamic> j) => ToolEvent(
        kind: ToolKind.values.firstWhere((k) => k.name == j['kind'],
            orElse: () => ToolKind.search),
        label: j['label']?.toString() ?? '',
        status: ToolStatus.values.firstWhere((s) => s.name == j['status'],
            orElse: () => ToolStatus.done),
        results: ((j['results'] as List?) ?? [])
            .map((e) => SourceRef.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        note: j['note']?.toString(),
        output: j['output']?.toString() ?? '',
      );
}

class ChatMessage {
  ChatMessage({
    required this.role,
    this.content = '',
    this.reasoning = '',
    List<ToolEvent>? tools,
    List<SourceRef>? sources,
    this.streaming = false,
    this.error,
    this.promptTokens = 0,
    this.completionTokens = 0,
    this.generationMs = 0,
    List<Attachment>? attachments,
  })  : tools = tools ?? [],
        sources = sources ?? [],
        attachments = attachments ?? [];

  final String role; // 'user' | 'assistant'
  String content;
  String reasoning;
  final List<ToolEvent> tools;
  final List<SourceRef> sources;
  bool streaming;
  String? error;

  /// File/gambar yang dilampirkan user pada pesan ini.
  final List<Attachment> attachments;

  /// Pemakaian token dari LM Studio (0 jika server tidak melaporkan).
  int promptTokens;
  int completionTokens;

  /// Lama generasi jawaban oleh model dalam milidetik (0 jika tidak tercatat).
  int generationMs;

  /// Menambahkan sumber (tanpa duplikat URL) dan mengembalikan nomornya.
  SourceRef addSource(String title, String url, String snippet) {
    for (final s in sources) {
      if (s.url == url) return s;
    }
    final ref = SourceRef(
        n: sources.length + 1,
        title: title.isEmpty ? url : title,
        url: url,
        snippet: snippet);
    sources.add(ref);
    return ref;
  }

  Map<String, dynamic> toJson() => {
        'role': role,
        'content': content,
        'reasoning': reasoning,
        'tools': tools.map((t) => t.toJson()).toList(),
        'sources': sources.map((s) => s.toJson()).toList(),
        'error': error,
        'pt': promptTokens,
        'ct': completionTokens,
        if (generationMs > 0) 'gms': generationMs,
        if (attachments.isNotEmpty)
          'att': attachments.map((a) => a.toJson()).toList(),
      };

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        role: j['role']?.toString() ?? 'user',
        content: j['content']?.toString() ?? '',
        reasoning: j['reasoning']?.toString() ?? '',
        tools: ((j['tools'] as List?) ?? [])
            .map((e) => ToolEvent.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        sources: ((j['sources'] as List?) ?? [])
            .map((e) => SourceRef.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        error: j['error']?.toString(),
        promptTokens: (j['pt'] as num?)?.toInt() ?? 0,
        completionTokens: (j['ct'] as num?)?.toInt() ?? 0,
        generationMs: (j['gms'] as num?)?.toInt() ?? 0,
        attachments: ((j['att'] as List?) ?? [])
            .map((e) => Attachment.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
}

class Conversation {
  Conversation({
    required this.id,
    this.title = '',
    DateTime? updated,
    List<ChatMessage>? messages,
    this.summary = '',
    this.summaryIndex = 0,
    this.summaryFromTokens = 0,
  })  : updated = updated ?? DateTime.now(),
        messages = messages ?? [];

  factory Conversation.create() => Conversation(
      id: '${DateTime.now().microsecondsSinceEpoch}${Random().nextInt(999)}');

  final String id;
  String title;
  DateTime updated;
  final List<ChatMessage> messages;

  /// Ringkasan pesan lama. Pesan dengan index < [summaryIndex] tidak lagi
  /// dikirim ke model; penggantinya adalah [summary].
  String summary;
  int summaryIndex;
  int summaryFromTokens;

  /// Semua path file lampiran (gambar/frame/video) yang masih dirujuk pesan ini.
  Set<String> referencedAttachmentPaths() => {
        for (final m in messages)
          for (final a in m.attachments) ...[
            ...a.imagePaths,
            if (a.videoPath.isNotEmpty) a.videoPath,
          ],
      };

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'updated': updated.toIso8601String(),
        'messages': messages.map((m) => m.toJson()).toList(),
        'summary': summary,
        'summaryIndex': summaryIndex,
        'summaryFromTokens': summaryFromTokens,
      };

  factory Conversation.fromJson(Map<String, dynamic> j) => Conversation(
        id: j['id']?.toString() ?? '',
        title: j['title']?.toString() ?? '',
        updated: DateTime.tryParse(j['updated']?.toString() ?? ''),
        messages: ((j['messages'] as List?) ?? [])
            .map((e) => ChatMessage.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        summary: j['summary']?.toString() ?? '',
        summaryIndex: (j['summaryIndex'] as num?)?.toInt() ?? 0,
        summaryFromTokens: (j['summaryFromTokens'] as num?)?.toInt() ?? 0,
      );
}

enum AttachmentKind { image, text, video, audio, file }

/// Lampiran pada pesan user. Gambar/frame video disimpan sebagai file JPEG di
/// penyimpanan aplikasi (bukan di riwayat) agar riwayat tetap ringan.
class Attachment {
  Attachment({
    required this.name,
    required this.kind,
    this.size = 0,
    this.text = '',
    List<String>? imagePaths,
    this.note = '',
    this.videoPath = '',
  }) : imagePaths = imagePaths ?? [];

  final String name;
  final AttachmentKind kind;
  final int size; // byte
  String text; // isi teks hasil ekstraksi / transkrip
  final List<String> imagePaths; // gambar atau frame video (JPEG lokal)
  String note; // info tambahan, mis. "12 halaman", "durasi 0:42"
  String videoPath; // salinan video asli (untuk dikirim langsung ke model)

  Map<String, dynamic> toJson() => {
        'name': name,
        'kind': kind.name,
        'size': size,
        'text': text.length > 30000 ? text.substring(0, 30000) : text,
        'img': imagePaths,
        'note': note,
        'video': videoPath,
      };

  factory Attachment.fromJson(Map<String, dynamic> j) => Attachment(
        name: j['name']?.toString() ?? '',
        kind: AttachmentKind.values.firstWhere((k) => k.name == j['kind'],
            orElse: () => AttachmentKind.file),
        size: (j['size'] as num?)?.toInt() ?? 0,
        text: j['text']?.toString() ?? '',
        imagePaths: ((j['img'] as List?) ?? []).map((e) => e.toString()).toList(),
        note: j['note']?.toString() ?? '',
        videoPath: j['video']?.toString() ?? '',
      );
}
