import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';

import '../models.dart';
import '../services/attachments.dart';
import '../services/text_utils.dart';
import '../theme.dart';

Future<void> openLink(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null) return;
  await launchUrl(uri, mode: LaunchMode.externalApplication);
}

String _domainOf(String url) {
  final u = Uri.tryParse(url.startsWith('http') ? url : 'https://$url');
  final h = u?.host ?? url;
  return h.startsWith('www.') ? h.substring(4) : h;
}

/// Penanda sitasi dari model: [1], [1][2], atau [1, 2].
const String _citePattern = r'[ \t]*(?:\[\d{1,2}(?:\s*,\s*\d{1,2})*\])+(?![(\[:])';
final RegExp _citeRe = RegExp(_citePattern);

List<int> _citeIds(String marker) =>
    RegExp(r'\d+').allMatches(marker).map((m) => int.parse(m.group(0)!)).toSet().toList();

/// Teks jawaban tanpa penanda sitasi (untuk disalin).
String stripCitations(String text) => text.replaceAll(_citeRe, '');

/// Membuang bagian "Sumber:" buatan model di ujung jawaban, karena aplikasi
/// sudah menampilkan daftar sumber sendiri.
String dropTrailingSources(String text) {
  final m = RegExp(
    r'\n[ \t]*(?:#{1,4}[ \t]*)?(?:\*\*)?(?:Sumber|Sources|Referensi|References)(?:\*\*)?[ \t]*:?(?:\*\*)?[ \t]*\n(?:[ \t]*(?:[-*•]|\d+\.|\[\d+\])[^\n]*\n?|[ \t]*\n)+\s*$',
    caseSensitive: false,
  ).firstMatch(text);
  return m == null ? text : text.substring(0, m.start).trimRight();
}

/// Sumber yang benar-benar dirujuk di jawaban, sesuai urutan kemunculan.
List<SourceRef> citedSources(String content, List<SourceRef> sources) {
  final byN = {for (final s in sources) s.n: s};
  final out = <SourceRef>[];
  for (final m in _citeRe.allMatches(content)) {
    for (final n in _citeIds(m.group(0)!)) {
      final s = byN[n];
      if (s != null && !out.contains(s)) out.add(s);
    }
  }
  return out;
}

const Map<String, String> _knownSites = {
  'wikipedia.org': 'Wikipedia',
  'wikimedia.org': 'Wikimedia',
  'youtube.com': 'YouTube',
  'youtu.be': 'YouTube',
  'tiktok.com': 'TikTok',
  'fandom.com': 'Fandom',
  'reddit.com': 'Reddit',
  'x.com': 'X',
  'twitter.com': 'X',
  'instagram.com': 'Instagram',
  'facebook.com': 'Facebook',
  'github.com': 'GitHub',
  'medium.com': 'Medium',
  'arxiv.org': 'arXiv',
  'tvtropes.org': 'TV Tropes',
  'imdb.com': 'IMDb',
  'kompas.com': 'Kompas',
  'detik.com': 'detikcom',
  'cnnindonesia.com': 'CNN Indonesia',
  'cnbcindonesia.com': 'CNBC Indonesia',
  'tempo.co': 'Tempo',
  'antaranews.com': 'Antara',
  'liputan6.com': 'Liputan6',
  'tribunnews.com': 'Tribunnews',
  'kumparan.com': 'kumparan',
  'bbc.com': 'BBC',
  'bbc.co.uk': 'BBC',
  'reuters.com': 'Reuters',
  'bi.go.id': 'Bank Indonesia',
  'news.google.com': 'Google News',
};

const Set<String> _secondLevel = {'co', 'go', 'ac', 'or', 'com', 'net', 'org', 'web', 'sch', 'my', 'gov', 'edu'};

/// Nama situs yang enak dibaca: "TV Tropes", "Wikipedia", "Kompas".
String siteName(SourceRef s) {
  final host = s.domain.toLowerCase();
  for (final e in _knownSites.entries) {
    if (host == e.key || host.endsWith('.${e.key}')) return e.value;
  }
  final parts = host.split('.');
  var label = parts.length >= 2 ? parts[parts.length - 2] : host;
  if (parts.length >= 3 && _secondLevel.contains(label)) label = parts[parts.length - 3];

  // Judul halaman sering berakhiran nama situsnya: "... - Wikipedia", "... | Kompas.com".
  final bits = s.title.split(RegExp(r'\s[-|–—·]\s'));
  if (bits.length > 1) {
    final tail = bits.last.trim();
    final norm = tail.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (tail.length >= 2 &&
        tail.length <= 28 &&
        norm.isNotEmpty &&
        (norm.contains(label) || label.contains(norm))) {
      return tail;
    }
  }
  if (label.isEmpty) return s.domain;
  return label[0].toUpperCase() + label.substring(1);
}

/// Chip sitasi kecil seperti di Claude: nama situs, "+N" jika lebih dari satu.
class CiteChip extends StatelessWidget {
  const CiteChip({super.key, required this.sources});
  final List<SourceRef> sources;

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final more = sources.length > 1 ? ' +${sources.length - 1}' : '';
    return SelectionContainer.disabled(
      child: Padding(
        padding: const EdgeInsets.only(left: 4, right: 1),
        child: GestureDetector(
          onTap: () => sources.length == 1
              ? openLink(sources.first.url)
              : _showSourcesSheet(context, sources),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: c.border, width: 0.8),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 150),
              child: Text(
                '${siteName(sources.first)}$more',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: sansStyle(size: 12, color: c.textMuted, weight: FontWeight.w500),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

void _showSourcesSheet(BuildContext context, List<SourceRef> sources) {
  final c = AppColors.of(context);
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: c.surface,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
        children: [
          for (final s in sources)
            ListTile(
              title: Text(s.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: sansStyle(size: 14.5, color: c.text, weight: FontWeight.w500)),
              subtitle: Text(siteName(s), style: sansStyle(size: 12.5, color: c.textMuted)),
              trailing: Icon(Icons.open_in_new_rounded, size: 18, color: c.textMuted),
              onTap: () {
                Navigator.pop(ctx);
                openLink(s.url);
              },
            ),
        ],
      ),
    ),
  );
}

/// Mengubah [1] di Markdown menjadi elemen <cite> (hanya jika nomornya ada).
class _CiteSyntax extends md.InlineSyntax {
  _CiteSyntax(this.byN) : super(_citePattern);
  final Map<int, SourceRef> byN;

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final ids = _citeIds(match.group(0)!).where(byN.containsKey).toList();
    if (ids.isEmpty) {
      parser.addNode(md.Text(match.group(0)!));
    } else {
      parser.addNode(md.Element.text('cite', ids.join(',')));
    }
    return true;
  }
}

class _CiteBuilder extends MarkdownElementBuilder {
  _CiteBuilder(this.byN);
  final Map<int, SourceRef> byN;

  @override
  Widget? visitElementAfterWithContext(BuildContext context, md.Element element,
      TextStyle? preferredStyle, TextStyle? parentStyle) {
    final refs = element.textContent
        .split(',')
        .map((x) => byN[int.tryParse(x) ?? -1])
        .whereType<SourceRef>()
        .toList();
    if (refs.isEmpty) return const SizedBox.shrink();
    // Text.rich agar digabung ke paragraf dan ikut mengalir di baris yang sama.
    return Text.rich(TextSpan(children: [
      WidgetSpan(alignment: PlaceholderAlignment.middle, child: CiteChip(sources: refs)),
    ]));
  }
}

class UserBubble extends StatelessWidget {
  const UserBubble({super.key, required this.message, this.onEdit});
  final ChatMessage message;
  final VoidCallback? onEdit;

  void _onLongPress(BuildContext context) {
    HapticFeedback.lightImpact();
    if (onEdit == null) {
      Clipboard.setData(ClipboardData(text: message.content));
      showToast(context, 'Pesan disalin');
      return;
    }
    final c = AppColors.of(context);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(Icons.content_copy_rounded, color: c.text),
              title: Text('Salin teks', style: sansStyle(size: 15, color: c.text)),
              onTap: () {
                Navigator.pop(ctx);
                Clipboard.setData(ClipboardData(text: message.content));
                showToast(context, 'Pesan disalin');
              },
            ),
            ListTile(
              leading: Icon(Icons.edit_outlined, color: c.accent),
              title: Text('Edit & kirim ulang', style: sansStyle(size: 15, color: c.text)),
              onTap: () {
                Navigator.pop(ctx);
                onEdit!();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final att = message.attachments;
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.84),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (att.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 6,
                  runSpacing: 6,
                  children: [for (final a in att) AttachmentTile(attachment: a)],
                ),
              ),
            GestureDetector(
              onLongPress: () => _onLongPress(context),
              child: Container(
                margin: const EdgeInsets.only(top: 8, bottom: 14),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                decoration: BoxDecoration(
                  color: c.userBubble,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Text(message.content, style: sansStyle(color: c.text, size: 15.5)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

IconData attachmentIcon(AttachmentKind k) => switch (k) {
      AttachmentKind.image => Icons.image_outlined,
      AttachmentKind.video => Icons.movie_outlined,
      AttachmentKind.audio => Icons.graphic_eq_rounded,
      AttachmentKind.text => Icons.description_outlined,
      AttachmentKind.file => Icons.insert_drive_file_outlined,
    };

/// Lampiran di bubble user: gambar tampil sebagai thumbnail, file sebagai kartu kecil.
class AttachmentTile extends StatelessWidget {
  const AttachmentTile({super.key, required this.attachment});
  final Attachment attachment;

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final a = attachment;
    final path = a.imagePaths.isNotEmpty ? a.imagePaths.first : null;
    final exists = path != null && File(path).existsSync();

    if (exists && (a.kind == AttachmentKind.image || a.kind == AttachmentKind.video)) {
      return GestureDetector(
        onTap: () => _openViewer(context, a.imagePaths),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Image.file(File(path), width: 120, height: 120, fit: BoxFit.cover),
              if (a.kind == AttachmentKind.video)
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.5),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 22),
                ),
            ],
          ),
        ),
      );
    }

    return Container(
      constraints: const BoxConstraints(maxWidth: 230),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(attachmentIcon(a.kind), size: 22, color: c.accent),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(a.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: sansStyle(size: 13, weight: FontWeight.w500, color: c.text)),
                Text(
                  [if (a.note.isNotEmpty) a.note, if (a.size > 0) formatBytes(a.size)]
                      .join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: sansStyle(size: 11.5, color: c.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _openViewer(BuildContext context, List<String> paths) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black87,
      builder: (ctx) => GestureDetector(
        onTap: () => Navigator.pop(ctx),
        child: PageView(
          children: [
            for (final p in paths)
              InteractiveViewer(
                child: Center(child: Image.file(File(p), fit: BoxFit.contain)),
              ),
          ],
        ),
      ),
    );
  }
}

class AssistantView extends StatelessWidget {
  const AssistantView({super.key, required this.message, this.onRetry});
  final ChatMessage message;

  /// Diisi hanya untuk jawaban terakhir (tombol "buat ulang").
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final m = message;
    final waiting = m.streaming && m.content.isEmpty;

    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (m.tools.isNotEmpty) ToolGroup(tools: m.tools, active: m.streaming),
          if (m.reasoning.trim().isNotEmpty)
            ReasoningBlock(text: m.reasoning, active: waiting),
          if (m.content.isNotEmpty)
            SelectionArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: _buildContent(context, m),
              ),
            ),
          if (waiting)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: TypingDots(),
            ),
          if (m.error != null)
            Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: c.danger.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.danger.withValues(alpha: 0.3)),
              ),
              child: Text(m.error!, style: sansStyle(color: c.danger, size: 14)),
            ),
          if (!m.streaming && m.sources.isNotEmpty)
            SourcesList(sources: citedSources(m.content, m.sources)),
          if (!m.streaming && m.content.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                children: [
                  _CopyButton(text: stripCitations(m.content)),
                  if (onRetry != null)
                    _IconAction(
                      icon: Icons.refresh_rounded,
                      tooltip: 'Buat ulang jawaban',
                      onTap: onRetry!,
                    ),
                  if (m.completionTokens > 0 && m.generationMs >= 200) ...[
                    const Spacer(),
                    Text(
                      '${(m.completionTokens / (m.generationMs / 1000)).toStringAsFixed(1)} tok/s · ${fmtTokens(m.completionTokens)} token',
                      style: sansStyle(size: 11.5, color: c.textMuted),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Markdown biasa dirender MarkdownBody; tabel dirender sendiri agar mirip
  /// Claude (font serif, rata kiri-atas, lebar kolom wajar, geser horizontal).
  List<Widget> _buildContent(BuildContext context, ChatMessage m) {
    final out = <Widget>[];
    final byN = {for (final s in m.sources) s.n: s};
    final text = !m.streaming && citedSources(m.content, m.sources).isNotEmpty
        ? dropTrailingSources(m.content)
        : m.content;
    for (final seg in splitMarkdownTables(text)) {
      if (seg.isTable) {
        out.add(MdTable(header: seg.header, rows: seg.rows, sources: m.sources));
      } else if (seg.text.trim().isNotEmpty) {
        out.add(MarkdownBody(
          data: seg.text,
          selectable: false,
          styleSheet: _markdownStyle(context),
          inlineSyntaxes: [_CiteSyntax(byN)],
          builders: {'pre': _CodeBlockBuilder(context), 'cite': _CiteBuilder(byN)},
          onTapLink: (text, href, title) {
            if (href != null) openLink(href);
          },
        ));
      }
    }
    return out;
  }

  MarkdownStyleSheet _markdownStyle(BuildContext context) {
    final c = AppColors.of(context);
    final body = serifStyle(color: c.text);
    return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
      p: body,
      listBullet: body,
      a: body.copyWith(
        color: c.accent,
        fontWeight: FontWeight.w600,
        decoration: TextDecoration.none,
      ),
      strong: body.copyWith(fontWeight: FontWeight.w700),
      em: body.copyWith(fontStyle: FontStyle.italic),
      h1: serifStyle(size: 23, weight: FontWeight.w600, color: c.text, height: 1.3),
      h2: serifStyle(size: 20, weight: FontWeight.w600, color: c.text, height: 1.3),
      h3: serifStyle(size: 18, weight: FontWeight.w600, color: c.text, height: 1.35),
      h4: serifStyle(size: 16.5, weight: FontWeight.w700, color: c.text),
      blockSpacing: 12,
      // Kode inline: teks oranye-kemerahan di atas latar sedikit terang.
      code: monoStyle(color: c.inlineCode, size: 13.5)
          .copyWith(backgroundColor: c.inlineCodeBg),
      codeblockDecoration: BoxDecoration(
        color: c.codeBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      codeblockPadding: const EdgeInsets.all(14),
      blockquote: body.copyWith(color: c.textMuted),
      blockquoteDecoration: BoxDecoration(
        border: Border(left: BorderSide(color: c.accent, width: 3)),
      ),
      blockquotePadding: const EdgeInsets.only(left: 14, top: 2, bottom: 2),
      tableHead: sansStyle(size: 14, weight: FontWeight.w600, color: c.text),
      tableBody: sansStyle(size: 14, color: c.text),
      tableBorder: TableBorder.all(color: c.border, width: 1),
      tableCellsPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.border, width: 1)),
      ),
    );
  }
}

/// Blok kode (```): header bahasa + tombol salin satu ketuk, dengan kotak bergaris.
class _CodeBlockBuilder extends MarkdownElementBuilder {
  _CodeBlockBuilder(this.context);
  final BuildContext context;

  String _detectLanguage(md.Element element) {
    final children = element.children;
    if (children == null) return '';
    for (final child in children) {
      if (child is md.Element && child.tag == 'code') {
        final cls = child.attributes['class'] ?? '';
        for (final part in cls.split(RegExp(r'\s+'))) {
          if (part.startsWith('language-') && part.length > 9) {
            return part.substring(9);
          }
        }
      }
    }
    return '';
  }

  @override
  Widget? visitElementAfter(md.Element element, TextStyle? preferredStyle) {
    final c = AppColors.of(context);
    var text = element.textContent;
    if (text.endsWith('\n')) text = text.substring(0, text.length - 1);
    final lang = _detectLanguage(element);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: c.codeBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectionContainer.disabled(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
              child: Row(
                children: [
                  Text(
                    lang.isEmpty ? 'kode' : lang,
                    style: monoStyle(size: 11.5, color: c.textMuted),
                  ),
                  const Spacer(),
                  _CodeCopyButton(text: text),
                ],
              ),
            ),
          ),
          Divider(height: 1, color: c.border),
          Padding(
            padding: const EdgeInsets.all(14),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Text(
                text,
                style: monoStyle(color: c.text, size: 13.5)
                    .copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CodeCopyButton extends StatefulWidget {
  const _CodeCopyButton({required this.text});
  final String text;

  @override
  State<_CodeCopyButton> createState() => _CodeCopyButtonState();
}

class _CodeCopyButtonState extends State<_CodeCopyButton> {
  bool _done = false;

  Future<void> _copy() async {
    HapticFeedback.lightImpact();
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    setState(() => _done = true);
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (mounted) setState(() => _done = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final color = _done ? const Color(0xFF4CAF50) : c.textMuted;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: _copy,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(_done ? Icons.check_rounded : Icons.content_copy_rounded,
                size: 14, color: color),
            const SizedBox(width: 4),
            Text(
              _done ? 'Tersalin' : 'Salin',
              style: sansStyle(size: 11.5, weight: FontWeight.w500, color: color),
            ),
          ],
        ),
      ),
    );
  }
}

/// Kartu status tool (mencari / membaca) yang bisa dibuka untuk melihat hasil.
class ToolCard extends StatefulWidget {
  const ToolCard({super.key, required this.event});
  final ToolEvent event;

  @override
  State<ToolCard> createState() => _ToolCardState();
}

class _ToolCardState extends State<ToolCard> {
  bool _open = false;
  bool _showOutput = false;

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final e = widget.event;
    final isSearch = e.kind == ToolKind.search;
    final verb = isSearch
        ? (e.status == ToolStatus.running ? 'Mencari' : 'Dicari')
        : (e.status == ToolStatus.running ? 'Membaca' : 'Dibaca');
    final label = isSearch ? e.label : _domainOf(e.label);
    final canOpen = e.results.isNotEmpty || (e.note?.isNotEmpty ?? false);

    Widget status;
    switch (e.status) {
      case ToolStatus.running:
        status = SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
        );
        break;
      case ToolStatus.done:
        status = Icon(Icons.check_rounded, size: 16, color: c.textMuted);
        break;
      case ToolStatus.error:
        status = Icon(Icons.error_outline_rounded, size: 16, color: c.danger);
        break;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: canOpen ? () => setState(() => _open = !_open) : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Icon(isSearch ? Icons.travel_explore_rounded : Icons.article_outlined,
                      size: 17, color: c.accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text.rich(
                      TextSpan(children: [
                        TextSpan(
                          text: '$verb  ',
                          style: sansStyle(size: 13.5, color: c.textMuted),
                        ),
                        TextSpan(
                          text: label,
                          style: sansStyle(size: 13.5, weight: FontWeight.w500, color: c.text),
                        ),
                      ]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (!_open && e.status != ToolStatus.running && (e.note ?? '').isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          e.note!.split('\n').first,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: sansStyle(
                              size: 11.5,
                              color: e.status == ToolStatus.error ? c.danger : c.textMuted),
                        ),
                      ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  status,
                  if (canOpen)
                    Icon(_open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                        size: 18, color: c.textMuted),
                ],
              ),
            ),
          ),
          if (_open) ...[
            Divider(height: 1, color: c.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (e.note != null && e.note!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(e.note!,
                          style: sansStyle(
                              size: 12.5,
                              color: e.status == ToolStatus.error ? c.danger : c.textMuted)),
                    ),
                  if (e.output.isNotEmpty)
                    InkWell(
                      onTap: () => setState(() => _showOutput = !_showOutput),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          _showOutput
                              ? 'Sembunyikan teks untuk model'
                              : 'Lihat teks yang dikirim ke model (≈${fmtTokens(estimateTokens(e.output))} token)',
                          style: sansStyle(size: 12.5, weight: FontWeight.w500, color: c.accent),
                        ),
                      ),
                    ),
                  if (_showOutput && e.output.isNotEmpty)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: c.codeBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: c.border),
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 320),
                        child: SingleChildScrollView(
                          child: SelectableText(e.output,
                              style: monoStyle(size: 11.5, color: c.textMuted)),
                        ),
                      ),
                    ),
                  for (final r in e.results)
                    InkWell(
                      onTap: () => openLink(r.url),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 26,
                              child: Text('${r.n}',
                                  style: sansStyle(
                                      size: 12.5, weight: FontWeight.w600, color: c.accent)),
                            ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(r.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: sansStyle(size: 13.5, color: c.text)),
                                  Text(r.domain,
                                      style: sansStyle(size: 12, color: c.textMuted)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class ReasoningBlock extends StatefulWidget {
  const ReasoningBlock({super.key, required this.text, required this.active});
  final String text;
  final bool active;

  @override
  State<ReasoningBlock> createState() => _ReasoningBlockState();
}

class _ReasoningBlockState extends State<ReasoningBlock> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.psychology_outlined, size: 17, color: c.textMuted),
                  const SizedBox(width: 6),
                  Text(
                      '${widget.active ? 'Sedang berpikir…' : 'Proses berpikir'}'
                      ' · ≈${fmtTokens(estimateTokens(widget.text))} token',
                      style: sansStyle(size: 13.5, color: c.textMuted)),
                  Icon(_open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                      size: 18, color: c.textMuted),
                ],
              ),
            ),
          ),
          if (_open)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 4),
              padding: const EdgeInsets.only(left: 12),
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: c.border, width: 2)),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: SingleChildScrollView(
                  reverse: widget.active,
                  child: Text(widget.text,
                      style: sansStyle(size: 13.5, color: c.textMuted, height: 1.5)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Daftar "Sumber" di bawah jawaban: hanya sumber yang dirujuk, sebagai link.
class SourcesList extends StatelessWidget {
  const SourcesList({super.key, required this.sources});
  final List<SourceRef> sources;

  @override
  Widget build(BuildContext context) {
    if (sources.isEmpty) return const SizedBox.shrink();
    final c = AppColors.of(context);
    final body = serifStyle(color: c.text);
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Sumber:', style: body),
          const SizedBox(height: 6),
          for (final s in sources.take(10))
            Padding(
              padding: const EdgeInsets.only(bottom: 6, left: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('•  ', style: body),
                  Expanded(
                    child: GestureDetector(
                      onTap: () => openLink(s.url),
                      child: Text(
                        _sourceLabel(s),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: body.copyWith(
                          color: c.accent,
                          decoration: TextDecoration.underline,
                          decorationColor: c.accent.withValues(alpha: 0.6),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static String _sourceLabel(SourceRef s) {
    final site = siteName(s);
    final t = s.title.trim();
    if (t.isEmpty || t == s.url) return site;
    // Buang nama situs di ujung judul lalu tulis "Situs - Judul" seperti Claude.
    final bits = t.split(RegExp(r'\s[-|–—·]\s'));
    final core = (bits.length > 1 && bits.last.trim() == site)
        ? bits.sublist(0, bits.length - 1).join(' - ').trim()
        : t;
    if (core.isEmpty || core.toLowerCase() == site.toLowerCase()) return site;
    return '$site - $core';
  }
}

class TypingDots extends StatefulWidget {
  const TypingDots({super.key});

  @override
  State<TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<TypingDots> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))
        ..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (i) {
            final t = (_ctrl.value - i * 0.18) % 1.0;
            final o = t < 0.5 ? 0.3 + t * 1.4 : 1.0 - (t - 0.5) * 1.4;
            return Container(
              margin: const EdgeInsets.only(right: 5),
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: c.accent.withValues(alpha: o.clamp(0.25, 1.0).toDouble()),
                shape: BoxShape.circle,
              ),
            );
          }),
        );
      },
    );
  }
}

/// Penanda di daftar pesan: pesan di atasnya sudah diringkas.
class SummaryDivider extends StatefulWidget {
  const SummaryDivider({super.key, required this.summary, required this.fromTokens});
  final String summary;
  final int fromTokens;

  @override
  State<SummaryDivider> createState() => _SummaryDividerState();
}

class _SummaryDividerState extends State<SummaryDivider> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  Expanded(child: Divider(color: c.border)),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.compress_rounded, size: 15, color: c.textMuted),
                        const SizedBox(width: 6),
                        Text(
                          widget.fromTokens > 0
                              ? 'Diringkas dari ≈ ${fmtTokens(widget.fromTokens)} token'
                              : 'Percakapan di atas diringkas',
                          style: sansStyle(size: 12.5, color: c.textMuted),
                        ),
                        Icon(_open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                            size: 16, color: c.textMuted),
                      ],
                    ),
                  ),
                  Expanded(child: Divider(color: c.border)),
                ],
              ),
            ),
          ),
          if (_open)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.border),
              ),
              child: MarkdownBody(
                data: widget.summary,
                styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
                  p: sansStyle(size: 14, color: c.text),
                  listBullet: sansStyle(size: 14, color: c.text),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Toast kecil ala Claude: pil gelap di atas kolom input, hilang sendiri.
// ---------------------------------------------------------------------------

OverlayEntry? _toastEntry;

void showToast(BuildContext context, String message, {Duration? duration}) {
  final overlay = Overlay.maybeOf(context);
  if (overlay == null) return;
  _toastEntry?.remove();
  _toastEntry = null;

  final dark = Theme.of(context).brightness == Brightness.dark;
  final bg = dark ? const Color(0xFF262626) : const Color(0xFF3A3935);
  final fg = dark ? const Color(0xFFE5E4E1) : const Color(0xFFF5F4ED);
  final bottom = MediaQuery.of(context).viewInsets.bottom + 140;

  final entry = OverlayEntry(
    builder: (_) => Positioned(
      left: 24,
      right: 24,
      bottom: bottom,
      child: IgnorePointer(
        child: Center(
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: const Duration(milliseconds: 160),
            builder: (context, v, child) => Opacity(opacity: v, child: child),
            child: Material(
              color: bg,
              borderRadius: BorderRadius.circular(20),
              elevation: 2,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                child: Text(
                  message,
                  textAlign: TextAlign.center,
                  style: sansStyle(size: 14, color: fg),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  overlay.insert(entry);
  _toastEntry = entry;
  final d = duration ??
      Duration(milliseconds: message.length > 40 ? 3000 : 1400);
  Future.delayed(d, () {
    if (identical(_toastEntry, entry)) {
      entry.remove();
      _toastEntry = null;
    }
  });
}

/// Tombol salin: ikon berubah jadi centang hijau sebentar setelah ditekan.
class _CopyButton extends StatefulWidget {
  const _CopyButton({required this.text});
  final String text;

  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  bool _done = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    setState(() => _done = true); // centang hijau; notifikasi dari sistem Android
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (mounted) setState(() => _done = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return Tooltip(
      message: 'Salin',
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: _copy,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(
            _done ? Icons.check_rounded : Icons.content_copy_rounded,
            size: 18,
            color: _done ? const Color(0xFF4CAF50) : c.textMuted,
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Tabel
// ---------------------------------------------------------------------------

class MdSegment {
  MdSegment.text(this.text)
      : isTable = false,
        header = const [],
        rows = const [];
  MdSegment.table(this.header, this.rows)
      : isTable = true,
        text = '';

  final bool isTable;
  final String text;
  final List<String> header;
  final List<List<String>> rows;
}

final RegExp _tableSepRe =
    RegExp(r'^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$');

List<String> _tableCells(String line) {
  var t = line.trim();
  if (t.startsWith('|')) t = t.substring(1);
  if (t.endsWith('|') && !t.endsWith(r'\|')) t = t.substring(0, t.length - 1);
  return t
      .split(RegExp(r'(?<!\\)\|'))
      .map((c) => c.trim().replaceAll(r'\|', '|'))
      .toList();
}

/// Memisahkan tabel Markdown (GFM) dari teks biasa, dengan mengabaikan blok kode.
List<MdSegment> splitMarkdownTables(String md) {
  final lines = md.split('\n');
  final segs = <MdSegment>[];
  final buf = <String>[];
  var inFence = false;

  void flush() {
    if (buf.isNotEmpty) {
      segs.add(MdSegment.text(buf.join('\n')));
      buf.clear();
    }
  }

  var i = 0;
  while (i < lines.length) {
    final l = lines[i];
    if (l.trimLeft().startsWith('```')) {
      inFence = !inFence;
      buf.add(l);
      i++;
      continue;
    }
    if (!inFence &&
        l.contains('|') &&
        i + 1 < lines.length &&
        _tableSepRe.hasMatch(lines[i + 1])) {
      flush();
      final header = _tableCells(l);
      final rows = <List<String>>[];
      i += 2;
      while (i < lines.length && lines[i].contains('|') && lines[i].trim().isNotEmpty) {
        rows.add(_tableCells(lines[i]));
        i++;
      }
      segs.add(MdSegment.table(header, rows));
      continue;
    }
    buf.add(l);
    i++;
  }
  flush();
  return segs;
}

class MdTable extends StatelessWidget {
  const MdTable({super.key, required this.header, required this.rows, required this.sources});

  final List<String> header;
  final List<List<String>> rows;
  final List<SourceRef> sources;

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    var cols = header.length;
    for (final r in rows) {
      if (r.length > cols) cols = r.length;
    }
    final maxCol = MediaQuery.of(context).size.width * 0.62;

    Widget cell(String text, {bool head = false}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Text.rich(
            TextSpan(
              children: _inlineSpans(text, c, sources, head: head),
            ),
            style: serifStyle(
              size: 15.5,
              height: 1.45,
              weight: head ? FontWeight.w700 : FontWeight.w400,
              color: c.text,
            ),
          ),
        );

    List<Widget> pad(List<Widget> w) =>
        [...w, for (var k = w.length; k < cols; k++) const SizedBox.shrink()];

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          border: TableBorder.all(color: c.border, width: 1),
          defaultVerticalAlignment: TableCellVerticalAlignment.top,
          columnWidths: {
            for (var k = 0; k < cols; k++)
              k: MinColumnWidth(const IntrinsicColumnWidth(), FixedColumnWidth(maxCol)),
          },
          children: [
            TableRow(children: pad([for (final h in header) cell(h, head: true)])),
            for (final r in rows)
              TableRow(children: pad([for (final v in r.take(cols)) cell(v)])),
          ],
        ),
      ),
    );
  }
}

final RegExp _inlineRe = RegExp(
    r'\*\*(.+?)\*\*|__(.+?)__|`([^`]+)`|\[(\d{1,2})\](?![(\[])|\[([^\]]+)\]\(([^)\s]+)\)|\*(.+?)\*|<br\s*/?>');

/// Markdown inline sederhana untuk sel tabel: tebal, miring, kode, link, sitasi.
List<InlineSpan> _inlineSpans(String text, AppColors c, List<SourceRef> sources,
    {bool head = false}) {
  final spans = <InlineSpan>[];
  var last = 0;
  final urlOf = {for (final s in sources) s.n: s.url};
  final byN = {for (final s in sources) s.n: s};

  InlineSpan tappable(String label, String url) => WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: GestureDetector(
          onTap: () => openLink(url),
          child: Text(label,
              style: serifStyle(
                  size: 15.5, height: 1.45, weight: FontWeight.w600, color: c.accent)),
        ),
      );

  for (final m in _inlineRe.allMatches(text)) {
    if (m.start > last) spans.add(TextSpan(text: text.substring(last, m.start)));
    final g = m.group(0)!;
    if (m.group(1) != null || m.group(2) != null) {
      spans.add(TextSpan(
          text: m.group(1) ?? m.group(2),
          style: const TextStyle(fontWeight: FontWeight.w700)));
    } else if (m.group(3) != null) {
      spans.add(TextSpan(
          text: m.group(3),
          style: monoStyle(size: 13.5, color: c.inlineCode)
              .copyWith(backgroundColor: c.inlineCodeBg)));
    } else if (m.group(4) != null) {
      final n = int.parse(m.group(4)!);
      final url = urlOf[n];
      final ref = byN[n];
      spans.add(url == null || ref == null
          ? TextSpan(text: g)
          : WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: CiteChip(sources: [ref])));
    } else if (m.group(5) != null) {
      spans.add(tappable(m.group(5)!, m.group(6)!));
    } else if (m.group(7) != null) {
      spans.add(TextSpan(
          text: m.group(7), style: const TextStyle(fontStyle: FontStyle.italic)));
    } else {
      spans.add(const TextSpan(text: '\n'));
    }
    last = m.end;
  }
  if (last < text.length) spans.add(TextSpan(text: text.substring(last)));
  return spans;
}

class _IconAction extends StatelessWidget {
  const _IconAction({required this.icon, required this.tooltip, required this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(icon, size: 19, color: c.textMuted),
        ),
      ),
    );
  }
}

/// Semua aktivitas tool dalam satu baris ringkas (seperti "Searched the web"
/// di Claude). Diketuk untuk membuka rincian tiap pencarian.
class ToolGroup extends StatefulWidget {
  const ToolGroup({super.key, required this.tools, required this.active});
  final List<ToolEvent> tools;
  final bool active;

  @override
  State<ToolGroup> createState() => _ToolGroupState();
}

class _ToolGroupState extends State<ToolGroup> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final tools = widget.tools;
    final searches = tools.where((t) => t.kind == ToolKind.search).length;
    final reads = tools.where((t) => t.kind == ToolKind.fetch).length;
    final sources = <String>{
      for (final t in tools)
        for (final r in t.results) r.url,
    }.length;

    ToolEvent? running;
    for (final t in tools.reversed) {
      if (t.status == ToolStatus.running) {
        running = t;
        break;
      }
    }

    String label;
    if (widget.active && running != null) {
      label = running.kind == ToolKind.search
          ? 'Mencari "${running.label}"'
          : 'Membaca ${_domainOf(running.label)}';
    } else {
      final parts = <String>[
        if (searches > 0) '$searches pencarian',
        if (reads > 0) '$reads halaman dibaca',
        if (sources > 0) '$sources sumber',
      ];
      label = parts.isEmpty ? 'Menggunakan web' : parts.join(' · ');
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  if (widget.active && running != null)
                    SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
                    )
                  else
                    Icon(Icons.travel_explore_rounded, size: 17, color: c.textMuted),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: sansStyle(size: 14, color: c.textMuted),
                    ),
                  ),
                  Icon(_open ? Icons.expand_less_rounded : Icons.chevron_right_rounded,
                      size: 18, color: c.textMuted),
                ],
              ),
            ),
          ),
          if (_open)
            Container(
              margin: const EdgeInsets.only(left: 7, top: 4),
              padding: const EdgeInsets.only(left: 14),
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: c.border, width: 1.5)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [for (final t in tools) ToolCard(event: t)],
              ),
            ),
        ],
      ),
    );
  }
}
