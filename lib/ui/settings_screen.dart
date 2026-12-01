import 'package:flutter/material.dart';

import '../services/llm_client.dart';
import '../services/web_tools.dart';
import '../settings.dart';
import '../theme.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.settings});
  final AppSettings settings;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  AppSettings get s => widget.settings;

  late final _server = TextEditingController(text: s.serverUrl);
  late final _apiKey = TextEditingController(text: s.apiKey);
  late final _brave = TextEditingController(text: s.braveKey);
  late final _tavily = TextEditingController(text: s.tavilyKey);
  late final _custom = TextEditingController(text: s.customInstructions);

  List<String> _models = [];
  String? _lmStatus;
  bool _lmOk = false;
  String? _helperStatus;
  bool _helperOk = false;
  bool _testing = false;

  @override
  void dispose() {
    for (final c in [_server, _apiKey, _brave, _tavily, _custom]) {
      c.dispose();
    }
    super.dispose();
  }

  void _set(void Function(AppSettings s) f) => setState(() => s.update(f));

  Future<void> _test() async {
    WebTools.resetPcStatus();
    setState(() {
      _testing = true;
      _lmStatus = null;
      _helperStatus = null;
    });
    final wt = WebTools(s);
    try {
      List<String>? models;
      Object? lmErr;
      ({bool ok, List<String> features, Map<String, bool> capabilities, String? error})? helperRes;

      await Future.wait([
        LlmClient(s).listModels().then((m) {
          models = m;
        }, onError: (Object e) {
          lmErr = e;
        }),
        wt.checkHelperServer().then((r) {
          helperRes = r;
        }, onError: (Object e) {
          helperRes = (
            ok: false,
            features: const [],
            capabilities: const {},
            error: '$e',
          );
        }),
      ]);

      if (!mounted) return;
      setState(() {
        if (lmErr != null) {
          _lmOk = false;
          _lmStatus = 'LM Studio (${s.apiBase}): gagal — $lmErr';
        } else {
          final m = models ?? const <String>[];
          _models = m;
          _lmOk = true;
          _lmStatus = m.isEmpty
              ? 'LM Studio (:1234): terhubung, belum ada model yang dimuat'
              : 'LM Studio (:1234): terhubung · ${m.length} model tersedia';
          if (s.model.isEmpty && m.isNotEmpty) s.update((x) => x.model = m.first);
        }

        final hr = helperRes;
        if (hr != null && hr.ok) {
          const labels = {
            'trafilatura': 'Trafilatura',
            'markitdown': 'MarkItDown',
            'faster_whisper': 'Whisper',
            'opencv': 'OpenCV',
            'crawl4ai': 'Crawl4AI',
          };
          final active = [
            for (final e in labels.entries)
              if (hr.capabilities[e.key] == true) e.value,
          ];
          _helperOk = true;
          _helperStatus = active.isEmpty
              ? 'Lentera Server (:8888): aktif'
              : 'Lentera Server (:8888): aktif (${active.join(', ')})';
        } else {
          _helperOk = false;
          _helperStatus =
              'Lentera Server (:8888): tidak terjangkau (baca halaman memakai fallback HP)${hr?.error != null ? ' — ${hr!.error}' : ''}';
        }
      });
    } finally {
      wt.dispose();
      if (mounted) setState(() => _testing = false);
    }
  }

  Widget _dropdown<T>({
    required String label,
    required T? value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isExpanded: true,
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);

    Widget section(String title, List<Widget> children) => Padding(
          padding: const EdgeInsets.only(bottom: 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 10, left: 2),
                child: Text(title,
                    style: serifStyle(size: 19, weight: FontWeight.w600, color: c.text)),
              ),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: c.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: children,
                ),
              ),
            ],
          ),
        );

    Widget hint(String t) => Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 4, left: 2),
          child: Text(t, style: sansStyle(size: 12.5, color: c.textMuted)),
        );

    Widget gap() => const SizedBox(height: 12);

    Widget switchRow(String title, String sub, bool value, ValueChanged<bool> onChanged) =>
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(title, style: sansStyle(size: 14.5, color: c.text)),
          subtitle: Text(sub, style: sansStyle(size: 12.5, color: c.textMuted)),
          value: value,
          onChanged: onChanged,
        );

    Widget sliderRow(String title, String valueText, double value, double min, double max,
            int divisions, ValueChanged<double> onChanged) =>
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(title, style: sansStyle(size: 14.5, color: c.text)),
                const Spacer(),
                Text(valueText,
                    style: sansStyle(size: 14, weight: FontWeight.w600, color: c.accent)),
              ],
            ),
            Slider(
              value: value.clamp(min, max).toDouble(),
              min: min,
              max: max,
              divisions: divisions,
              onChanged: onChanged,
            ),
          ],
        );

    final modelOptions = {..._models, if (s.model.isNotEmpty) s.model}.toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Pengaturan')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          section('Server PC', [
            TextField(
              controller: _server,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Alamat PC (IP)',
                hintText: '192.168.1.14',
              ),
              onChanged: (v) {
                WebTools.resetPcStatus();
                _set((x) => x.serverUrl = v);
              },
            ),
            hint('Cukup satu IP lokal PC (cek dengan ipconfig). Dipakai untuk:\n'
                '• LM Studio / daftar model: ${s.apiBase.isEmpty ? '-' : s.apiBase}\n'
                '• Pencarian web + Lentera Server (halaman, PDF, Word, Excel, audio, video): '
                '${s.helperBase.isEmpty ? '-' : s.helperBase}\n'
                'Di LM Studio aktifkan "Serve on Local Network".'),
            gap(),
            TextField(
              controller: _apiKey,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'API key (opsional)'),
              onChanged: (v) => s.update((x) => x.apiKey = v),
            ),
            gap(),
            Row(
              children: [
                FilledButton.icon(
                  onPressed: _testing ? null : _test,
                  icon: _testing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.wifi_tethering_rounded, size: 18),
                  label: const Text('Tes koneksi'),
                ),
              ],
            ),
            if (_lmStatus != null || _helperStatus != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_lmStatus != null)
                      Text(_lmStatus!,
                          style: sansStyle(size: 13, color: _lmOk ? c.accent : c.danger)),
                    if (_helperStatus != null) ...[
                      const SizedBox(height: 4),
                      Text(_helperStatus!,
                          style: sansStyle(
                              size: 13, color: _helperOk ? c.accent : c.textMuted)),
                    ],
                  ],
                ),
              ),
            if (modelOptions.isNotEmpty) ...[
              gap(),
              _dropdown<String>(
                label: 'Model',
                value: s.model.isEmpty ? null : s.model,
                items: [
                  for (final m in modelOptions)
                    DropdownMenuItem(
                      value: m,
                      child: Text(m, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: (v) {
                  if (v != null) _set((x) => x.model = v);
                },
              ),
            ],
          ]),
          section('Pencarian web', [
            _dropdown<String>(
              label: 'Mesin pencari',
              value: s.searchBackend,
              items: const [
                DropdownMenuItem(value: 'duckduckgo', child: Text('DuckDuckGo (gratis, tanpa key)')),
                DropdownMenuItem(value: 'searxng', child: Text('SearXNG (self-hosted)')),
                DropdownMenuItem(value: 'brave', child: Text('Brave Search API')),
                DropdownMenuItem(value: 'tavily', child: Text('Tavily API')),
              ],
              onChanged: (v) {
                if (v != null) _set((x) => x.searchBackend = v);
              },
            ),
            if (s.searchBackend == 'searxng') ...[
              hint('Memakai Lentera Server di PC: '
                  '${s.helperBase.isEmpty ? '(isi Alamat PC di atas)' : s.helperBase}'),
            ],
            if (s.searchBackend == 'brave') ...[
              gap(),
              TextField(
                controller: _brave,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Brave API key'),
                onChanged: (v) => s.update((x) => x.braveKey = v),
              ),
            ],
            if (s.searchBackend == 'tavily') ...[
              gap(),
              TextField(
                controller: _tavily,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Tavily API key'),
                onChanged: (v) => s.update((x) => x.tavilyKey = v),
              ),
            ],
            hint('Jika mesin pilihan gagal, aplikasi otomatis memakai DuckDuckGo. '
                'Wikipedia dan arXiv selalu ikut dicari bila relevan.'),
            gap(),
            sliderRow('Halaman yang dibaca per pencarian', '${s.pagesToRead}',
                s.pagesToRead.toDouble(), 0, 5, 5, (v) => _set((x) => x.pagesToRead = v.round())),
            sliderRow(
                'Batas teks per halaman',
                '${(s.maxFetchChars / 1000).toStringAsFixed(0)}rb karakter',
                s.maxFetchChars.toDouble(),
                3000,
                20000,
                17,
                (v) => _set((x) => x.maxFetchChars = (v / 1000).round() * 1000)),
            hint('Naikkan jika konteks model besar (≥16k). Turunkan jika jawaban terpotong.'),
            switchRow('Riset otomatis',
                'Untuk pertanyaan fakta, aplikasi mencari dan membaca sumber lebih dulu, lalu mencoba lagi jika jawabannya "tidak ditemukan"',
                s.autoResearch, (v) => _set((x) => x.autoResearch = v)),
            switchRow('Buka link otomatis', 'Link di pesan langsung dibaca sebelum model menjawab',
                s.autoFetchUrls, (v) => _set((x) => x.autoFetchUrls = v)),
            switchRow('Jina Reader sebagai cadangan',
                'Untuk PDF dan halaman yang butuh JavaScript (mengirim URL ke r.jina.ai)',
                s.useJina, (v) => _set((x) => x.useJina = v)),
          ]),
          section('Model', [
            Text('Mode berpikir', style: sansStyle(size: 14.5, color: c.text)),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'off', label: Text('Mati')),
                ButtonSegment(value: 'short', label: Text('Rendah')),
                ButtonSegment(value: 'medium', label: Text('Sedang')),
                ButtonSegment(value: 'full', label: Text('Tinggi')),
              ],
              selected: {s.thinking},
              onSelectionChanged: (v) => _set((x) => x.thinking = v.first),
            ),
            hint('Diteruskan ke template model sebagai reasoning_effort (low / medium / xhigh). '
                'Rendah: juga dipotong otomatis jika melewati ±1K token. '
                'Mati: tanpa berpikir, paling cepat.'),
            gap(),
            sliderRow('Temperature', s.temperature.toStringAsFixed(1), s.temperature, 0, 1.5, 15,
                (v) => _set((x) => x.temperature = double.parse(v.toStringAsFixed(1)))),
            sliderRow('Maks. langkah tool', '${s.maxSteps}', s.maxSteps.toDouble(), 1, 10, 9,
                (v) => _set((x) => x.maxSteps = v.round())),
            gap(),
            TextField(
              controller: _custom,
              minLines: 3,
              maxLines: 8,
              decoration: const InputDecoration(
                labelText: 'Instruksi tambahan (opsional)',
                hintText: 'Mis. "Jawab singkat, pakai bahasa santai."',
                alignLabelWithHint: true,
              ),
              onChanged: (v) => s.update((x) => x.customInstructions = v),
            ),
          ]),
          section('Kompatibilitas', [
            switchRow(
                'Mode kompatibilitas tool',
                'Aktifkan jika model mengaku hasil pencarian kosong padahal ada sumbernya. '
                    'Hasil tool dikirim sebagai pesan biasa, bukan format tool.',
                s.toolCompat,
                (v) => _set((x) => x.toolCompat = v)),
            switchRow(
                'Kirim video langsung',
                'Video ≤30 MB dikirim utuh untuk model yang memahami video (mis. Qwen3.8). '
                    'Jika ditolak, otomatis dikirim sebagai 6 frame gambar.',
                s.nativeVideo,
                (v) => _set((x) => x.nativeVideo = v)),
          ]),
          section('Tampilan', [
            SegmentedButton<ThemeMode>(
              segments: const [
                ButtonSegment(value: ThemeMode.system, label: Text('Sistem')),
                ButtonSegment(value: ThemeMode.light, label: Text('Terang')),
                ButtonSegment(value: ThemeMode.dark, label: Text('Gelap')),
              ],
              selected: {s.themeMode},
              onSelectionChanged: (v) => _set((x) => x.themeMode = v.first),
            ),
          ]),
        ],
      ),
    );
  }
}
