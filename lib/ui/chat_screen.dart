import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../services/agent.dart';
import '../services/attachments.dart';
import '../services/llm_client.dart';
import '../services/suggestions.dart';
import '../services/text_utils.dart';
import '../settings.dart';
import '../storage.dart';
import '../theme.dart';
import 'message_view.dart';
import 'settings_screen.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.settings});
  final AppSettings settings;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _store = ConversationStore();
  final _input = TextEditingController();
  final _drawerSearch = TextEditingController();
  final _scroll = ScrollController();
  final _focus = FocusNode();
  late final Agent _agent = Agent(widget.settings);

  List<Conversation> _convs = [];
  Conversation _current = Conversation.create();
  bool _busy = false;
  bool _stick = true; // ikuti jawaban ke bawah
  bool _userDragging = false;
  bool _showJump = false; // tampilkan tombol "ke bawah"
  Timer? _tick;
  int? _ctxMax;
  bool? _vision; // null = belum diketahui
  late final AttachmentService _att = AttachmentService(widget.settings);
  final List<_Pending> _pending = [];
  List<Suggestion> _suggestions = SuggestionService.offline();
  bool _loadingSuggestions = false;
  bool _compressing = false;

  AppSettings get s => widget.settings;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refreshSuggestions());
    _loadCtx();
  }

  Future<void> _load() async {
    final list = await _store.loadAll();
    if (!mounted) return;
    setState(() => _convs = list);
  }

  Future<void> _loadCtx() async {
    final info = await LlmClient(s).modelInfo();
    if (mounted) {
      setState(() {
        _ctxMax = info.context;
        _vision = info.vision;
      });
    }
  }

  bool get _pendingBusy => _pending.any((p) => p.busy);
  List<Attachment> get _readyAttachments =>
      [for (final p in _pending) if (p.result != null) p.result!];

  List<String> get _pendingAttachmentPaths => [
        for (final p in _pending)
          if (p.result != null) ...[
            ...p.result!.imagePaths,
            if (p.result!.videoPath.isNotEmpty) p.result!.videoPath,
          ],
      ];

  Future<void> _pick(Future<List<PickedItem>> Function() picker) async {
    List<PickedItem> items;
    try {
      items = await picker();
    } catch (e) {
      _toast('Gagal memilih file: $e');
      return;
    }
    if (items.isEmpty) return;
    for (final it in items) {
      final p = _Pending(it);
      setState(() => _pending.add(p));
      final k = AttachmentService.kindOf(it.ext);
      if (_vision == false && (k == AttachmentKind.image || k == AttachmentKind.video)) {
        _toast('Model aktif tidak mendukung gambar. Untuk video hanya transkrip suaranya yang dipakai.');
      }
      _att.process(it).then((a) {
        if (p.cancelled) {
          AttachmentService.deleteFiles([
            ...a.imagePaths,
            if (a.videoPath.isNotEmpty) a.videoPath,
          ]).then<void>((_) {}, onError: (_) {});
          return;
        }
        if (mounted) setState(() => p.result = a);
      }).catchError((Object e) {
        if (p.cancelled) return;
        if (mounted) {
          setState(() => p.error = e.toString().replaceFirst('Exception: ', ''));
        }
      });
    }
  }

  void _removePending(int index) {
    final p = _pending.removeAt(index);
    p.cancelled = true;
    final a = p.result;
    if (a != null) {
      AttachmentService.deleteFiles([
        ...a.imagePaths,
        if (a.videoPath.isNotEmpty) a.videoPath,
      ]).then<void>((_) {}, onError: (_) {});
    }
    setState(() {});
  }

  void _showAttachMenu() {
    final c = AppColors.of(context);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        Widget item(IconData icon, String title, String sub, Future<List<PickedItem>> Function() f) =>
            ListTile(
              leading: Icon(icon, color: c.text),
              title: Text(title, style: sansStyle(size: 15, color: c.text)),
              subtitle: Text(sub, style: sansStyle(size: 12.5, color: c.textMuted)),
              onTap: () {
                Navigator.pop(ctx);
                _pick(f);
              },
            );
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              item(Icons.photo_camera_outlined, 'Kamera', 'Ambil foto', _att.fromCamera),
              item(Icons.photo_library_outlined, 'Foto & video', 'Dari galeri', _att.fromGallery),
              item(Icons.attach_file_rounded, 'File',
                  'PDF, Word, Excel, PowerPoint, teks, audio, video…', _att.fromFiles),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  // Perkiraan token riwayat di-cache: dihitung ulang hanya saat percakapan berubah,
  // bukan setiap huruf diketik (penyebab lag saat mengetik).
  String _estKey = '';
  int _estBase = 0;

  int get _baseEstimate {
    final msgs = _current.messages;
    final key = '${_current.id}|${msgs.length}|${_current.summaryIndex}|'
        '${msgs.isEmpty ? 0 : msgs.last.content.length}|${s.webEnabled}|${s.thinking}';
    if (key != _estKey) {
      _estKey = key;
      _estBase = _agent.estimateContext(_current, '');
    }
    return _estBase;
  }

  int get _estimate => _baseEstimate + estimateTokens(_input.text);

  bool get _canCompress {
    if (_busy || _compressing) return false;
    final rest = _current.messages.length - _current.summaryIndex;
    return rest >= 2;
  }

  Future<void> _compress() async {
    if (!_canCompress) return;
    final before = _estimate;
    setState(() => _compressing = true);
    _toast('Meringkas sesi…');
    try {
      final summary = await _agent.summarize(_current, contextTokens: _ctxMax);
      setState(() {
        _current.summary = summary;
        _current.summaryFromTokens = before;
        _current.summaryIndex = _current.messages.length;
      });
      await _store.saveOne(_current);
      _toast('Sesi diringkas: ${fmtTokens(before)} → ${fmtTokens(_estimate)} token');
      _scrollToBottom(force: true);
    } catch (e) {
      _toast('Gagal meringkas: ${e.toString().replaceFirst('Exception: ', '')}');
    } finally {
      if (mounted) setState(() => _compressing = false);
    }
  }

  void _showContextSheet() {
    final c = AppColors.of(context);
    final est = _estimate;
    final max = _ctxMax;
    final ratio = max == null || max == 0 ? null : (est / max).clamp(0.0, 1.0).toDouble();
    ChatMessage? lastAsst;
    for (final m in _current.messages.reversed) {
      if (m.role == 'assistant' && m.promptTokens > 0) {
        lastAsst = m;
        break;
      }
    }
    Widget row(String a, String b) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(children: [
            Expanded(child: Text(a, style: sansStyle(size: 14, color: c.textMuted))),
            Text(b, style: sansStyle(size: 14, weight: FontWeight.w600, color: c.text)),
          ]),
        );
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Pemakaian konteks',
                  style: serifStyle(size: 19, weight: FontWeight.w600, color: c.text)),
              const SizedBox(height: 12),
              if (ratio != null) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: ratio,
                    minHeight: 8,
                    backgroundColor: c.surface,
                    color: ratio > 0.8 ? c.danger : c.accent,
                  ),
                ),
                const SizedBox(height: 10),
              ],
              row('Konteks yang akan dikirim', '≈ ${fmtTokens(est)} token'),
              row('Batas konteks model', max == null ? 'tidak diketahui' : fmtTokens(max)),
              if (lastAsst != null)
                row('Permintaan terakhir',
                    '${fmtTokens(lastAsst.promptTokens)} masuk · ${fmtTokens(lastAsst.completionTokens)} keluar'),
              if (_current.summary.isNotEmpty)
                row('Sudah diringkas', 'dari ≈ ${fmtTokens(_current.summaryFromTokens)}'),
              const SizedBox(height: 8),
              Text(
                'Hasil pencarian web ikut memakan konteks selama satu jawaban berlangsung, '
                'jadi pemakaian sesaat bisa lebih besar dari angka di atas.',
                style: sansStyle(size: 12.5, color: c.textMuted),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _canCompress
                      ? () {
                          Navigator.pop(ctx);
                          _compress();
                        }
                      : null,
                  icon: const Icon(Icons.compress_rounded, size: 18),
                  label: const Text('Ringkas sesi ini'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool get _atBottom {
    if (!_scroll.hasClients) return true;
    final p = _scroll.position;
    return p.pixels >= p.maxScrollExtent - 40;
  }

  void _onScroll() {
    final show = !_atBottom;
    if (show != _showJump && mounted) setState(() => _showJump = show);
  }

  /// Hanya gerakan jari user yang boleh menghentikan/menyalakan auto-scroll,
  /// bukan lompatan otomatis dari aplikasi sendiri.
  bool _onScrollNotification(ScrollNotification n) {
    if (n is ScrollStartNotification && n.dragDetails != null) {
      _userDragging = true;
    } else if (n is UserScrollNotification) {
      if (n.direction == ScrollDirection.forward) _stick = false; // geser ke atas
    } else if (n is ScrollEndNotification) {
      _userDragging = false;
      if (_atBottom) _stick = true; // kembali ke paling bawah → ikuti lagi
    }
    return false;
  }

  void _jumpToBottom() {
    _stick = true;
    if (_scroll.hasClients) {
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    _agent.dispose();
    _input.dispose();
    _drawerSearch.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Menggabungkan update streaming agar UI tidak rebuild ratusan kali per detik.
  void _scheduleUpdate() {
    _tick ??= Timer(const Duration(milliseconds: 50), () {
      _tick = null;
      if (!mounted) return;
      setState(() {});
      _scrollToBottom();
    });
  }

  void _scrollToBottom({bool force = false}) {
    if (!force && (!_stick || _userDragging)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      if (!force && (!_stick || _userDragging)) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _toast(String msg) {
    if (!mounted) return;
    showToast(context, msg);
  }

  Future<bool> _ensureModel() async {
    if (s.model.isNotEmpty) return true;
    try {
      final models = await LlmClient(s).listModels();
      if (models.isNotEmpty) {
        s.update((x) => x.model = models.first);
        return true;
      }
      _toast('Tidak ada model yang dimuat di LM Studio.');
    } catch (e) {
      _toast('Tidak bisa terhubung ke LM Studio. Cek alamat server di Pengaturan.');
    }
    return false;
  }

  Future<void> _send({List<Attachment>? reuse}) async {
    final attachments = reuse ?? _readyAttachments;
    var text = _input.text.trim();
    if ((text.isEmpty && attachments.isEmpty) || _busy || _pendingBusy) return;
    HapticFeedback.lightImpact();
    if (!await _ensureModel()) return;
    if (text.isEmpty) text = 'Tolong jelaskan isi lampiran ini.';

    _input.clear();
    setState(() => _pending.clear());
    final user = ChatMessage(role: 'user', content: text, attachments: attachments);
    final out = ChatMessage(role: 'assistant', streaming: true);
    setState(() {
      _current.messages
        ..add(user)
        ..add(out);
      if (_current.title.isEmpty) {
        _current.title = text.length > 48 ? '${text.substring(0, 48)}…' : text;
      }
      _current.updated = DateTime.now();
      _convs.remove(_current);
      _convs.insert(0, _current);
      _busy = true;
      _stick = true;
    });
    _scrollToBottom(force: true);

    try {
      await _agent.run(_current, out, _scheduleUpdate, sendImages: _vision != false);
    } catch (e) {
      out.error = e.toString();
    } finally {
      out.streaming = false;
      _current.updated = DateTime.now();
      if (mounted) setState(() => _busy = false);
      await _store.saveOne(_current);
      await _store.pruneExcess(_convs);
      _scrollToBottom();
    }
  }

  Future<void> _editLastUserMessage(int userIdx) async {
    if (_busy || _compressing) return;
    final msgs = _current.messages;
    if (userIdx < 0 || userIdx >= msgs.length || msgs[userIdx].role != 'user') return;
    final oldMsg = msgs[userIdx];
    final edited = await showDialog<String>(
      context: context,
      builder: (_) => _TextPromptDialog(
        title: 'Edit pesan',
        initial: oldMsg.content,
        confirmLabel: 'Kirim ulang',
        multiline: true,
      ),
    );
    if (edited == null || edited.trim().isEmpty || !mounted) return;
    setState(() {
      msgs.removeRange(userIdx, msgs.length);
      _input.text = edited.trim();
    });
    await _send(reuse: oldMsg.attachments);
  }

  void _retry() {
    if (_busy || _current.messages.length < 2) return;
    final last = _current.messages.last;
    final prev = _current.messages[_current.messages.length - 2];
    if (last.role != 'assistant' || prev.role != 'user') return;
    setState(() {
      _current.messages.removeLast();
      _current.messages.removeLast();
      _input.text = prev.content;
    });
    _send(reuse: prev.attachments);
  }

  void _newChat() {
    if (_busy) return;
    setState(() => _current = Conversation.create());
    _refreshSuggestions();
  }

  Future<void> _refreshSuggestions() async {
    if (_loadingSuggestions) return;
    setState(() {
      _loadingSuggestions = true;
      _suggestions = SuggestionService.offline();
    });
    final list = await SuggestionService.load();
    if (!mounted) return;
    setState(() {
      _suggestions = list;
      _loadingSuggestions = false;
    });
  }

  void _open(Conversation c) {
    if (_busy) return;
    setState(() {
      _current = c;
      _stick = true;
    });
    Navigator.of(context).pop();
    _scrollToBottom(force: true);
  }

  Future<void> _rename(Conversation c) async {
    final title = await showDialog<String>(
      context: context,
      builder: (_) => _TextPromptDialog(
        title: 'Ubah judul',
        initial: c.title,
        confirmLabel: 'Simpan',
      ),
    );
    if (title == null || title.trim().isEmpty || !mounted) return;
    setState(() => c.title = title.trim());
    await _store.saveOne(c);
  }

  void _showConvActions(Conversation c) {
    final colors = AppColors.of(context);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(Icons.edit_outlined, color: colors.text),
              title: Text('Ubah judul', style: sansStyle(size: 15, color: colors.text)),
              onTap: () {
                Navigator.pop(ctx);
                _rename(c);
              },
            ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: colors.danger),
              title: Text('Hapus percakapan', style: sansStyle(size: 15, color: colors.danger)),
              onTap: () {
                Navigator.pop(ctx);
                _delete(c);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _delete(Conversation c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hapus percakapan?'),
        content: Text(c.title.isEmpty ? 'Tanpa judul' : c.title),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Hapus')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() {
      _convs.remove(c);
      if (identical(c, _current)) _current = Conversation.create();
    });
    await _store.deleteOne(c.id);
    _store
        .cleanupOrphanAttachments(_convs, keepPaths: _pendingAttachmentPaths)
        .then<void>((_) {}, onError: (_) {});
  }

  Future<void> _pickModel() async {
    final c = AppColors.of(context);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => FutureBuilder<List<String>>(
        future: LlmClient(s).listModels(),
        builder: (ctx, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const SizedBox(
                height: 160, child: Center(child: CircularProgressIndicator()));
          }
          if (snap.hasError) {
            return Padding(
              padding: const EdgeInsets.all(24),
              child: Text('Gagal memuat model: ${snap.error}',
                  style: sansStyle(color: c.danger)),
            );
          }
          final models = snap.data ?? [];
          if (models.isEmpty) {
            return const Padding(
              padding: EdgeInsets.all(24),
              child: Text('Belum ada model. Muat model di LM Studio terlebih dahulu.'),
            );
          }
          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text('Pilih model',
                      style: serifStyle(size: 18, weight: FontWeight.w600, color: c.text)),
                ),
                for (final m in models)
                  ListTile(
                    title: Text(m, style: sansStyle(color: c.text)),
                    trailing: m == s.model
                        ? Icon(Icons.check_rounded, color: c.accent)
                        : null,
                    onTap: () {
                      s.update((x) => x.model = m);
                      Navigator.pop(ctx);
                      _loadCtx();
                    },
                  ),
              ],
            ),
          );
        },
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => SettingsScreen(settings: s)),
    );
    if (mounted) setState(() {});
    _loadCtx();
  }

  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _current.title.isEmpty ? 'Lentera' : _current.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: 'Ringkas sesi',
            icon: _compressing
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: c.accent),
                  )
                : const Icon(Icons.compress_rounded),
            onPressed: _canCompress ? _compress : null,
          ),
          IconButton(
            tooltip: 'Chat baru',
            icon: const Icon(Icons.edit_note_rounded),
            onPressed: _busy || _compressing ? null : _newChat,
          ),
        ],
      ),
      drawer: _buildDrawer(c),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: _current.messages.isEmpty
                  ? _buildEmpty(c)
                  : Stack(
                      children: [
                        _buildList(),
                        if (_showJump)
                          Positioned(
                            bottom: 10,
                            left: 0,
                            right: 0,
                            child: Center(
                              child: Material(
                                color: c.surface,
                                shape: CircleBorder(side: BorderSide(color: c.border)),
                                elevation: 2,
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: _jumpToBottom,
                                  child: Padding(
                                    padding: const EdgeInsets.all(8),
                                    child: Icon(Icons.arrow_downward_rounded,
                                        size: 20, color: c.text),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
            ),
            _buildComposer(c),
          ],
        ),
      ),
    );
  }

  Widget _buildList() {
    final msgs = _current.messages;
    final hasSummary = _current.summary.isNotEmpty;
    final divider = _current.summaryIndex.clamp(0, msgs.length).toInt();
    final lastUserIdx = msgs.lastIndexWhere((m) => m.role == 'user');
    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
      itemCount: msgs.length + (hasSummary ? 1 : 0),
      itemBuilder: (context, idx) {
        if (hasSummary && idx == divider) {
          return SummaryDivider(
            summary: _current.summary,
            fromTokens: _current.summaryFromTokens,
          );
        }
        final i = hasSummary && idx > divider ? idx - 1 : idx;
        final m = msgs[i];
        if (m.role == 'user') {
          return UserBubble(
            message: m,
            onEdit: i == lastUserIdx && !_busy && !_compressing
                ? () => _editLastUserMessage(i)
                : null,
          );
        }
        final isLast = i == msgs.length - 1;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AssistantView(
              message: m,
              onRetry: isLast && !_busy && !_compressing ? _retry : null,
            ),
            if (isLast && !_busy && m.error != null)
              TextButton.icon(
                onPressed: _retry,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Coba lagi'),
              ),
            if (isLast && !_busy)
              Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 8),
                child: Text(
                  'Lentera memakai AI dan bisa keliru.',
                  style: sansStyle(size: 12.5, color: AppColors.of(context).textMuted),
                ),
              ),
          ],
        );
      },
      ),
    );
  }

  Widget _buildEmpty(AppColors c) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Image.asset('assets/logo.png', width: 56, height: 56),
            ),
            const SizedBox(height: 14),
            Text(
              'Mau cari tahu apa hari ini?',
              textAlign: TextAlign.center,
              style: serifStyle(size: 26, weight: FontWeight.w500, color: c.text, height: 1.25),
            ),
            const SizedBox(height: 8),
            Text(
              s.model.isEmpty ? 'Atur server LM Studio di Pengaturan' : s.model,
              textAlign: TextAlign.center,
              style: sansStyle(size: 13, color: c.textMuted),
            ),
            const SizedBox(height: 24),
            Column(
              children: [
                for (final sg in _suggestions)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Material(
                      color: c.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: BorderSide(color: c.border),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () {
                          _input.text = sg.prompt;
                          _input.selection =
                              TextSelection.collapsed(offset: sg.prompt.length);
                          _focus.requestFocus();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                          child: Row(
                            children: [
                              Icon(
                                sg.fresh ? Icons.newspaper_rounded : Icons.lightbulb_outline_rounded,
                                size: 17,
                                color: sg.fresh ? c.accent : c.textMuted,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  sg.label,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: sansStyle(size: 13.5, color: c.text, height: 1.35),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                TextButton.icon(
                  onPressed: _loadingSuggestions ? null : _refreshSuggestions,
                  icon: _loadingSuggestions
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 1.8, color: c.textMuted),
                        )
                      : Icon(Icons.refresh_rounded, size: 17, color: c.textMuted),
                  label: Text('Saran lain', style: sansStyle(size: 13, color: c.textMuted)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildComposer(AppColors c) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 8),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: c.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 12,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_pending.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 2),
              child: SizedBox(
                height: 64,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _pending.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, i) => _PendingChip(
                    item: _pending[i],
                    onRemove: () => _removePending(i),
                  ),
                ),
              ),
            ),
          TextField(
            controller: _input,
            focusNode: _focus,
            minLines: 1,
            maxLines: 6,
            keyboardType: TextInputType.multiline,
            textInputAction: TextInputAction.newline,
            textCapitalization: TextCapitalization.sentences,
            autocorrect: true,
            enableSuggestions: true,
            style: sansStyle(size: 15.5, color: c.text),
            decoration: InputDecoration(
              hintText: 'Tanyakan apa saja…',
              hintStyle: sansStyle(size: 15.5, color: c.textMuted),
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(vertical: 10),
            ),
          ),
          Row(
            children: [
              Material(
                color: Colors.transparent,
                shape: CircleBorder(side: BorderSide(color: c.border)),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: _busy ? null : _showAttachMenu,
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Icon(Icons.add_rounded, size: 20, color: c.text),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _PillToggle(
                icon: Icons.language_rounded,
                label: 'Web',
                active: s.webEnabled,
                onTap: () => setState(() => s.update((x) => x.webEnabled = !x.webEnabled)),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: _busy ? null : _pickModel,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            s.model.isEmpty ? 'Pilih model' : s.model,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: sansStyle(size: 13, color: c.textMuted),
                          ),
                        ),
                        Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: c.textMuted),
                      ],
                    ),
                  ),
                ),
              ),
              const Spacer(),
              // Hanya bagian ini yang ikut diperbarui saat mengetik.
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _input,
                builder: (context, value, _) {
                  final canSend =
                      (value.text.trim().isNotEmpty || _readyAttachments.isNotEmpty) &&
                          !_busy &&
                          !_pendingBusy;
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _TokenChip(
                        tokens: _baseEstimate + estimateTokens(value.text),
                        max: _ctxMax,
                        onTap: _showContextSheet,
                      ),
                      const SizedBox(width: 6),
                      _busy
                          ? _RoundButton(
                              icon: Icons.stop_rounded,
                              color: c.text,
                              iconColor: c.bg,
                              onTap: () {
                                HapticFeedback.lightImpact();
                                _agent.cancel();
                              },
                            )
                          : _RoundButton(
                              icon: Icons.arrow_upward_rounded,
                              color: canSend ? c.accent : c.border,
                              iconColor: Colors.white,
                              onTap: canSend ? () => _send() : null,
                            ),
                    ],
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _dateGroupLabel(DateTime dt, DateTime today) {
    final day = DateTime(dt.year, dt.month, dt.day);
    final diff = today.difference(day).inDays;
    if (diff <= 0) return 'Hari ini';
    if (diff == 1) return 'Kemarin';
    if (diff < 7) return '7 hari terakhir';
    if (diff < 30) return '30 hari terakhir';
    return 'Lebih lama';
  }

  Widget _buildDrawer(AppColors c) {
    return Drawer(
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: [
                  Text('Lentera',
                      style: serifStyle(size: 24, weight: FontWeight.w600, color: c.text)),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Chat baru',
                    icon: Icon(Icons.edit_note_rounded, color: c.accent),
                    onPressed: _busy
                        ? null
                        : () {
                            _newChat();
                            Navigator.pop(context);
                          },
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
              child: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _drawerSearch,
                builder: (context, val, _) => TextField(
                  controller: _drawerSearch,
                  style: sansStyle(size: 13.5, color: c.text),
                  decoration: InputDecoration(
                    hintText: 'Cari riwayat…',
                    hintStyle: sansStyle(size: 13.5, color: c.textMuted),
                    prefixIcon: Icon(Icons.search_rounded, size: 18, color: c.textMuted),
                    suffixIcon: val.text.isEmpty
                        ? null
                        : IconButton(
                            icon: Icon(Icons.close_rounded, size: 17, color: c.textMuted),
                            onPressed: _drawerSearch.clear,
                          ),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: c.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: c.border),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _drawerSearch,
                builder: (context, val, _) {
                  final q = val.text.trim().toLowerCase();
                  final filtered = q.isEmpty
                      ? _convs
                      : _convs
                          .where((conv) =>
                              conv.title.toLowerCase().contains(q) ||
                              conv.messages.any((m) => m.content.toLowerCase().contains(q)))
                          .toList();
                  if (filtered.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        _convs.isEmpty ? 'Belum ada percakapan.' : 'Tidak ada yang cocok.',
                        style: sansStyle(size: 14, color: c.textMuted),
                      ),
                    );
                  }
                  final now = DateTime.now();
                  final today = DateTime(now.year, now.month, now.day);
                  final rows = <Object>[]; // String header | Conversation item
                  String? lastGroup;
                  for (final conv in filtered) {
                    final grp = _dateGroupLabel(conv.updated, today);
                    if (grp != lastGroup) {
                      rows.add(grp);
                      lastGroup = grp;
                    }
                    rows.add(conv);
                  }
                  return ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    itemCount: rows.length,
                    itemBuilder: (context, i) {
                      final item = rows[i];
                      if (item is String) {
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                          child: Text(item,
                              style: sansStyle(
                                  size: 12, weight: FontWeight.w600, color: c.textMuted)),
                        );
                      }
                      final conv = item as Conversation;
                      final selected = identical(conv, _current);
                      return ListTile(
                        dense: true,
                        selected: selected,
                        selectedTileColor: c.accentSoft,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                        title: Text(
                          conv.title.isEmpty ? 'Tanpa judul' : conv.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: sansStyle(size: 14, color: c.text),
                        ),
                        onTap: () => _open(conv),
                        onLongPress: () => _showConvActions(conv),
                      );
                    },
                  );
                },
              ),
            ),
            Divider(height: 1, color: c.border),
            ListTile(
              leading: Icon(Icons.tune_rounded, color: c.text),
              title: Text('Pengaturan', style: sansStyle(size: 14.5, color: c.text)),
              onTap: () {
                Navigator.pop(context);
                _openSettings();
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _PillToggle extends StatelessWidget {
  const _PillToggle({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active ? c.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: active ? Colors.transparent : c.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: active ? c.accent : c.textMuted),
            const SizedBox(width: 5),
            Text(label,
                style: sansStyle(
                    size: 13,
                    weight: FontWeight.w500,
                    color: active ? c.accent : c.textMuted)),
          ],
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.color,
    required this.iconColor,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final Color iconColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 38,
          height: 38,
          child: Icon(icon, size: 20, color: iconColor),
        ),
      ),
    );
  }
}

class _TokenChip extends StatelessWidget {
  const _TokenChip({required this.tokens, required this.max, required this.onTap});

  final int tokens;
  final int? max;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final ratio = (max == null || max == 0) ? 0.0 : tokens / max!;
    final color = ratio > 0.8
        ? c.danger
        : ratio > 0.6
            ? c.accent
            : c.textMuted;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.arrow_upward_rounded, size: 14, color: color),
            const SizedBox(width: 2),
            Text(fmtTokens(tokens),
                style: sansStyle(size: 13, weight: FontWeight.w500, color: color)),
          ],
        ),
      ),
    );
  }
}

class _Pending {
  _Pending(this.item);
  final PickedItem item;
  Attachment? result;
  String? error;
  bool cancelled = false;
  bool get busy => result == null && error == null;
}

class _TextPromptDialog extends StatefulWidget {
  const _TextPromptDialog({
    required this.title,
    required this.initial,
    required this.confirmLabel,
    this.multiline = false,
  });

  final String title;
  final String initial;
  final String confirmLabel;
  final bool multiline;

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        minLines: widget.multiline ? 2 : 1,
        maxLines: widget.multiline ? 6 : 1,
        textCapitalization: TextCapitalization.sentences,
        onSubmitted: widget.multiline
            ? null
            : (v) => Navigator.pop(context, v.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Batal'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _ctrl.text),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

class _PendingChip extends StatelessWidget {
  const _PendingChip({required this.item, required this.onRemove});
  final _Pending item;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final a = item.result;
    final kind = AttachmentService.kindOf(item.item.ext);
    final thumb = a != null && a.imagePaths.isNotEmpty ? a.imagePaths.first : null;

    Widget body;
    if (thumb != null && kind == AttachmentKind.image) {
      body = ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Image.file(File(thumb), width: 64, height: 64, fit: BoxFit.cover),
      );
    } else {
      body = Container(
        width: 170,
        height: 64,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: c.surfaceAlt,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: item.error != null ? c.danger : c.border),
        ),
        child: Row(
          children: [
            Icon(attachmentIcon(kind), size: 22, color: c.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: sansStyle(size: 12.5, weight: FontWeight.w500, color: c.text)),
                  Text(
                    item.error ??
                        (item.busy
                            ? 'Memproses…'
                            : (a!.note.isNotEmpty ? a.note : formatBytes(item.item.size))),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: sansStyle(
                        size: 11.5, color: item.error != null ? c.danger : c.textMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        body,
        if (item.busy)
          Positioned.fill(
            child: Container(
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: c.accent),
                ),
              ),
            ),
          ),
        Positioned(
          top: -6,
          right: -6,
          child: GestureDetector(
            onTap: onRemove,
            child: Container(
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(color: c.text, shape: BoxShape.circle),
              child: Icon(Icons.close_rounded, size: 14, color: c.bg),
            ),
          ),
        ),
      ],
    );
  }
}
