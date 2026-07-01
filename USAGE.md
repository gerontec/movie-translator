# Usage

Three entry points, from lightest to heaviest.

## Topology (reference deployment)

| Role | Host | Notes |
|---|---|---|
| Notebook | laptop | holds the original films; runs `dub_notebook.sh` |
| GPU host | `192.168.5.23` (`gh@`) | Tesla P4; runs the rendering; SSH-reachable from the notebook |
| pyvideotrans | `/home/gh/python/pyvideotrans` | own `uv` venv (torch cu128) |
| `uv` | `/home/gh/.uvenv/bin/uv` | dependency manager |
| inference server | `[::1]:9095` | faster-whisper + NLLB + Piper (used by `subtitle_only.py`) |
| GPU services paused during a render | `cam1-ai cam2-ai inference-server` | freed automatically, restored via `trap` |

The Tesla P4 has only 8 GB, so the dubbing chain **pauses the other GPU
workloads** (camera AI + inference server) for the render and **always restarts
them afterwards** (even on error/abort).

---

## 1. `subtitle_only.py` — subtitles, no dubbing

Transcribe → translate → embed a target-language subtitle track. Reuses the
inference server (faster-whisper + NLLB). No HuggingFace token.

```bash
# soft (selectable) German subtitle track:
python subtitle_only.py movie.mkv movie.de.mp4 --dst de
# burned-in (hardcoded) subtitles:
python subtitle_only.py movie.mkv movie.de.mp4 --dst de --burn
```

| Option | Default | Meaning |
|---|---|---|
| `input` / `output` | — | source video / result video |
| `--dst` | `de` | target language |
| `--src` | `en` | source language |
| `--model` | `medium` | faster-whisper model |
| `--infer` | `http://[::1]:9095` | inference server (NLLB `/translate`) |
| `--burn` | off | burn subtitles into the picture instead of a soft track |

Output also writes the sidecar `OUTPUT.<dst>.srt`.

---

## 2. `dub_film.sh` — full speech-to-speech dub (run ON the GPU host)

Multi-voice EN→DE dub via pyvideotrans (Whisper STT + token-free speaker
diarization + Edge-TTS, one distinct German voice per detected speaker).
Pauses/restarts the GPU services and has an OOM fallback (`medium` → `small`).

```bash
# on the GPU host:
bash /home/gh/dub_film.sh /path/film.mkv
bash /home/gh/dub_film.sh /path/film.mkv "Killian(Male/DE)"
```

| Arg / Env | Default | Meaning |
|---|---|---|
| `<film>` | — | input video on the GPU host |
| `[voice_display_name]` | `Katja(Female/DE)` | base Edge-TTS **display name** (e.g. `Conrad(Male/DE)`); per-speaker voices auto-assigned |
| `SUDO_PW` | `123456` | sudo password on the GPU host |
| `SERVICES` | `cam1-ai cam2-ai inference-server` | services paused during the render |

Output: `/home/gh/python/pyvideotrans/output/<name>-<ext>/<name>.mp4`

---

## 3. `dub_notebook.sh` — dub a film that lives on the notebook

Wrapper that runs **from the notebook**: uploads the film to the GPU host, runs
`dub_film.sh` there, and downloads the finished dub back. The original film may
stay on the notebook.

```bash
# on the notebook:
bash dub_notebook.sh "~/Videos/film.mkv"
bash dub_notebook.sh "~/Videos/film.mkv" "Conrad(Male/DE)"
```

| Arg / Env | Default | Meaning |
|---|---|---|
| `<film-on-notebook>` | — | input video on the notebook |
| `[voice_display_name]` | `Katja(Female/DE)` | base German voice |
| `DUB_HOST` | `gh@192.168.5.23` | ssh target of the GPU host |
| `DUB_OUTDIR` | `~/Schreibtisch` \| `~/Desktop` \| `~` | where to place the result |

Result: `<DUB_OUTDIR>/<name>_DE_multivoice.mp4`

---

### Edge-TTS German voice display names

`Katja(Female/DE)`, `Killian(Male/DE)`, `Conrad(Male/DE)`, `Amala(Female/DE)`,
`Bernd(Male/DE)`, `Christoph(Male/DE)`, `Elke(Female/DE)`, `Kasper(Male/DE)`,
`Klarissa(Female/DE)`, `SeraphinaMultilingual(Female/DE)`, plus AT/CH variants
(`Jonas(Male/AT)`, `Ingrid(Female/AT)`, `Jan(Male/CH)`, `Leni(Female/CH)`).
