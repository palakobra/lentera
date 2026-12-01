import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'services/attachments.dart';

/// Menyimpan tiap percakapan sebagai file JSON terpisah di `<docs>/conversations/`
/// agar penulisan inkremental cepat dan satu file rusak tidak menghapus semua riwayat.
class ConversationStore {
  ConversationStore({this.baseDir, this.enableLegacyMigration = true});

  static const _legacyKey = 'conversations_v1';

  final Directory? baseDir;
  final bool enableLegacyMigration;

  Future<Directory> _convDir() async {
    final root = baseDir ?? await getApplicationDocumentsDirectory();
    final dir = Directory('${root.path}/conversations');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  String _safeId(String id) {
    final cleaned = id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return cleaned.isEmpty ? 'conv' : cleaned;
  }

  Future<File> _fileFor(String id) async {
    final dir = await _convDir();
    return File('${dir.path}/${_safeId(id)}.json');
  }

  Future<List<Conversation>> loadAll() async {
    final dir = await _convDir();
    var jsonFiles = <File>[];
    await for (final ent in dir.list(followLinks: false)) {
      if (ent is File && ent.path.endsWith('.json') && !ent.path.endsWith('.tmp')) {
        jsonFiles.add(ent);
      }
    }

    if (jsonFiles.isEmpty && enableLegacyMigration) {
      await _migrateLegacy();
      jsonFiles = [];
      await for (final ent in dir.list(followLinks: false)) {
        if (ent is File && ent.path.endsWith('.json') && !ent.path.endsWith('.tmp')) {
          jsonFiles.add(ent);
        }
      }
    }

    final convs = <Conversation>[];
    for (final f in jsonFiles) {
      try {
        final raw = await f.readAsString();
        if (raw.trim().isEmpty) continue;
        final j = jsonDecode(raw);
        if (j is! Map) continue;
        final c = Conversation.fromJson(Map<String, dynamic>.from(j));
        if (c.messages.isNotEmpty) convs.add(c);
      } catch (_) {
        // Lewati file yang rusak agar percakapan lain tetap bisa dibuka.
      }
    }
    convs.sort((a, b) => b.updated.compareTo(a.updated));
    return convs;
  }

  Future<void> _migrateLegacy() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_legacyKey);
      if (raw == null || raw.isEmpty) return;
      final list = jsonDecode(raw);
      if (list is! List) return;
      final legacy = list
          .whereType<Map>()
          .map((e) => Conversation.fromJson(Map<String, dynamic>.from(e)))
          .where((c) => c.messages.isNotEmpty)
          .toList();
      for (final c in legacy) {
        await saveOne(c);
      }
      await p.remove(_legacyKey);
    } catch (_) {
      // Biarkan data lama tetap aman bila migrasi gagal sebagian.
    }
  }

  Future<void> saveOne(Conversation conv) async {
    if (conv.messages.isEmpty) return;
    final target = await _fileFor(conv.id);
    final tmp = File('${target.path}.tmp');
    final data = jsonEncode(conv.toJson());
    await tmp.writeAsString(data, flush: true);
    try {
      await tmp.rename(target.path);
    } catch (_) {
      try {
        if (await target.exists()) await target.delete();
        await tmp.rename(target.path);
      } catch (_) {
        await target.writeAsString(data, flush: true);
        if (await tmp.exists()) {
          try {
            await tmp.delete();
          } catch (_) {}
        }
      }
    }
  }

  Future<void> deleteOne(String id) async {
    final target = await _fileFor(id);
    final tmp = File('${target.path}.tmp');
    for (final f in [target, tmp]) {
      try {
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }

  Future<void> saveAll(List<Conversation> convs) async {
    final nonEmpty = convs.where((c) => c.messages.isNotEmpty).toList();
    final keep = nonEmpty.take(100).toList();
    for (final c in keep) {
      await saveOne(c);
    }
    for (final old in nonEmpty.skip(100)) {
      await deleteOne(old.id);
    }
  }

  Future<void> pruneExcess(List<Conversation> convs, {int maxCount = 100}) async {
    if (convs.length <= maxCount) return;
    final excess = convs.sublist(maxCount);
    convs.removeRange(maxCount, convs.length);
    for (final c in excess) {
      await deleteOne(c.id);
    }
  }

  String _normPath(String p) {
    final s = File(p).absolute.path.replaceAll('\\', '/');
    return Platform.isWindows ? s.toLowerCase() : s;
  }

  /// Menghapus file lampiran di folder attachments yang tidak lagi dipakai oleh
  /// percakapan mana pun maupun lampiran yang sedang disiapkan.
  Future<void> cleanupOrphanAttachments(
    Iterable<Conversation> convs, {
    Iterable<String> keepPaths = const [],
    Directory? attachmentsDir,
  }) async {
    final used = <String>{
      for (final p in keepPaths)
        if (p.trim().isNotEmpty) _normPath(p),
      for (final c in convs)
        for (final p in c.referencedAttachmentPaths())
          if (p.trim().isNotEmpty) _normPath(p),
    };

    final dir = attachmentsDir ?? await AttachmentService.attachmentsDir();
    if (!await dir.exists()) return;
    await for (final ent in dir.list(followLinks: false)) {
      if (ent is! File) continue;
      if (!used.contains(_normPath(ent.path))) {
        try {
          await ent.delete();
        } catch (_) {}
      }
    }
  }
}
