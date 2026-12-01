# Lentera

A private, self-hosted Android chat client (Flutter) for **LM Studio** (or any OpenAI-compatible local server), featuring fast multi-engine web research, smart page reading, file/media extraction, and an editorial serif reading experience.

---

## Features

- **Local LLM Streaming & Tool Calling**
  - Connects to LM Studio's OpenAI-compatible API (`/v1/chat/completions`, `/v1/models`, and `/api/v0/models/:id` for context length & vision detection).
  - Supports reasoning models (`<think>…</think>` & `reasoning_effort`: Off / Low / Medium / High) with an automatic token budget cutoff in Low mode.
  - Supports both native OpenAI tool calls and text-based tool call fallbacks (`<tool_call>`, `<function=…>`).
  - Compatibility mode (`toolCompat`) for models that handle tool results better as plain user messages.
  - Displays decode speed (`tok/s`) and completion token count under finished responses.

- **Fast Web Research & Inline Citations**
  - **Auto-open URLs** pasted in messages before invoking the model, with dedicated **arXiv** support (API metadata + HTML/ar5iv full text including tables).
  - **Auto-research** for factual questions: generates compact local query variants and searches parallel sources (`DuckDuckGo` / `Lentera Server` / `Brave` / `Tavily`, plus `Wikipedia`, `Bing News`, `Google News`, `GDELT`, and `arXiv`) with relevance scoring, soft read timeouts, and deeper retry if the model initially says "not found".
  - Clickable inline citation chips (`[1]`, `[2]`) and automatic trailing source list.
  - Stage-by-stage timing breakdown (`search · read · model start · think · write`).

- **File, Image, Audio & Video Attachments**
  - Images resized on-device and sent via `image_url` to vision models.
  - Plain text & source code files read directly on the phone.
  - PDF, Word, Excel, PowerPoint, EPUB, audio, and video processed via **Lentera Server** (`markitdown`, `faster-whisper` on CPU, OpenCV frame extraction) — plus optional native `video_url` upload with automatic frame fallback.

- **Thoughtful Mobile UX**
  - Editorial **Newsreader** serif body text, **Inter** UI sans, and **JetBrains Mono** code blocks (dark & light themes).
  - Partial text selection (`SelectionArea`), one-tap code block copy with language header, and GFM table rendering.
  - Edit & resend the last user message, regenerate replies, and search/group/rename/delete chat history in the drawer.
  - Per-conversation JSON storage with automatic orphan attachment cleanup and manual session summarization (context compression) with KV-cache-friendly history windowing.

---

## Architecture

```text
Android Phone (Lentera, Flutter)
 ├── LM Studio on PC          http://<PC-IP>:1234/v1   (OpenAI-compatible chat + models)
 └── Lentera Server on PC     http://<PC-IP>:8888      (lentera_search.py, optional)
      ├── GET  /              Health check & active capabilities
      ├── GET  /search        Multi-engine search (ddgs + RRF ranking)
      ├── GET  /read          Clean page extraction (Trafilatura, optional Crawl4AI)
      └── POST /extract       Documents, audio, and video → text / frames
```

> **Single-host setup:** Enter just your PC's local IP address (e.g., `192.168.1.14`) in **Settings → PC Server**. Both `:1234` and `:8888` are derived automatically.

---

## Quick Start

### 1. LM Studio (PC)
1. Load a model in LM Studio (recommended: context length **≥ 16K** if using web search or large files).
2. Go to the **Developer** tab → **Start Server** and enable **Serve on Local Network**.
3. Ensure Windows Firewall allows LM Studio on your **Private** network.

### 2. Lentera Server (Optional, Recommended)
Lentera works standalone with LM Studio, and adding **Lentera Server** (`lentera_search.py`) unlocks multi-engine PC search, cleaner Trafilatura page reading, and document/audio/video extraction.

**Windows (Automated):**
1. Right-click [`setup-lentera-search.bat`](setup-lentera-search.bat) → **Run as administrator**.  
   This installs Python dependencies (`ddgs`, `markitdown[all]`, `opencv-python-headless`, `trafilatura`, `faster-whisper`), configures auto-start on login, opens TCP port `8888` on Private/Domain firewall profiles, and prints your PC's IP address.
2. Useful helper scripts:
   - [`restart-lentera-server.bat`](restart-lentera-server.bat) — restart the background server after editing `lentera_search.py`.
   - [`info-lentera-server.bat`](info-lentera-server.bat) — check server status, active capabilities, and LAN IP.

**Manual (Windows / Linux / macOS):**
```bash
pip install -r requirements.txt
python lentera_search.py
```

*(Optional JS-heavy page fallback: install `crawl4ai` and run `python -m playwright install --only-shell chromium`.)*

### 3. Install or Build the Android App
- **From GitHub Releases / Actions:** Download `app-release.apk` from the latest Release or Workflow artifact and install it on your Android device.
- **Build locally:**
  ```bash
  flutter pub get
  flutter test
  flutter build apk --release
  adb install -r build/app/outputs/flutter-apk/app-release.apk
  ```

### 4. Configure in App
1. Open **Settings** in Lentera and enter your PC's LAN IP under **PC Address (IP)**.
2. Tap **Test Connection** to verify both LM Studio (`:1234`) and Lentera Server (`:8888`).
3. Pick your loaded model and start chatting. *(Tip: select **SearXNG (self-hosted)** as the search backend to route web searches through Lentera Server.)*

---

## Project Structure

| Path | Description |
|---|---|
| `lib/main.dart` | App entry point and theme wiring |
| `lib/theme.dart` | Light/dark editorial color palettes & typography (`Newsreader`, `Inter`, `JetBrains Mono`) |
| `lib/settings.dart` | Persistent `AppSettings` and URL derivation (`apiBase`, `helperBase`) |
| `lib/models.dart` | `Conversation`, `ChatMessage`, `ToolEvent`, `SourceRef`, `Attachment` |
| `lib/storage.dart` | Per-conversation JSON persistence, legacy migration, orphan attachment cleanup |
| `lib/services/agent.dart` | Turn orchestration: auto-URL fetch, auto-research, tool loop, streaming, timing |
| `lib/services/llm_client.dart` | OpenAI-compatible LM Studio streaming client & model metadata |
| `lib/services/web_tools.dart` | Parallel search backends, scoring, page extraction, caching |
| `lib/services/attachments.dart` | Image resizing, local text reading, `/extract` upload client |
| `lib/services/text_utils.dart` | Keyword extraction, query variants, `<think>` & text tool-call parsers |
| `lib/services/suggestions.dart` | Evergreen & live news starter suggestions |
| `lib/ui/` | `chat_screen.dart`, `message_view.dart`, `settings_screen.dart` |
| `lentera_search.py` | Lightweight Python helper server (no Docker required) |
| `*.bat` | Windows setup, restart, and status helper scripts |

---

## License

This project is licensed under the [MIT License](LICENSE).
