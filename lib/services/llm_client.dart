import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../settings.dart';
import 'text_utils.dart';

class ToolCall {
  ToolCall({this.id = '', this.name = '', this.arguments = ''});
  String id;
  String name;
  String arguments;
}

class StreamResult {
  String content = '';
  String reasoning = '';
  List<ToolCall> toolCalls = [];
  String? finishReason;
  int promptTokens = 0;
  int completionTokens = 0;
}

class LlmException implements Exception {
  LlmException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Klien untuk API LM Studio yang kompatibel dengan OpenAI.
class LlmClient {
  LlmClient(this.settings);

  final AppSettings settings;
  http.Client? _active;
  bool _cancelled = false;

  /// Tingkat berpikir untuk template Qwen3.8 (xhigh / medium / low).
  String? get _effort => switch (settings.thinking) {
        'short' => 'low',
        'medium' => 'medium',
        'full' => 'xhigh',
        _ => null,
      };

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (settings.apiKey.trim().isNotEmpty)
          'Authorization': 'Bearer ${settings.apiKey.trim()}',
      };

  Future<List<String>> listModels() async {
    final base = settings.apiBase;
    if (base.isEmpty) throw LlmException('Alamat server belum diisi.');
    final r = await http
        .get(Uri.parse('$base/models'), headers: _headers)
        .timeout(const Duration(seconds: 8));
    if (r.statusCode != 200) {
      throw LlmException('Server menjawab HTTP ${r.statusCode}');
    }
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    final data = (j is Map ? j['data'] : null) as List? ?? [];
    final ids = data
        .map((e) => (e is Map ? e['id'] : null)?.toString() ?? '')
        .where((id) => id.isNotEmpty && !id.contains('embed'))
        .toList();
    return ids;
  }

  /// Info model dari LM Studio: panjang konteks dan dukungan gambar (vision).
  /// Nilai null berarti tidak diketahui.
  Future<({int? context, bool? vision})> modelInfo() async {
    final base = settings.apiBase;
    if (base.isEmpty || settings.model.isEmpty) return (context: null, vision: null);
    final root = base.substring(0, base.length - 3); // buang "/v1"
    try {
      final r = await http
          .get(Uri.parse('$root/api/v0/models/${Uri.encodeComponent(settings.model)}'),
              headers: _headers)
          .timeout(const Duration(seconds: 6));
      if (r.statusCode != 200) return (context: null, vision: null);
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      if (j is! Map) return (context: null, vision: null);
      final v = j['loaded_context_length'] ?? j['max_context_length'];
      final type = j['type']?.toString();
      return (
        context: (v as num?)?.toInt(),
        vision: type == null ? null : type == 'vlm',
      );
    } catch (_) {
      return (context: null, vision: null);
    }
  }

  Future<int?> contextLength() async => (await modelInfo()).context;

  /// Satu jawaban tanpa tool (dipakai untuk meringkas sesi).
  Future<String> complete(List<Map<String, dynamic>> messages, {bool noThink = true}) async {
    final r = await streamChat(messages: messages, onDelta: (_, __) {}, noThink: noThink);
    final sp = splitThink(r.content);
    final visible = sp.visible.trim();
    if (visible.isNotEmpty || !noThink) return visible;
    // Saat berpikir dimatikan, sebagian server tetap memasukkan seluruh jawaban
    // ke kolom "reasoning" (karena prompt diawali <think>). Pakai itu sebagai jawaban.
    return [r.reasoning, sp.reasoning].where((x) => x.trim().isNotEmpty).join('\n').trim();
  }

  void cancel() {
    _cancelled = true;
    _active?.close();
  }

  Future<StreamResult> streamChat({
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>>? tools,
    required void Function(String contentDelta, String reasoningDelta) onDelta,
    bool noThink = false,
  }) async {
    _cancelled = false;
    final base = settings.apiBase;
    if (base.isEmpty) throw LlmException('Alamat server belum diisi.');

    final body = <String, dynamic>{
      'model': settings.model,
      'messages': messages,
      'temperature': settings.temperature,
      // Qwen3 & model sejenis: matikan mode berpikir lewat template (diabaikan jika tidak didukung).
      // Parameter template chat (Qwen3.x): matikan berpikir atau atur kedalamannya.
      'chat_template_kwargs': {
        if (noThink) 'enable_thinking': false,
        if (!noThink && _effort != null) 'reasoning_effort': _effort,
      },
      'stream': true,
      'stream_options': {'include_usage': true},
      if (tools != null && tools.isNotEmpty) 'tools': tools,
    };

    final client = http.Client();
    _active = client;
    final result = StreamResult();
    final calls = <int, ToolCall>{};

    try {
      final req = http.Request('POST', Uri.parse('$base/chat/completions'))
        ..headers.addAll(_headers)
        ..body = jsonEncode(body);

      final resp = await client.send(req).timeout(const Duration(minutes: 5));
      if (resp.statusCode != 200) {
        final text = await resp.stream.bytesToString();
        throw LlmException(_errorText(resp.statusCode, text));
      }

      final lines = resp.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter());

      await for (final line in lines) {
        if (!line.startsWith('data:')) continue;
        final data = line.substring(5).trim();
        if (data.isEmpty) continue;
        if (data == '[DONE]') break;

        Map<String, dynamic> j;
        try {
          j = Map<String, dynamic>.from(jsonDecode(data) as Map);
        } catch (_) {
          continue;
        }
        if (j['error'] != null) {
          final e = j['error'];
          throw LlmException(e is Map ? '${e['message'] ?? e}' : '$e');
        }
        final usage = j['usage'];
        if (usage is Map) {
          result.promptTokens = (usage['prompt_tokens'] as num?)?.toInt() ?? 0;
          result.completionTokens =
              (usage['completion_tokens'] as num?)?.toInt() ?? 0;
        }
        final choices = j['choices'] as List?;
        if (choices == null || choices.isEmpty) continue;
        final choice = Map<String, dynamic>.from(choices.first as Map);
        final delta = choice['delta'] is Map
            ? Map<String, dynamic>.from(choice['delta'] as Map)
            : <String, dynamic>{};

        final c = delta['content']?.toString() ?? '';
        final r = (delta['reasoning_content'] ?? delta['reasoning'])?.toString() ?? '';
        if (c.isNotEmpty || r.isNotEmpty) {
          result.content += c;
          result.reasoning += r;
          onDelta(c, r);
        }

        final tcs = delta['tool_calls'];
        if (tcs is List) {
          for (final raw in tcs) {
            if (raw is! Map) continue;
            final idx = (raw['index'] as num?)?.toInt() ?? calls.length;
            final call = calls.putIfAbsent(idx, () => ToolCall());
            final id = raw['id']?.toString() ?? '';
            if (id.isNotEmpty) call.id = id;
            final fn = raw['function'];
            if (fn is Map) {
              final name = fn['name']?.toString() ?? '';
              if (name.isNotEmpty && call.name.isEmpty) call.name = name;
              final args = fn['arguments'];
              if (args != null) {
                call.arguments += args is String ? args : jsonEncode(args);
              }
            }
          }
        }

        final fr = choice['finish_reason'];
        if (fr != null) result.finishReason = fr.toString();
      }
    } on LlmException {
      rethrow;
    } catch (e) {
      if (!_cancelled) {
        if (e is TimeoutException) {
          throw LlmException('Server LM Studio tidak merespons (timeout).');
        }
        throw LlmException('Koneksi ke LM Studio gagal: $e');
      }
    } finally {
      client.close();
      if (identical(_active, client)) _active = null;
    }

    final keys = calls.keys.toList()..sort();
    result.toolCalls =
        [for (final k in keys) calls[k]!].where((c) => c.name.isNotEmpty).toList();
    return result;
  }

  String _errorText(int status, String body) {
    try {
      final j = jsonDecode(body);
      final e = j is Map ? j['error'] : null;
      final msg = e is Map ? e['message'] : e;
      if (msg != null) return 'LM Studio error ($status): $msg';
    } catch (_) {}
    return 'LM Studio error ($status): ${body.length > 300 ? body.substring(0, 300) : body}';
  }
}
