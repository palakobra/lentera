"""
Lentera Server — pencarian + pembaca file untuk Lentera (tanpa Docker).

  GET  /search?q=...&format=json   → hasil pencarian (format sama dengan SearXNG)
  GET  /read?url=https://...       → isi utama halaman web (Trafilatura → Crawl4AI)
  POST /extract?name=file.pdf      → isi file jadi teks / frame video / transkrip

Pencarian memakai library `ddgs` (Bing, Brave, DuckDuckGo, Google, dll.).
File dokumen (PDF, Word, Excel, PowerPoint, HTML, EPUB, ZIP, …) diubah jadi teks
dengan `markitdown`. Video diambil beberapa frame-nya dengan OpenCV. Suara
(video/audio) ditranskrip dengan `faster-whisper` jika terpasang.

Tes di browser PC: http://localhost:8888/search?q=harga+ikan+cupang&format=json
"""

import asyncio
import base64
import importlib.util
import json
import os
import re
import tempfile
import threading
import time
import urllib.request
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

from ddgs import DDGS

PORT = 8888
REGION = "id-id"  # hasil Indonesia diutamakan
MAX_RESULTS = 10
MAX_UPLOAD = 500 * 1024 * 1024
VIDEO_FRAMES = 6
WHISPER_MODEL = os.environ.get("LENTERA_WHISPER", "small")  # tiny/base/small/medium

VIDEO_EXT = {".mp4", ".mov", ".mkv", ".avi", ".webm", ".3gp", ".m4v"}
AUDIO_EXT = {".mp3", ".m4a", ".wav", ".ogg", ".aac", ".flac", ".opus", ".amr"}

_TIME = {"day": "d", "week": "w", "month": "m", "year": "y"}


# ---------------------------------------------------------------------------
# Pencarian
# ---------------------------------------------------------------------------

# Beberapa mesin dicoba sekaligus lalu digabung (Reciprocal Rank Fusion):
# hasil yang muncul di banyak mesin naik ke atas, mesin yang gagal dilewati.
SEARCH_BACKENDS = ["duckduckgo", "bing", "brave", "yahoo", "mojeek"]
_search_sem = threading.Semaphore(12)  # 2 variasi query x 5 mesin bisa jalan serentak
_search_pool = ThreadPoolExecutor(max_workers=12)
_search_cache = {}
_search_cache_lock = threading.Lock()
CACHE_TTL = 600

_ID_WORDS = {"yang", "dan", "di", "dari", "untuk", "dengan", "apa", "bagaimana", "kenapa",
             "adalah", "tidak", "harga", "cara", "terbaru", "berapa", "kapan", "siapa",
             "rilis", "resmi", "tentang", "pernah", "apakah", "dimana", "beserta"}
_EN_WORDS = {"the", "of", "release", "date", "how", "what", "when", "who", "price", "latest",
             "vs", "review", "official", "announcement", "specs", "version", "is", "are"}


def guess_region(q):
    words = set(re.findall(r"[a-z]+", q.lower()))
    if words & _ID_WORDS:
        return "id-id"
    if words & _EN_WORDS:
        return "us-en"
    return "wt-wt"


def _norm_url(url):
    u = urlparse(url)
    host = u.netloc.lower()
    if host.startswith("www."):
        host = host[4:]
    query = "&".join(p for p in u.query.split("&") if p and not p.lower().startswith(("utm_", "fbclid", "gclid")))
    return host + u.path.rstrip("/") + ("?" + query if query else "")


def _one_backend(query, backend, region, timelimit):
    with _search_sem:
        try:
            ddgs = DDGS(timeout=6)
        except TypeError:
            ddgs = DDGS()
        return ddgs.text(query, region=region, safesearch="off", timelimit=timelimit,
                         max_results=MAX_RESULTS, backend=backend)


def search(query, time_range=None, region=None):
    region = region or guess_region(query)
    ckey = (query.strip().lower(), region, time_range or "")
    now = time.time()
    with _search_cache_lock:
        hit = _search_cache.get(ckey)
        if hit and now - hit[0] < CACHE_TTL:
            return hit[1]

    timelimit = _TIME.get(time_range or "")
    scores, items = {}, {}
    futs = {_search_pool.submit(_one_backend, query, b, region, timelimit): b for b in SEARCH_BACKENDS}
    # Tunggu semua mesin, tetapi jangan biarkan satu mesin lambat menahan jawaban:
    # cukup 2 mesin selesai + 1,2 detik, atau maksimal 6 detik.
    start = time.time()
    pending = set(futs)
    done = set()
    second_at = None
    while pending:
        now2 = time.time()
        if now2 - start >= 6 or (second_at is not None and now2 - second_at >= 1.2):
            break
        d, pending = wait(pending, timeout=0.2, return_when=FIRST_COMPLETED)
        done |= d
        if second_at is None and len(done) >= 2:
            second_at = time.time()

    for f in done:
        backend = futs[f]
        try:
            raw = f.result() or []
        except Exception:
            continue
        for rank, r in enumerate(raw):
            url = r.get("href") or r.get("url") or ""
            if not url.startswith("http"):
                continue
            key = _norm_url(url)
            scores[key] = scores.get(key, 0.0) + 1.0 / (60 + rank)
            body = r.get("body", "") or ""
            it = items.get(key)
            if it is None:
                items[key] = {"title": r.get("title", ""), "url": url, "content": body,
                              "engines": [backend]}
            else:
                it["engines"].append(backend)
                if len(body) > len(it["content"]):
                    it["content"] = body

    if not items:  # cadangan: mode otomatis milik ddgs
        raw = DDGS().text(query, region=region, safesearch="off", timelimit=timelimit,
                          max_results=MAX_RESULTS, backend="auto")
        out = []
        for r in raw or []:
            url = r.get("href") or r.get("url") or ""
            if url.startswith("http"):
                out.append({"title": r.get("title", ""), "url": url,
                            "content": r.get("body", ""), "engines": ["auto"]})
        return out

    ranked = sorted(items, key=lambda k: -scores[k])
    out = [items[k] for k in ranked[:12]]
    with _search_cache_lock:
        _search_cache[ckey] = (now, out)
        if len(_search_cache) > 300:
            for k in sorted(_search_cache, key=lambda x: _search_cache[x][0])[:100]:
                _search_cache.pop(k, None)
    return out


# ---------------------------------------------------------------------------
# Ekstraksi file
# ---------------------------------------------------------------------------

_whisper = None
_whisper_lock = threading.Lock()


def transcribe(path):
    """Transkrip suara. Mengembalikan None jika faster-whisper belum terpasang."""
    global _whisper
    try:
        from faster_whisper import WhisperModel
    except ImportError:
        return None
    with _whisper_lock:
        if _whisper is None:
            # CPU supaya tidak berebut VRAM dengan model di LM Studio.
            _whisper = WhisperModel(WHISPER_MODEL, device="cpu", compute_type="int8")
        segments, _info = _whisper.transcribe(path, vad_filter=True)
        return " ".join(s.text.strip() for s in segments).strip()


def extract_video(path):
    import cv2

    cap = cv2.VideoCapture(path)
    total = int(cap.get(cv2.CAP_PROP_FRAME_COUNT) or 0)
    fps = cap.get(cv2.CAP_PROP_FPS) or 0
    duration = total / fps if fps else 0
    frames = []
    if total > 0:
        for i in range(VIDEO_FRAMES):
            cap.set(cv2.CAP_PROP_POS_FRAMES, int(total * (i + 0.5) / VIDEO_FRAMES))
            ok, frame = cap.read()
            if not ok:
                continue
            h, w = frame.shape[:2]
            scale = 768 / max(h, w)
            if scale < 1:
                frame = cv2.resize(frame, (int(w * scale), int(h * scale)))
            ok, buf = cv2.imencode(".jpg", frame, [cv2.IMWRITE_JPEG_QUALITY, 80])
            if ok:
                frames.append(base64.b64encode(buf.tobytes()).decode())
    cap.release()
    return frames, duration


def fmt_duration(sec):
    sec = int(sec)
    return f"{sec // 60}:{sec % 60:02d}"


def extract_document(path):
    from markitdown import MarkItDown

    return MarkItDown().convert(path).text_content or ""


def extract(path, ext):
    if ext in VIDEO_EXT:
        frames, duration = extract_video(path)
        text = transcribe(path)
        note = f"durasi {fmt_duration(duration)} · {len(frames)} frame"
        if text is None:
            note += " · tanpa transkrip (faster-whisper belum terpasang)"
        return {"kind": "video", "frames": frames, "text": text or "", "note": note}
    if ext in AUDIO_EXT:
        text = transcribe(path)
        if text is None:
            return {"error": "Transkrip audio butuh faster-whisper. Jalankan: "
                             "python -m pip install faster-whisper"}
        return {"kind": "audio", "text": text, "note": "transkrip suara"}
    text = extract_document(path)
    return {"kind": "text", "text": text, "note": f"{len(text):,} karakter".replace(",", ".")}


# ---------------------------------------------------------------------------
# Membaca halaman web: Trafilatura dulu (ringan), Crawl4AI kalau gagal
# (halaman yang isinya dimuat JavaScript). PDF dibaca dengan markitdown.
# ---------------------------------------------------------------------------

READ_MAX_CHARS = 60000
_UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
       "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")


MAX_HTML = 4 * 1024 * 1024


def fetch_html(url, total=8.0):
    """Unduh HTML dengan batas waktu TOTAL (bukan per operasi socket).

    Unduhan bawaan Trafilatura memakai batas 30 detik dengan beberapa kali ulang
    (bisa >1 menit untuk satu situs yang menggantung), sehingga satu halaman lambat
    menahan seluruh jawaban."""
    import gzip
    import zlib

    deadline = time.time() + total
    req = urllib.request.Request(url, headers={
        "User-Agent": _UA,
        "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        "Accept-Language": "id-ID,id;q=0.9,en-US;q=0.8,en;q=0.7",
        "Accept-Encoding": "gzip, deflate",
    })
    with urllib.request.urlopen(req, timeout=min(5.0, total)) as r:
        ctype = (r.headers.get("Content-Type") or "").lower()
        if ctype and not any(k in ctype for k in ("html", "xml", "text")):
            return None
        enc = (r.headers.get("Content-Encoding") or "").lower()
        charset = r.headers.get_content_charset()
        buf = bytearray()
        while True:
            rem = deadline - time.time()
            if rem <= 0:
                raise TimeoutError("unduhan terlalu lama")
            try:
                r.fp.raw._sock.settimeout(max(0.5, rem))
            except Exception:
                pass
            chunk = r.read(65536)
            if not chunk:
                break
            buf += chunk
            if len(buf) > MAX_HTML:
                break
    data = bytes(buf)
    try:
        if enc == "gzip":
            data = gzip.decompress(data)
        elif enc == "deflate":
            try:
                data = zlib.decompress(data)
            except zlib.error:
                data = zlib.decompress(data, -zlib.MAX_WBITS)
    except Exception:
        pass
    try:
        from trafilatura.utils import decode_file

        return decode_file(data)
    except Exception:
        return data.decode(charset or "utf-8", errors="replace")


def read_trafilatura(url, fast=False):
    import trafilatura

    html = fetch_html(url, total=8.0 if fast else 20.0)
    if not html:
        return None
    text = trafilatura.extract(html, include_tables=True, include_comments=False,
                               favor_recall=True) or ""
    meta = trafilatura.extract_metadata(html)
    title = (meta.title if meta and meta.title else "") or ""
    return {"title": title, "text": text, "via": "Trafilatura"}


# Crawl4AI menjalankan browser Chromium. Browser dibuka sekali lalu dipakai
# ulang di satu event loop khusus, supaya setiap bacaan tidak perlu start ulang.
_c4 = {"loop": None, "crawler": None, "error": None, "off_until": 0.0}
_c4_lock = threading.Lock()


def _c4_ensure():
    with _c4_lock:
        if _c4["crawler"] is not None:
            return
        # Kalau Crawl4AI tidak ada atau browsernya gagal dibuka, jangan dicoba
        # lagi selama 30 menit supaya tiap bacaan tidak jadi lambat.
        if time.time() < _c4["off_until"]:
            raise RuntimeError(_c4["error"] or "Crawl4AI tidak aktif")
        try:
            from crawl4ai import AsyncWebCrawler  # ImportError → Crawl4AI belum terpasang
        except ImportError:
            _c4["error"] = "belum terpasang"
            _c4["off_until"] = time.time() + 1800
            raise

        loop = asyncio.new_event_loop()
        threading.Thread(target=loop.run_forever, daemon=True).start()

        async def start():
            crawler = AsyncWebCrawler()
            await crawler.__aenter__()
            return crawler

        try:
            _c4["crawler"] = asyncio.run_coroutine_threadsafe(start(), loop).result(90)
        except Exception as e:
            loop.call_soon_threadsafe(loop.stop)
            _c4["error"] = f"browser gagal dibuka: {type(e).__name__}"
            _c4["off_until"] = time.time() + 1800
            raise
        _c4["loop"] = loop


def read_crawl4ai(url):
    _c4_ensure()

    async def go():
        return await _c4["crawler"].arun(url=url)

    res = asyncio.run_coroutine_threadsafe(go(), _c4["loop"]).result(60)
    if res is None or not getattr(res, "success", True):
        raise RuntimeError(getattr(res, "error_message", "Crawl4AI gagal") or "Crawl4AI gagal")
    md = getattr(res, "markdown", "")
    text = (getattr(md, "fit_markdown", None) or getattr(md, "raw_markdown", None)
            or (md if isinstance(md, str) else str(md or "")))
    meta = getattr(res, "metadata", None) or {}
    return {"title": meta.get("title", "") or "", "text": text, "via": "Crawl4AI"}


def read_pdf(url):
    req = urllib.request.Request(url, headers={"User-Agent": _UA})
    with urllib.request.urlopen(req, timeout=20) as r:
        data = r.read(MAX_UPLOAD)
    fd, tmp = tempfile.mkstemp(suffix=".pdf")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        return {"title": os.path.basename(urlparse(url).path), "text": extract_document(tmp),
                "via": "PDF (markitdown)"}
    finally:
        try:
            os.remove(tmp)
        except OSError:
            pass


_read_cache = {}
_read_cache_lock = threading.Lock()
READ_CACHE_TTL = 600


def read_page(url, fast=False):
    """fast=True dipakai saat pencarian (jawaban harus cepat): tanpa Crawl4AI/browser.
    Halaman yang gagal dibaca cukup dilewati; model tetap memakai cuplikan hasil cari."""
    ckey = (url, fast)
    now = time.time()
    with _read_cache_lock:
        hit = _read_cache.get(ckey)
        if hit and now - hit[0] < READ_CACHE_TTL:
            return hit[1]
        if not fast:  # hasil fast yang sukses juga berlaku untuk mode lengkap
            hit = _read_cache.get((url, True))
            if hit and now - hit[0] < READ_CACHE_TTL and "text" in hit[1]:
                return hit[1]

    result = _read_page(url, fast)
    if result.get("text"):
        with _read_cache_lock:
            _read_cache[ckey] = (now, result)
            if len(_read_cache) > 200:
                for k in sorted(_read_cache, key=lambda x: _read_cache[x][0])[:60]:
                    _read_cache.pop(k, None)
    return result


def _read_page(url, fast):
    errors = []
    if urlparse(url).path.lower().endswith(".pdf"):
        try:
            return read_pdf(url)
        except Exception as e:
            errors.append(f"PDF: {e}")

    try:
        r = read_trafilatura(url, fast)
        if r and len(r["text"]) >= 400:
            return r
        errors.append("Trafilatura: isi terlalu sedikit")
    except Exception as e:
        errors.append(f"Trafilatura: {e}")

    if fast:
        return {"error": " | ".join(errors)}

    try:
        r = read_crawl4ai(url)
        if r and len(r["text"]) >= 200:
            return r
        errors.append("Crawl4AI: isi terlalu sedikit")
    except ImportError:
        errors.append("Crawl4AI belum terpasang")
    except Exception as e:
        errors.append(f"Crawl4AI: {type(e).__name__}: {e}")

    return {"error": " | ".join(errors)}


# ---------------------------------------------------------------------------
# Server
# ---------------------------------------------------------------------------

_caps_cache = None


def _capabilities():
    global _caps_cache
    if _caps_cache is None:
        _caps_cache = {
            "trafilatura": importlib.util.find_spec("trafilatura") is not None,
            "markitdown": importlib.util.find_spec("markitdown") is not None,
            "faster_whisper": importlib.util.find_spec("faster_whisper") is not None,
            "opencv": importlib.util.find_spec("cv2") is not None,
            "crawl4ai": importlib.util.find_spec("crawl4ai") is not None,
        }
    return _caps_cache


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, payload):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        u = urlparse(self.path)
        if u.path == "/read":
            qs_r = parse_qs(u.query)
            url = (qs_r.get("url") or [""])[0].strip()
            fast = (qs_r.get("fast") or ["0"])[0] == "1"
            if not url.startswith("http"):
                self._send(400, {"error": "Parameter url tidak valid"})
                return
            try:
                r = read_page(url, fast)
            except Exception as e:
                r = {"error": f"{type(e).__name__}: {e}"}
            resp = dict(r)
            if "text" in resp:
                resp["text"] = resp["text"][:READ_MAX_CHARS]
                resp["url"] = url
            self._send(200, resp)
            return
        if u.path not in ("/", "/search"):
            self._send(404, {"error": "not found"})
            return
        qs = parse_qs(u.query)
        q = (qs.get("q") or [""])[0].strip()
        if not q:
            self._send(200, {"status": "ok", "info": "Lentera Server berjalan",
                             "features": ["search", "read", "extract"],
                             "capabilities": _capabilities()})
            return
        try:
            results = search(q, (qs.get("time_range") or [None])[0], (qs.get("region") or [None])[0])
            self._send(200, {"query": q, "number_of_results": len(results),
                             "results": results})
        except Exception as e:  # mesin pencari menolak / jaringan putus
            self._send(200, {"query": q, "results": [], "error": str(e)})

    def do_POST(self):
        u = urlparse(self.path)
        if u.path != "/extract":
            self._send(404, {"error": "not found"})
            return
        name = (parse_qs(u.query).get("name") or ["file"])[0]
        length = int(self.headers.get("Content-Length") or 0)
        if length <= 0:
            self._send(400, {"error": "File kosong"})
            return
        if length > MAX_UPLOAD:
            self._send(413, {"error": "File terlalu besar (maks 500 MB)"})
            return

        raw_ext = os.path.splitext(name)[1].lower()
        ext = re.sub(r"[^a-z0-9.]", "", raw_ext)[:12]
        if not ext.startswith(".") or len(ext) < 2:
            ext = ".bin"
        fd, tmp = tempfile.mkstemp(suffix=ext)
        try:
            with os.fdopen(fd, "wb") as f:
                remaining = length
                while remaining > 0:
                    chunk = self.rfile.read(min(1 << 20, remaining))
                    if not chunk:
                        break
                    f.write(chunk)
                    remaining -= len(chunk)
            try:
                payload = extract(tmp, ext)
            except ImportError as e:
                payload = {"error": f"Library belum terpasang ({e.name}). "
                                    "Jalankan ulang setup-lentera-search.bat."}
            except Exception as e:
                payload = {"error": f"{type(e).__name__}: {e}"}
        finally:
            try:
                os.remove(tmp)
            except OSError:
                pass
        self._send(200, payload)

    def log_message(self, *args):  # jangan tulis log ke konsol
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
