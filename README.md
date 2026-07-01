# movie-translator

**Self-hosted, real-time *speech-to-speech* translation for movies and live TV — powered by your own GPU.**

Watch foreign-language content dubbed into your language **live**, **without relying on subtitles**: the original speech is transcribed, translated, and re-spoken in your language — ideally with **a different voice per speaker** — and played in place of (or over) the original audio. Player-agnostic.

> Status: **concept + validated pipeline**. STT + translation + TTS are measured and run far faster than real time; speaker-aware multi-voice dubbing and A/V sync are the active work.

---

## Why another one?

Most existing player-side translators (see [Prior art](#prior-art)) run Whisper **locally inside the player** and produce **subtitles only**. `movie-translator` is different on purpose:

- **Speech-to-speech**, not subtitles — you *hear* the translation. Subtitles are optional.
- **Multi-voice** — speaker diarization assigns a distinct voice to each character.
- **Offloaded to a dedicated GPU inference server** over a tiny HTTP API, so the player machine stays light and any player works.
- **Uses the best available source of truth** — if the file already ships an accurate subtitle track, use *that* as the translation (perfect wording + timing); otherwise fall back to STT + machine translation.

---

## Concept / Architecture

```
                        ┌──────────────────────────────────────────────┐
                        │            GPU inference server               │
   audio (16 kHz PCM)   │   /stt       faster-whisper (medium, int8)    │
  ───────────────────►  │   /translate NLLB-200                         │
                        │   /tts       Piper (multi-speaker)            │
   ◄───────────────────  │   + speaker embeddings (Resemblyzer)         │
   German audio (voices) └──────────────────────────────────────────────┘
            ▲
            │  HTTP (LAN)
┌───────────┴───────────────────────────────────────────────┐
│ Orchestrator (runs next to the source, player-agnostic)    │
│  ffmpeg → segment → [subs OR stt] → translate → diarize     │
│  → per-speaker TTS → place on timeline → mux/play           │
└────────────────────────────────────────────────────────────┘
```

| Component | Model | Purpose |
|---|---|---|
| STT | faster-whisper `medium`, CUDA int8, `word_timestamps=True` | speech → text (+ timestamps) |
| Translation | NLLB-200-distilled-600M | text → text |
| TTS | Piper (multi-speaker, e.g. `de_DE-mls`) | text → speech, selectable voice |
| Diarization | Resemblyzer d-vectors + clustering | who speaks when → voice assignment |

### Modes

- **Batch (files)** — process the whole title, lay each TTS clip on a silent track anchored to source timestamps, **mux** it back as an alternative audio track. Perfect sync, zero lag, plays anywhere.
- **Live (streams / TV)** — VAD-segmented streaming with a small buffer (~6–8 s). Laggier but usable for news/live.

### Translation source: reuse existing subtitles

Many releases already ship a **professionally translated subtitle track** with exact timings. When present, the orchestrator uses **that text (and its timestamps)** as the dub source — better wording than machine translation and perfect timing — and only needs **diarization + TTS**. STT + NLLB is the fallback for content without target-language subtitles.

### Voices & speaker diarization

To avoid a single monotone narrator, the pipeline detects **speaker turns** and gives each speaker a **distinct voice**:

- **Lightweight, no gated models/tokens:** slice each line's audio, compute a **Resemblyzer** speaker embedding, and cluster (agglomerative, cosine). Optional upgrade: `pyannote.audio` for higher-quality diarization.
- **Voice bank from one model:** a multi-speaker Piper model such as **`de_DE-mls` exposes 236 speaker IDs** — pick one per cluster to get many clearly-different voices from a single model (plus separate voices like a neutral and an *emotional* Thorsten).

---

## Measured performance

Reference GPU: **NVIDIA Tesla P4 (8 GB), driver 580.x, 75 W cap.** Real numbers, English → German.

| Stage | Model | Speed |
|---|---|---|
| STT (180 s clip) | Whisper medium (int8) | 6.0 s → **RTF 0.033** |
| Translation | NLLB-200 | ~0.4–0.5 s / sentence |
| TTS | Piper | 0.08 s → 2.9 s speech (**RTF ~0.03**) |
| Diarization (70 lines / 5 min) | Resemblyzer d-vectors + clustering | **~8.6 s** |
| **End-to-end** (STT + sentence-wise MT, 180 s) | | **11.2 s → RTF 0.062** |

→ **~16× faster than real time** on a modest 8 GB card. Compute is *not* the bottleneck.

### GPU footprint & load

The **entire** speech-to-speech stack (STT + MT + TTS, all resident) fits in one process:

| Component | Model | VRAM |
|---|---|---|
| STT | Whisper `medium` (int8) | ~1.0 GB |
| Translation | NLLB-200-distilled-600M | 2.35 GB |
| TTS | Piper (multi-voice) | small |
| **Full stack** | | **≈ 3.45 GB** |
| **Free on an 8 GB card** | | **≈ 4.14 GB** |

| Metric | Idle | Under load |
|---|---|---|
| GPU utilization | 0 % | **98–99 %** (STT bursts) |
| Power draw | ~26 W | ~50 W (of 75 W cap) |
| Temperature | ~77 °C | ~84–88 °C |
| VRAM used / total | 3457 / 7680 MiB | ~3540 / 7680 MiB |

**Takeaway:** runs on a cheap, low-power 8 GB inference card with ~4 GB to spare — enough to co-host a small LLM or share the card with other workloads (with scheduling).

---

## The hard part: synchronization

Speech-to-speech is a **timing** problem, not a throughput one:

1. **Timestamps** — anchor each translated line to *when it was said* (from subtitles or Whisper word timestamps).
2. **Length mismatch** — the translation is usually a different duration than the original line. Strategies: source-anchored placement, optional **TTS time-stretch** (`atempo`/rubberband) to fit the slot, sentence-merging.
3. **Live buffering** — trade latency vs. stability with a fixed delay window.

---

## Prior art

Others who have attempted in-player transcription/translation (mostly **subtitles** and/or **local** Whisper):

- **[voidrlm/vlc-ai-subs](https://github.com/voidrlm/vlc-ai-subs)** — VLC plugin, Whisper, real-time OSD or SRT, translation. Closest existing effort.
- **[Muazzam-Shah/RealTime_VLC_Whisper_Subtitler](https://github.com/Muazzam-Shah/RealTime_VLC_Whisper_Subtitler)** — Python + ffmpeg + python-vlc, live audio-segment → SRT.
- **[luukhd2/VLC-player-with-generated-captions](https://github.com/luukhd2/VLC-player-with-generated-captions)** — Python player, Whisper + googletrans, 100+ languages.
- **[nopium/vlc-trans-lua](https://github.com/nopium/vlc-trans-lua)** — VLC Lua extension that translates *existing* subtitles live (no STT).
- **[KazKozDev/live-translation](https://github.com/KazKozDev/live-translation)** — local, real-time system-audio captioner + translator with a glass overlay (not VLC-bound).
- **VLC 4.0** — VideoLAN is adding **built-in** offline AI subtitles + real-time translation (demoed at CES 2025, Whisper-based, local). See [gHacks](https://www.ghacks.net/2025/01/13/vlc-to-add-support-for-offline-ai-subtitles-and-translations/).

**How `movie-translator` differs:** dedicated **remote GPU** inference (not player-CPU), **speech-to-speech** output with **per-speaker voices** (not just subtitles), a **subtitle-reuse** path for professional-quality wording, and a **batch-dub** path that produces a perfectly-synced alternative audio track playable anywhere.

---

## Usage

Three entry points — see **[USAGE.md](USAGE.md)** for full options, paths and voice names:

- **`subtitle_only.py`** — subtitles only (transcribe → translate → embed a soft/burned track), no dubbing. Reuses faster-whisper + NLLB, no token.
- **`dub_film.sh`** — full multi-voice speech-to-speech dub (pyvideotrans: Whisper + token-free diarization + Edge-TTS). Runs on the GPU host, pauses/restarts other GPU workloads (`trap`), OOM fallback `medium`→`small`.
- **`dub_notebook.sh`** — run from the notebook: upload the film → dub on the GPU host → download the German multi-voice result. The original film may stay on the notebook.

## Roadmap

- [x] Inference server: `/stt` + `/translate` + `/tts` (faster-whisper + NLLB-200 + Piper).
- [x] Validate end-to-end pipeline & performance (~16× real time on a Tesla P4).
- [x] Batch dub proof-of-concept (file → target-language audio track → mux → play).
- [x] Speaker diarization (Resemblyzer d-vectors + clustering) → multi-voice.
- [ ] Expose Whisper **timestamps** from `/stt` (non-breaking).
- [ ] Sync polish: source-anchored placement + TTS time-stretch.
- [ ] Subtitle-reuse path as first-class translation source.
- [ ] **Live** mode: VAD streaming + buffer for TV/streams.
- [ ] GPU scheduling (share one card with other workloads).
- [x] **Subtitle-only mode** (`subtitle_only.py`): transcribe → translate → embed a soft or burned target-language subtitle track, no dubbing. Reuses faster-whisper + NLLB, no token.

---

## License

TBD.
