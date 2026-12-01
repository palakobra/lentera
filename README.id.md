<div align="center">

<img src="assets/logo.png" alt="Logo Lentera" width="76" />

# Lentera

**Klien chat Android (Flutter) self-hosted untuk LM Studio yang memadukan model AI lokal Anda dengan mesin riset web multi-sumber yang cepat dan akurat.**

<p>
  <a href="https://github.com/palakobra/lentera/releases"><img src="https://img.shields.io/github/v/release/palakobra/lentera?style=flat-square&color=D97757" alt="Release" /></a>
  <a href="https://github.com/palakobra/lentera/actions"><img src="https://img.shields.io/github/actions/workflow/status/palakobra/lentera/build-apk.yml?style=flat-square" alt="Build APK" /></a>
  <img src="https://img.shields.io/badge/Flutter-3.x-02569B?style=flat-square&logo=flutter&logoColor=white" alt="Flutter" />
  <img src="https://img.shields.io/badge/Python-3.10%2B-3776AB?style=flat-square&logo=python&logoColor=white" alt="Python" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-green?style=flat-square" alt="MIT License" /></a>
</p>

[English](README.md) · **Bahasa Indonesia**

</div>

---

## Kenapa Lentera?

Menjalankan **Local LLM** bukan lagi soal kebebasan dan privasi saja — **kualitas jawaban tetap nomor satu**. Untuk mencapai jawaban sekelas model *frontier* pada fakta terbaru dan pertanyaan nyata, mengandalkan jumlah parameter saja tidak cukup; kuncinya ada pada **mesin pencari dan pipeline riset di balik modelnya**.

Kebanyakan klien chat lokal hanya melempar pertanyaan mentah atau satu cuplikan singkat ke dalam konteks. **Lentera** merancang pencarian web sebagai sistem riset penuh lewat **backend pencarian ala SearXNG self-hosted (`lentera_search.py`, tanpa Docker)**:

- **Konsensus Multi-Mesin dengan Reciprocal Rank Fusion (RRF)**: Tidak bergantung pada satu mesin pencari. `lentera_search.py` menjalankan **DuckDuckGo, Bing, Brave, Yahoo, dan Mojeek** secara paralel lalu menggabungkannya dengan **RRF** agar halaman yang muncul di banyak mesin naik ke posisi teratas — lengkap dengan batas waktu cerdas (2 mesin selesai + 1,2 detik, maks. 6 detik) supaya satu mesin yang lambat tidak pernah menahan jawaban.
- **Sumber Pengetahuan & Berita Paralel**: Pencarian web dijalankan berbarengan dengan **Wikipedia, Bing News, Google News, GDELT, dan arXiv** (termasuk isi lengkap paper HTML/ar5iv beserta rumus dan tabelnya).
- **Hemat Konteks & Pembaca Halaman Bersih**: Kata kunci disusun langsung di HP (tanpa memanggil model agar KV cache LM Studio tidak tertimpa), hasil yang tidak nyambung dibuang lewat skor relevansi, isi artikel dibersihkan dengan **Trafilatura** (dengan cadangan **Crawl4AI** Chromium & **Jina Reader**), lalu hanya potongan paling relevan yang dikirim ke model.
- **Coba Ulang Lebih Dalam & Sitasi Jelas**: Jika jawaban awal model menyerah (*"tidak ditemukan"*), Lentera otomatis menyusun ulang kata kunci EN/ID, membaca halaman teratas lebih dalam, dan menjawab ulang lengkap dengan chip sitasi sumber yang bisa diklik (`[1]`, `[2]`).

---

## Tampilan Aplikasi

<div align="center">
<table>
  <tr>
    <td align="center"><b>Beranda & Saran Berita Terkini</b></td>
    <td align="center"><b>Ganti Model Sekejap</b></td>
    <td align="center"><b>Pengaturan 1-IP & Pencarian</b></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/home.jpg" alt="Beranda Lentera" width="240" /></td>
    <td align="center"><img src="docs/screenshots/models.jpg" alt="Pilih Model Lentera" width="240" /></td>
    <td align="center"><img src="docs/screenshots/settings.jpg" alt="Pengaturan Lentera" width="240" /></td>
  </tr>
</table>
</div>

---

## Fitur Utama

- **Streaming LM Studio & Kontrol Berpikir**
  - Koneksi OpenAI-compatible (`/v1/chat/completions`, `/v1/models`, dan `/api/v0/models/:id` untuk membaca batas konteks serta dukungan vision).
  - Mendukung model reasoning (`<think>…</think>` & `reasoning_effort`: Mati / Rendah / Sedang / Tinggi) dengan pemotongan otomatis di mode Rendah agar tidak bertele-tele.
  - Mendukung tool call standar, parser cadangan berbasis teks (`<tool_call>`, `<function=…>`), serta mode kompatibilitas (`toolCompat`).
  - Menampilkan kecepatan generasi (`tok/s`) dan jumlah token di bawah jawaban yang selesai.

- **Lampiran Dokumen, Gambar, Audio & Video**
  - Gambar dikecilkan otomatis di HP dan dikirim via `image_url` ke model vision.
  - File teks & kode dibaca langsung di HP.
  - **PDF, Word, Excel, PowerPoint, EPUB, audio, dan video** diproses di PC melalui `lentera_search.py` (`markitdown`, transkrip suara CPU dengan `faster-whisper`, dan ekstraksi frame OpenCV), serta dukungan opsional kirim video utuh (`video_url`) dengan fallback otomatis ke frame gambar.

- **UX Mobile yang Nyaman Dibaca**
  - Tipografi serif editorial (**AnthropicSerif** + **Inter** + **JetBrains Mono**) dengan tema Terang dan Gelap.
  - Seleksi teks parsial (`SelectionArea`), tombol salin satu ketuk di setiap blok kode lengkap dengan nama bahasa, serta tabel GFM yang rapi dan bisa digeser horizontal.
  - Edit & kirim ulang pesan terakhir, buat ulang jawaban, cari/kelompokkan/ubah nama/hapus riwayat chat di drawer, ringkas sesi percakapan panjang, dan pembersihan otomatis file lampiran yatim.

---

## Arsitektur

```text
HP Android (Lentera, Flutter)
 ├── LM Studio di PC          http://<IP-PC>:1234/v1   (chat + daftar model OpenAI-compatible)
 └── Lentera Server di PC     http://<IP-PC>:8888      (lentera_search.py, tanpa Docker)
      ├── GET  /              Cek status & library yang aktif
      ├── GET  /search        Pencarian multi-mesin (ddgs + RRF, format JSON ala SearXNG)
      ├── GET  /read          Ekstraksi halaman bersih (Trafilatura → opsional Crawl4AI)
      └── POST /extract       Dokumen, audio, dan video → teks / frame gambar
```

> **Cukup satu IP:** Masukkan hanya alamat IP lokal PC Anda (misalnya `192.168.0.2`) di **Pengaturan → Server PC**. Alamat LM Studio (`:1234`) dan Lentera Server (`:8888`) diturunkan otomatis darinya.

---

## Panduan Instalasi & Setup (Langkah demi Langkah)

### Langkah 1: Install Aplikasi APK di Android

1. Buka halaman **[Releases](https://github.com/palakobra/lentera/releases)** dari browser di HP Android Anda, lalu unduh **`Lentera-Android.apk`** dari rilis terbaru.
2. Ketuk file `.apk` yang selesai diunduh untuk memasangnya.  
   *(Jika Android meminta izin keamanan, aktifkan **"Izinkan instalasi dari sumber ini / Install unknown apps"** untuk browser atau file manager Anda.)*

<details>
<summary>Alternatif: Build APK sendiri dari source code</summary>

```bash
git clone https://github.com/palakobra/lentera.git
cd lentera
flutter pub get
flutter build apk --release
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

</details>

---

### Langkah 2: Setup LM Studio di PC

1. Buka **LM Studio** lalu muat model chat/reasoning/vision yang ingin dipakai (disarankan context length **minimal 16K** jika memakai fitur pencarian web atau lampiran dokumen).
2. Masuk ke tab **Developer** di bilah kiri.
3. Aktifkan **Serve on Local Network** (agar HP di Wi-Fi yang sama bisa mengakses port `1234`), lalu klik **Start Server**.
4. Jika Windows Firewall memunculkan popup konfirmasi, izinkan akses untuk jaringan **Private**.

---

### Langkah 3: Setup Lentera Server di PC (Pencarian ala SearXNG + Pembaca File)

Lentera tetap bisa jalan hanya dengan LM Studio, namun menjalankan **Lentera Server** akan mengaktifkan pencarian multi-mesin **SearXNG (self-hosted)**, pembaca artikel bersih Trafilatura, serta ekstraksi PDF/Office/audio/video.

#### Opsi A — Windows (Tanpa Terminal, Paling Mudah)
1. Pasang **Python 3.10+** dari [python.org](https://www.python.org/downloads/) (pastikan mencentang **"Add python.exe to PATH"** saat instalasi).
2. Unduh **`Lentera-Server-Windows.zip`** dari halaman **[Releases](https://github.com/palakobra/lentera/releases)** lalu ekstrak ke folder tetap di PC (misalnya `C:\Lentera-Server`).
3. Klik kanan **`setup-lentera-search.bat`** → pilih **Run as administrator**.
   - Otomatis memasang `ddgs`, `markitdown[all]`, `opencv-python-headless`, `trafilatura`, dan `faster-whisper`.
   - Mendaftarkan skrip startup senyap agar server berjalan otomatis setiap Anda login Windows.
   - Membuka port TCP **`8888`** di Windows Firewall (profil `Private` & `Domain`).
   - Menguji pencarian langsung dan **menampilkan alamat IP lokal PC Anda** (misalnya `192.168.0.2`).
4. Skrip bantu lain di folder yang sama:
   - **`info-lentera-server.bat`** — cek apakah server berjalan, fitur apa saja yang aktif, dan melihat IP PC Anda.
   - **`restart-lentera-server.bat`** — restart server di background kapan saja (tidak perlu Run as administrator).

#### Opsi B — Linux / macOS / Manual
```bash
pip install -r requirements.txt
python lentera_search.py
```
*(Opsional: untuk situs berat yang butuh JavaScript penuh, pasang juga `crawl4ai` lalu jalankan `python -m playwright install --only-shell chromium`.)*

---

### Langkah 4: Hubungkan HP & PC

1. Pastikan HP Android dan PC terhubung ke **Wi-Fi / jaringan lokal yang sama**.
2. Buka **Lentera** → ketuk ikon menu (kiri atas) → **Pengaturan**.
3. Pada bagian **Server PC**, isi **Alamat PC (IP)** dengan IP lokal PC Anda (contoh: `192.168.0.2` — tidak perlu mengetik `http://` atau nomor port).
4. Tekan **Tes koneksi** — pastikan **LM Studio (`:1234`)** dan **Lentera Server (`:8888`)** sama-sama terbaca aktif, lalu daftar model dan modul server akan tampil.
5. Pilih **Model** yang aktif, dan pada **Pencarian web → Mesin pencari**, pilih **SearXNG (self-hosted)**.

---

## Struktur Proyek

| Path | Isi |
|---|---|
| `lib/main.dart` | Entry point aplikasi dan konfigurasi tema |
| `lib/theme.dart` | Palet warna terang/gelap dan tipografi (`AnthropicSerif`, `Inter`, `JetBrains Mono`) |
| `lib/settings.dart` | `AppSettings` persisten dan penurunan URL dari satu IP (`apiBase`, `helperBase`) |
| `lib/models.dart` | `Conversation`, `ChatMessage`, `ToolEvent`, `SourceRef`, `Attachment` |
| `lib/storage.dart` | Penyimpanan JSON per percakapan, migrasi data lama, pembersih lampiran yatim |
| `lib/services/agent.dart` | Alur giliran jawaban: buka link otomatis, riset otomatis, loop tool, streaming, timer |
| `lib/services/llm_client.dart` | Klien streaming LM Studio (OpenAI-compatible) & metadata model |
| `lib/services/web_tools.dart` | Pencarian paralel multi-sumber, skor relevansi, pembaca halaman, cache |
| `lib/services/attachments.dart` | Resize gambar, baca file teks lokal, upload ke `/extract` |
| `lib/services/text_utils.dart` | Ekstraksi kata kunci, variasi query, parser `<think>` & tool call teks |
| `lib/services/suggestions.dart` | Saran topik evergreen dan berita terbaru |
| `lib/ui/` | `chat_screen.dart`, `message_view.dart`, `settings_screen.dart` |
| `lentera_search.py` | Server Python ringan (pencarian RRF multi-mesin, Trafilatura/Crawl4AI, `/extract`) |
| `*.bat` | Skrip setup, restart, dan info server untuk Windows |

---

## Lisensi

Proyek ini dirilis di bawah [Lisensi MIT](LICENSE).
