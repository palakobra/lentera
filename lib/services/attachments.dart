import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../models.dart';
import '../settings.dart';

/// File yang baru dipilih user, belum diproses.
class PickedItem {
  PickedItem({required this.name, required this.path, required this.size});
  final String name;
  final String path;
  final int size;

  String get ext {
    final i = name.lastIndexOf('.');
    return i < 0 ? '' : name.substring(i + 1).toLowerCase();
  }
}

/// Memilih & mengolah lampiran:
///  * gambar  → dikecilkan (maks 1024 px) di HP, dikirim ke model vision
///  * teks/kode/CSV → dibaca langsung di HP
///  * PDF, Word, Excel, PowerPoint, video, audio, dll → dikirim ke Lentera Server
///    di PC untuk diubah jadi teks / frame gambar / transkrip
class AttachmentService {
  AttachmentService(this.settings);

  final AppSettings settings;

  static const maxUploadBytes = 500 * 1024 * 1024;

  /// Video sampai ukuran ini disimpan utuh agar bisa dikirim langsung ke model.
  static const maxNativeVideoBytes = 30 * 1024 * 1024;

  static const imageExt = {'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'};
  static const videoExt = {'mp4', 'mov', 'mkv', 'avi', 'webm', '3gp', 'm4v'};
  static const audioExt = {'mp3', 'm4a', 'wav', 'ogg', 'aac', 'flac', 'opus', 'amr'};
  static const textExt = {
    'txt', 'md', 'markdown', 'csv', 'tsv', 'json', 'xml', 'yaml', 'yml', 'log',
    'ini', 'toml', 'html', 'htm', 'css', 'js', 'ts', 'jsx', 'tsx', 'dart', 'py',
    'java', 'kt', 'swift', 'c', 'h', 'cpp', 'hpp', 'cs', 'go', 'rs', 'php', 'rb',
    'sql', 'sh', 'bat', 'ps1', 'gradle', 'properties', 'env', 'srt', 'vtt',
  };

  static AttachmentKind kindOf(String ext) {
    if (imageExt.contains(ext)) return AttachmentKind.image;
    if (videoExt.contains(ext)) return AttachmentKind.video;
    if (audioExt.contains(ext)) return AttachmentKind.audio;
    if (textExt.contains(ext)) return AttachmentKind.text;
    return AttachmentKind.file;
  }

  // ---------------------------------------------------------------------------
  // Memilih
  // ---------------------------------------------------------------------------

  final _imagePicker = ImagePicker();

  Future<List<PickedItem>> fromCamera() async {
    final x = await _imagePicker.pickImage(
        source: ImageSource.camera, maxWidth: 1600, maxHeight: 1600, imageQuality: 90);
    if (x == null) return [];
    return [PickedItem(name: x.name, path: x.path, size: await File(x.path).length())];
  }

  Future<List<PickedItem>> fromGallery() async {
    final xs = await _imagePicker.pickMultipleMedia(
        maxWidth: 1600, maxHeight: 1600, imageQuality: 90);
    return [
      for (final x in xs)
        PickedItem(name: x.name, path: x.path, size: await File(x.path).length()),
    ];
  }

  Future<List<PickedItem>> fromFiles() async {
    final r = await FilePicker.platform.pickFiles(allowMultiple: true, withData: false);
    if (r == null) return [];
    return [
      for (final f in r.files)
        if (f.path != null) PickedItem(name: f.name, path: f.path!, size: f.size),
    ];
  }

  // ---------------------------------------------------------------------------
  // Mengolah
  // ---------------------------------------------------------------------------

  Future<Attachment> process(PickedItem p) async {
    if (p.size > maxUploadBytes) {
      throw Exception('File terlalu besar (maks 500 MB)');
    }
    final kind = kindOf(p.ext);
    switch (kind) {
      case AttachmentKind.image:
        final path = await _saveImage(await File(p.path).readAsBytes());
        return Attachment(name: p.name, kind: kind, size: p.size, imagePaths: [path]);
      case AttachmentKind.text:
        final bytes = await File(p.path).readAsBytes();
        final text = utf8.decode(bytes, allowMalformed: true);
        return Attachment(
          name: p.name,
          kind: kind,
          size: p.size,
          text: text,
          note: '${text.split('\n').length} baris',
        );
      default:
        final a = await _extractOnPc(p, kind);
        if (kind == AttachmentKind.video && p.size <= maxNativeVideoBytes) {
          final dir = await _dir();
          final copy = await File(p.path).copy(
              '${dir.path}/${DateTime.now().microsecondsSinceEpoch}.${p.ext.isEmpty ? 'mp4' : p.ext}');
          a.videoPath = copy.path;
        }
        return a;
    }
  }

  Future<Attachment> _extractOnPc(PickedItem p, AttachmentKind kind) async {
    final base = settings.helperBase;
    if (base.isEmpty) {
      throw Exception('Alamat PC belum diatur (Pengaturan → Server PC).');
    }
    final file = File(p.path);
    final len = await file.length();
    final req = http.StreamedRequest(
      'POST',
      Uri.parse('$base/extract').replace(queryParameters: {'name': p.name}),
    )
      ..contentLength = len
      ..headers['Content-Type'] = 'application/octet-stream';
    file.openRead().listen(req.sink.add,
        onDone: req.sink.close, onError: req.sink.addError, cancelOnError: true);

    final client = http.Client();
    try {
      final resp = await client.send(req).timeout(const Duration(minutes: 10));
      final body = await resp.stream.bytesToString();
      if (resp.statusCode != 200) {
        throw Exception(resp.statusCode == 404
            ? 'Lentera Server di PC belum mendukung file (jalankan ulang setup-lentera-search.bat)'
            : 'Lentera Server HTTP ${resp.statusCode}');
      }
      final j = jsonDecode(body);
      if (j is! Map) throw Exception('Balasan server tidak dikenali');
      if (j['error'] != null) throw Exception(j['error'].toString());

      final frames = <String>[];
      for (final f in (j['frames'] as List? ?? [])) {
        frames.add(await _saveImage(base64Decode(f.toString()), resize: false));
      }
      final text = j['text']?.toString() ?? '';
      if (text.trim().isEmpty && frames.isEmpty) {
        throw Exception('Tidak ada teks yang bisa dibaca dari file ini '
            '(mungkin PDF hasil scan atau format tidak didukung)');
      }
      return Attachment(
        name: p.name,
        kind: kind,
        size: p.size,
        text: text,
        imagePaths: frames,
        note: j['note']?.toString() ?? '',
      );
    } on SocketException {
      throw Exception('Tidak bisa terhubung ke Lentera Server di $base');
    } on http.ClientException {
      throw Exception('Tidak bisa terhubung ke Lentera Server di $base');
    } finally {
      client.close();
    }
  }

  static Future<Directory> attachmentsDir() async {
    final d = Directory('${(await getApplicationDocumentsDirectory()).path}/attachments');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<Directory> _dir() => attachmentsDir();

  /// Menghapus daftar file lokal jika masih ada (kegagalan per file diabaikan).
  static Future<void> deleteFiles(Iterable<String> paths) async {
    for (final p in paths) {
      if (p.trim().isEmpty) continue;
      try {
        final f = File(p);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }

  /// Menyimpan gambar sebagai JPEG (dikecilkan maks 1024 px) dan mengembalikan path-nya.
  static Future<String> _saveImage(Uint8List bytes, {bool resize = true}) async {
    final out = resize ? await compute(_resizeJpeg, bytes) : bytes;
    final dir = await _dir();
    final f = File('${dir.path}/${DateTime.now().microsecondsSinceEpoch}.jpg');
    await f.writeAsBytes(out);
    return f.path;
  }

  static Future<String> videoDataUrl(String path) async {
    final ext = path.split('.').last.toLowerCase();
    const mimes = {
      'mp4': 'video/mp4', 'm4v': 'video/mp4', 'mov': 'video/quicktime',
      'webm': 'video/webm', 'mkv': 'video/x-matroska', '3gp': 'video/3gpp',
      'avi': 'video/x-msvideo',
    };
    return 'data:${mimes[ext] ?? 'video/mp4'};base64,${base64Encode(await File(path).readAsBytes())}';
  }

  static Future<String> toDataUrl(String path) async =>
      'data:image/jpeg;base64,${base64Encode(await File(path).readAsBytes())}';
}

Uint8List _resizeJpeg(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) throw Exception('Format gambar tidak didukung');
  var im = img.bakeOrientation(decoded);
  const maxSide = 1024;
  if (im.width > maxSide || im.height > maxSide) {
    im = im.width >= im.height
        ? img.copyResize(im, width: maxSide)
        : img.copyResize(im, height: maxSide);
  }
  return Uint8List.fromList(img.encodeJpg(im, quality: 85));
}

String formatBytes(int b) {
  if (b < 1024) return '$b B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
  return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
}
