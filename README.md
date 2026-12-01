<div align="center">

<img src="assets/logo.png" alt="Lentera Logo" width="76" />

# Lentera

**A self-hosted Android chat client for LM Studio that pairs your local models with a fast, multi-engine web research backend.**

<p>
  <a href="https://github.com/palakobra/lentera/releases"><img src="https://img.shields.io/github/v/release/palakobra/lentera?style=flat-square&color=D97757" alt="Release" /></a>
  <a href="https://github.com/palakobra/lentera/actions"><img src="https://img.shields.io/github/actions/workflow/status/palakobra/lentera/build-apk.yml?style=flat-square" alt="Build APK" /></a>
  <img src="https://img.shields.io/badge/Flutter-3.x-02569B?style=flat-square&logo=flutter&logoColor=white" alt="Flutter" />
  <img src="https://img.shields.io/badge/Python-3.10%2B-3776AB?style=flat-square&logo=python&logoColor=white" alt="Python" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-green?style=flat-square" alt="MIT License" /></a>
</p>

**English** · [Bahasa Indonesia](README.id.md)

</div>

---

## Why Lentera?

Running a **Local LLM** isn't just about privacy and freedom anymore — **answer quality still matters**. When you want frontier-grade accuracy on real-world, up-to-date questions, you can't rely on parameter count alone; what truly makes the difference is the **search and research engine backing the model**.

Most local chat clients simply forward a raw user prompt—or a single noisy DuckDuckGo snippet—straight into the context window. **Lentera** treats web research as a first-class pipeline, powered by its built-in **SearXNG-style self-hosted search backend (`lentera_search.py`, zero Docker required)**:

- **Multi-Engine Consensus with Reciprocal Rank Fusion (RRF)**: Instead of trusting one search provider, `lentera_search.py` queries **DuckDuckGo, Bing, Brave, Yahoo, and Mojeek** concurrently and merges results using **RRF** so pages confirmed across multiple engines rise straight to the top—with an early-stop budget (2 engines + 1.2s, max 6s) so slow engines never stall your answer.
- **Parallel Knowledge & News Enrichment**: Runs **Wikipedia, Bing News, Google News, GDELT, and arXiv** (including full paper HTML/ar5iv with math & tables) in parallel alongside web search.
- **Zero-Wasted-Tokens Filtering & Clean Reading**: Breaks long questions into compact query variants locally (keeping your LM Studio KV cache warm), discards off-topic hits by relevance score, extracts clean article text via **Trafilatura** (with optional **Crawl4AI** headless Chromium & **Jina Reader** fallbacks), and trims each page down to the most relevant passages.
- **Deep Retry & Verifiable Citations**: If the model initially concludes *"not found"*, Lentera automatically rewrites fresh EN/ID queries, reads deeper pages, and re-answers—complete with clickable inline source chips (`[1]`, `[2]`).

---

## Screenshots

<div align="center">
<table>
  <tr>
    <td align="center"><b>Home & Live News Suggestions</b></td>
    <td align="center"><b>Instant Model Switcher</b></td>
    <td align="center"><b>Single-IP & Search Settings</b></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/home.jpg" alt="Lentera Home Screen" width="240" /></td>
    <td align="center"><img src="docs/screenshots/models.jpg" alt="Lentera Model Picker" width="240" /></td>
    <td align="center"><img src="docs/screenshots/settings.jpg" alt="Lentera Settings Screen" width="240" /></td>
  </tr>
</table>
</div>

---

## Features

- **LM Studio Streaming & Reasoning Controls**
  - OpenAI-compatible streaming (`/v1/chat/completions`, `/v1/models`, and `/api/v0/models/:id` for context limit & vision detection).
  - Supports reasoning models (`<think>…</think>` & `reasoning_effort`: Off / Low / Medium / High) with an automatic token budget cutoff in Low mode.
  - Supports native tool calls, text-based tool call fallbacks (`<tool_call>`, `<function=…>`), and compatibility mode (`toolCompat`).
  - Displays decode speed (`tok/s`) and completion token counts on finished replies.

- **Multimodal & Document Attachments**
  - Images resized on-device and sent via `image_url` to vision models.
  - Text & code files read directly on-device.
  - **PDF, Word, Excel, PowerPoint, EPUB, audio, and video** extracted on your PC via `lentera_search.py` (`markitdown`, CPU `faster-whisper` transcription, and OpenCV frame extraction), plus optional native `video_url` upload with automatic frame fallback.

- **Editorial Mobile UX**
  - Clean serif reading typography (**AnthropicSerif** + **Inter** + **JetBrains Mono**) in warm light and dark themes.
  - Partial text selection (`SelectionArea`), one-tap code block copy with language header, and horizontally scrollable GFM tables.
  - Edit & resend the last user message, regenerate replies, search/group/rename/delete chat history in the drawer, summarize long sessions, and automatically clean up orphan attachments.

---

## Architecture

```text
Android Phone (Lentera, Flutter)
 ├── LM Studio on PC          http://<PC-IP>:1234/v1   (OpenAI-compatible chat + models)
 └── Lentera Server on PC     http://<PC-IP>:8888      (lentera_search.py, zero Docker)
      ├── GET  /              Health check & active capabilities
      ├── GET  /search        Multi-engine search (ddgs + RRF ranking, SearXNG JSON format)
      ├── GET  /read          Clean page extraction (Trafilatura → optional Crawl4AI)
      └── POST /extract       Documents, audio, and video → text / frames
```

> **One-field configuration:** Enter only your PC's local IP address (for example `192.168.0.2`) in **Settings → PC Server**. Both LM Studio (`:1234`) and Lentera Server (`:8888`) are derived automatically.

---

## Setup Guide (Step-by-Step)

### Step 1: Install the Android App (APK)

1. Open the **[Releases page](https://github.com/palakobra/lentera/releases)** on your Android phone and download **`Lentera-Android.apk`** from the latest release.
2. Tap the downloaded `.apk` file to install it.  
   *(If Android asks for permission, allow **Install unknown apps** for your browser or file manager.)*

<details>
<summary>Alternative: Build the APK from source</summary>

```bash
git clone https://github.com/palakobra/lentera.git
cd lentera
flutter pub get
flutter build apk --release
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

</details>

---

### Step 2: Set Up LM Studio on Your PC

1. Open **LM Studio** and load any chat/reasoning/vision model you want to use (recommended context length: **16K or higher** when using web research or document attachments).
2. Switch to the **Developer** tab on the left sidebar.
3. Turn ON **Serve on Local Network** (so your phone on the same Wi-Fi can reach port `1234`), then click **Start Server**.
4. If Windows Firewall prompts you, allow LM Studio on **Private** networks.

---

### Step 3: Set Up Lentera Server on Your PC (Self-Hosted Search + File Reader)

Lentera already works with LM Studio alone, and running **Lentera Server** unlocks the full **SearXNG (self-hosted)** multi-engine search, Trafilatura page reader, and PDF/Office/audio/video extraction.

#### Option A — Windows (Zero Terminal, Recommended)
1. Install **Python 3.10+** from [python.org](https://www.python.org/downloads/) (make sure to check **"Add python.exe to PATH"**).
2. Download **`Lentera-Server-Windows.zip`** from the **[Releases page](https://github.com/palakobra/lentera/releases)** and extract it into a permanent folder (e.g., `C:\Lentera-Server`).
3. Right-click **`setup-lentera-search.bat`** → choose **Run as administrator**.
   - Installs `ddgs`, `markitdown[all]`, `opencv-python-headless`, `trafilatura`, and `faster-whisper`.
   - Registers a silent background startup script so the server runs automatically when you log in.
   - Opens TCP port **`8888`** on Windows Firewall (`Private` & `Domain` profiles).
   - Runs a live test query and **prints your PC's local IP address** (e.g., `192.168.0.2`).
4. Handy Windows scripts included:
   - **`info-lentera-server.bat`** — check if Lentera Server is running, see active modules, and view your PC IP.
   - **`restart-lentera-server.bat`** — restart the background server anytime (no admin needed).

#### Option B — Linux / macOS / Manual
```bash
pip install -r requirements.txt
python lentera_search.py
```
*(Optional: for heavy JavaScript-rendered pages, also install `crawl4ai` and run `python -m playwright install --only-shell chromium`.)*

---

### Step 4: Connect Phone & PC

1. Make sure your Android phone and PC are connected to the **same Wi-Fi / local network**.
2. Open **Lentera** → tap the menu icon (top-left) → **Settings (Pengaturan)**.
3. Under **Server PC**, enter your PC's local IP address in **Alamat PC (IP)** (for example `192.168.0.2` — no `http://` or port needed).
4. Tap **Tes koneksi** — you should see both **LM Studio (`:1234`)** and **Lentera Server (`:8888`)** connected, along with the list of loaded models and active server modules.
5. Select your **Model**, and under **Pencarian web → Mesin pencari**, choose **SearXNG (self-hosted)**.

---

## Project Structure

| Path | Description |
|---|---|
| `lib/main.dart` | App entry point and theme wiring |
| `lib/theme.dart` | Light/dark editorial color palettes & typography (`AnthropicSerif`, `Inter`, `JetBrains Mono`) |
| `lib/settings.dart` | Persistent `AppSettings` and single-IP URL derivation (`apiBase`, `helperBase`) |
| `lib/models.dart` | `Conversation`, `ChatMessage`, `ToolEvent`, `SourceRef`, `Attachment` |
| `lib/storage.dart` | Per-conversation JSON persistence, legacy migration, orphan attachment cleanup |
| `lib/services/agent.dart` | Turn orchestration: auto-URL fetch, auto-research, tool loop, streaming, timing |
| `lib/services/llm_client.dart` | OpenAI-compatible LM Studio streaming client & model metadata |
| `lib/services/web_tools.dart` | Parallel search backends, scoring, page extraction, caching |
| `lib/services/attachments.dart` | Image resizing, local text reading, `/extract` upload client |
| `lib/services/text_utils.dart` | Keyword extraction, query variants, `<think>` & text tool-call parsers |
| `lib/services/suggestions.dart` | Evergreen & live news starter suggestions |
| `lib/ui/` | `chat_screen.dart`, `message_view.dart`, `settings_screen.dart` |
| `lentera_search.py` | Lightweight Python helper server (multi-engine RRF search, Trafilatura/Crawl4AI, `/extract`) |
| `*.bat` | Windows setup, restart, and status helper scripts |

---

## License

This project is licensed under the [MIT License](LICENSE).
