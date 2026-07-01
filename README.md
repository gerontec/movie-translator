# movie-translator

**Self-hosted, real-time *speech-to-speech* translation for movies and live TV — powered by your own GPU.**

Watch foreign-language content dubbed into your language **live**, **without relying on subtitles**: the original speech is transcribed, translated, and re-spoken in your language, played in place of (or over) the original audio. Player-agnostic.

> Status: **concept + validated pipeline**. The core inference pipeline is measured and works far faster than real time (see [Measured performance](#measured-performance)); the orchestration/sync layer is the active work.

---

## Why another one?

Most existing player-side translators (see [Prior art](#prior-art)) do one or both of:

- run Whisper **locally inside the player** (CPU/iGPU bound, competes with playback), and
- produce **subtitles only**.

`movie-translator` is different on purpose:

- **Speech-to-speech**, not subtitles — you *hear* the translation. Subtitles are optional.
- **Offloaded to a dedicated GPU inference server** over a tiny HTTP API, so the player machine stays light and any player works.
- **Two operating modes**: perfectly-synced **batch dubbing** for files, and **buffered live** dubbing for streams/TV.

---

## Concept / Architecture

```
                        ┌──────────────────────────────────────────────┐
                        │            GPU inference server               │
   audio (16 kHz PCM)   │   /stt    faster-whisper (medium, int8)  STT  │
  ───────────────────►  │   /translate   NLLB-200            translation│
                        │   /tts    Piper                           TTS │
   ◄───────────────────  │   returns text + word timestamps / WAV       │
       German audio      └──────────────────────────────────────────────┘
            ▲
            │  HTTP (LAN)
┌───────────┴───────────────────────────────────────────────┐
│ Orchestrator (runs next to the source, player-agnostic)    │
│  ffmpeg → segment (VAD) → /stt → /translate → /tts          │
│  → place each clip on a timeline → mux (batch) / play (live)│
└────────────────────────────────────────────────────────────┘
```

**Inference server** — three tiny stateless endpoints on the GPU box:

| Endpoint | Model | Purpose |
|---|---|---|
| `POST /stt?lang=xx` (raw PCM) | faster-whisper `medium`, CUDA int8, `word_timestamps=True` | speech → text (+ timestamps) |
| `POST /translate` `{text,from,to}` | NLLB-200 | text → text |
| `POST /tts` `{text,lang}` | Piper | text → WAV |

**Orchestrator** — pulls audio with `ffmpeg`, drives the three endpoints, and assembles a target-language audio track. Deliberately decoupled so the player is irrelevant (mpv, VLC, Kodi, a muxed file, …).

### Modes

- **Batch (files)** — transcribe the whole title, translate, synthesize, and lay each TTS clip on a silent track anchored to the **source timestamps**, then **mux** it back as an alternative audio track. Result: perfect sync, zero lag, plays in any player. Recommended for comfort.
- **Live (streams / TV)** — VAD-segmented streaming with a small buffer (~6–8 s). Inherently laggy but usable for news/live content.

---

## Measured performance

Reference GPU: **NVIDIA Tesla P4 (8 GB)** — a modest, cheap inference card. Real numbers from a 180 s movie clip (English → German):

| Stage | Model | Speed | Real-time factor |
|---|---|---|---|
| STT | Whisper medium (int8) | 6.0 s for 180 s audio | **0.033** |
| Translation | NLLB-200 | ~0.4–0.5 s / sentence | — |
| TTS | Piper | 0.08 s → 2.9 s of speech | **~0.03** |
| **End-to-end** | STT + sentence-wise MT | **11.2 s for 180 s** | **0.062** |

→ **~16× faster than real time** on an 8 GB card. Compute is *not* the bottleneck — even a single modest GPU has huge headroom. Translation quality (NLLB) landed very close to professional subtitles on the test clip.

### GPU footprint

Reference card: **NVIDIA Tesla P4 — 7680 MiB (8 GB), driver 580.x, 75 W power cap.**

The **entire** speech-to-speech stack (STT + MT + TTS, all models resident) fits in one process:

| Component | Model | VRAM |
|---|---|---|
| STT | Whisper `medium` (int8) | ~1.0 GB |
| Translation | NLLB-200-distilled-600M | 2.35 GB |
| TTS | Piper (multi-voice) | small |
| **Full stack** | | **≈ 3.45 GB** |
| **Free on an 8 GB card** | | **≈ 4.14 GB** |

Runtime telemetry (measured):

| Metric | Idle | During STT |
|---|---|---|
| GPU utilization | 0 % | **98 %** (bursts) |
| Power draw | ~26 W | ~50 W (of 75 W cap) |
| Temperature | ~77 °C | ~84 °C |
| VRAM used / total | 3457 / 7680 MiB | ~3536 / 7680 MiB |
| Single STT call | — | ~1.25 s |

**Takeaway:** the whole pipeline runs on a cheap, low-power 8 GB inference card and still leaves ~4 GB free — enough to co-host a small LLM or share the card with other workloads (with scheduling).

---

## The hard part: synchronization

Speech-to-speech dubbing is not a throughput problem, it's a **timing** problem:

1. **Timestamps** — Whisper already computes word/segment timestamps; the pipeline must expose and use them to anchor each translated clip to *when it was said*.
2. **Length mismatch** — the translation is usually a *different duration* than the original line (German is often longer than English). Strategies:
   - anchor each clip to its source start time (accept small gaps/overlaps),
   - optional time-stretch (tempo change) of the TTS to fit the slot,
   - sentence-merging / pause-aware segmentation.
3. **Live buffering** — trade latency vs. stability with a fixed delay window.

---

## Prior art

Others who have attempted in-player transcription/translation (mostly **subtitles** and/or **local** Whisper):

- **[voidrlm/vlc-ai-subs](https://github.com/voidrlm/vlc-ai-subs)** — VLC plugin, Whisper, real-time OSD or SRT, translation. Closest existing effort.
- **[Muazzam-Shah/RealTime_VLC_Whisper_Subtitler](https://github.com/Muazzam-Shah/RealTime_VLC_Whisper_Subtitler)** — Python + ffmpeg + python-vlc, live audio-segment → SRT.
- **[luukhd2/VLC-player-with-generated-captions](https://github.com/luukhd2/VLC-player-with-generated-captions)** — Python player, Whisper + googletrans, 100+ languages.
- **[nopium/vlc-trans-lua](https://github.com/nopium/vlc-trans-lua)** — VLC Lua extension that translates *existing* subtitles live (no STT).
- **[KazKozDev/live-translation](https://github.com/KazKozDev/live-translation)** — local, real-time system-audio captioner + translator with a glass overlay (not VLC-bound).
- **VLC 4.0** — VideoLAN is adding **built-in** offline AI subtitles + real-time translation (demoed at CES 2025, Whisper-based, local). See coverage: [gHacks](https://www.ghacks.net/2025/01/13/vlc-to-add-support-for-offline-ai-subtitles-and-translations/).

**How `movie-translator` differs:** dedicated **remote GPU** inference (not player-CPU), **speech-to-speech** output (not just subtitles), and a **batch-dub** path that produces a perfectly-synced alternative audio track playable anywhere.

---

## Roadmap

- [ ] Expose Whisper **timestamps** from the inference server (`/stt` → text + segment times), non-breaking.
- [ ] **Batch dubber**: file → target-language audio track → mux → play (reference: full-length movie).
- [ ] Sync strategies: source-anchored placement, optional TTS time-stretch.
- [ ] **Live** mode: VAD streaming + buffer for TV/streams.
- [ ] GPU scheduling (share a single card with other workloads).
- [ ] Optional subtitle output alongside audio.

---

## License

TBD.
