import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AppSettings extends ChangeNotifier {
  // Alamat PC: cukup satu IP. LM Studio (:1234), pencarian dan Lentera Server (:8888)
  // semuanya dihitung dari alamat ini. (Nama field lama 'serverUrl' dipertahankan
  // agar pengaturan yang sudah tersimpan tetap terbaca.)
  String serverUrl = '192.168.1.2';
  String model = '';
  String apiKey = '';

  // Pencarian
  String searchBackend = 'duckduckgo'; // duckduckgo | searxng | brave | tavily
  String braveKey = '';
  String tavilyKey = '';
  bool webEnabled = true;
  bool useJina = true;
  bool autoFetchUrls = true;
  bool autoResearch = true;
  int pagesToRead = 3;
  int maxFetchChars = 9000;

  // Model
  int maxSteps = 6;
  double temperature = 0.6;
  String customInstructions = '';
  String thinking = 'short'; // off | short | full
  bool toolCompat = false; // kirim hasil tool sebagai pesan biasa
  bool nativeVideo = true; // kirim video utuh ke model (fallback ke frame)

  ThemeMode themeMode = ThemeMode.system;

  static const int lmPort = 1234; // LM Studio
  static const int pcServerPort = 8888; // Lentera Server (pencarian + baca halaman + file)

  /// Isi kolom "Alamat PC" tanpa skema (http://) dan tanpa path.
  /// Alamat lama seperti "http://192.168.1.14:1234/v1" tetap dikenali.
  String get _hostPort {
    var u = serverUrl.trim();
    u = u.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
    final slash = u.indexOf('/');
    if (slash >= 0) u = u.substring(0, slash);
    return u;
  }

  /// IP / nama host PC saja, mis. 192.168.1.14
  String get pcHost {
    final hp = _hostPort;
    final colon = hp.indexOf(':');
    return colon >= 0 ? hp.substring(0, colon) : hp;
  }

  /// Alamat API LM Studio, mis. http://192.168.1.14:1234/v1.
  /// Port bawaan 1234; kalau Anda mengetik port sendiri (192.168.1.14:5000), itu yang dipakai.
  String get apiBase {
    final host = pcHost;
    if (host.isEmpty) return '';
    final hp = _hostPort;
    final colon = hp.indexOf(':');
    final port = colon >= 0 && colon + 1 < hp.length ? hp.substring(colon + 1) : '$lmPort';
    final scheme = serverUrl.trim().toLowerCase().startsWith('https://') ? 'https' : 'http';
    return '$scheme://$host:$port/v1';
  }

  /// Alamat Lentera Server di PC (pencarian + baca halaman + ekstraksi file).
  String get helperBase {
    final host = pcHost;
    return host.isEmpty ? '' : 'http://$host:$pcServerPort';
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    serverUrl = p.getString('serverUrl') ?? serverUrl;
    model = p.getString('model') ?? model;
    apiKey = p.getString('apiKey') ?? apiKey;
    searchBackend = p.getString('searchBackend') ?? searchBackend;
    braveKey = p.getString('braveKey') ?? braveKey;
    tavilyKey = p.getString('tavilyKey') ?? tavilyKey;
    webEnabled = p.getBool('webEnabled') ?? webEnabled;
    useJina = p.getBool('useJina') ?? useJina;
    autoFetchUrls = p.getBool('autoFetchUrls') ?? autoFetchUrls;
    autoResearch = p.getBool('autoResearch') ?? autoResearch;
    pagesToRead = p.getInt('pagesToRead') ?? pagesToRead;
    maxFetchChars = p.getInt('maxFetchChars') ?? maxFetchChars;
    maxSteps = p.getInt('maxSteps') ?? maxSteps;
    temperature = p.getDouble('temperature') ?? temperature;
    customInstructions = p.getString('customInstructions') ?? customInstructions;
    thinking = p.getString('thinking') ?? thinking;
    toolCompat = p.getBool('toolCompat') ?? toolCompat;
    nativeVideo = p.getBool('nativeVideo') ?? nativeVideo;
    final tm = p.getInt('themeMode') ?? 0;
    themeMode = (tm >= 0 && tm < ThemeMode.values.length)
        ? ThemeMode.values[tm]
        : ThemeMode.system;
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('serverUrl', serverUrl);
    await p.setString('model', model);
    await p.setString('apiKey', apiKey);
    await p.setString('searchBackend', searchBackend);
    await p.setString('braveKey', braveKey);
    await p.setString('tavilyKey', tavilyKey);
    await p.setBool('webEnabled', webEnabled);
    await p.setBool('useJina', useJina);
    await p.setBool('autoFetchUrls', autoFetchUrls);
    await p.setBool('autoResearch', autoResearch);
    await p.setInt('pagesToRead', pagesToRead);
    await p.setInt('maxFetchChars', maxFetchChars);
    await p.setInt('maxSteps', maxSteps);
    await p.setDouble('temperature', temperature);
    await p.setString('customInstructions', customInstructions);
    await p.setString('thinking', thinking);
    await p.setBool('toolCompat', toolCompat);
    await p.setBool('nativeVideo', nativeVideo);
    await p.setInt('themeMode', themeMode.index);
  }

  void update(void Function(AppSettings s) change) {
    change(this);
    notifyListeners();
    save();
  }
}
