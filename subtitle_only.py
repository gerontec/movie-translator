#!/usr/bin/env python3
"""
subtitle_only.py — generate target-language subtitles for a video and embed them.

No dubbing: just transcribe (faster-whisper, local GPU) → translate (NLLB via the
inference server's /translate endpoint) → build an SRT with real timestamps →
embed into the video as a soft subtitle track (default) or burned-in.

Reuses the stable inference stack (faster-whisper + NLLB). No HuggingFace token.

Usage:
    subtitle_only.py INPUT.mkv OUTPUT.mp4 [--dst de] [--src en] [--model medium]
                     [--burn] [--infer http://[::1]:9095]

    # soft German subtitle track (selectable/toggleable in any player):
    subtitle_only.py movie.mkv movie.de.mp4 --dst de
    # burned-in (hardcoded) subtitles:
    subtitle_only.py movie.mkv movie.de.mp4 --dst de --burn
"""
import os, sys, json, time, subprocess, argparse, urllib.request
from faster_whisper import WhisperModel


def fmt(t: float) -> str:
    h = int(t // 3600); m = int(t % 3600 // 60); s = int(t % 60)
    ms = int(round((t - int(t)) * 1000))
    if ms >= 1000:
        ms = 0; s += 1
    return f"{h:02d}:{m:02d}:{s:02d},{ms:03d}"


def translate(text: str, infer: str, src: str, dst: str) -> str:
    body = json.dumps({"text": text, "from": src, "to": dst}).encode()
    req = urllib.request.Request(infer + "/translate", data=body,
                                 headers={"Content-Type": "application/json"})
    try:
        return json.loads(urllib.request.urlopen(req, timeout=60).read()).get("result", text)
    except Exception as e:
        print(f"  [translate warn] {e}", file=sys.stderr)
        return text


def main():
    ap = argparse.ArgumentParser(description="Generate + embed target-language subtitles (no dubbing).")
    ap.add_argument("input"); ap.add_argument("output")
    ap.add_argument("--src", default="en"); ap.add_argument("--dst", default="de")
    ap.add_argument("--model", default="medium")
    ap.add_argument("--infer", default="http://[::1]:9095")
    ap.add_argument("--burn", action="store_true", help="burn subtitles into the video instead of a soft track")
    a = ap.parse_args()

    audio = "/tmp/_subonly_audio.wav"
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-i", a.input, "-vn",
                    "-ac", "1", "-ar", "16000", audio], check=True)

    t0 = time.time()
    model = WhisperModel(a.model, device="cuda", compute_type="int8")
    segs, info = model.transcribe(audio, language=a.src, beam_size=1, vad_filter=True)
    lines = []; n = 0
    for s in segs:
        txt = s.text.strip()
        if not txt:
            continue
        de = translate(txt, a.infer, a.src, a.dst)
        n += 1
        lines.append(f"{n}\n{fmt(s.start)} --> {fmt(s.end)}\n{de}\n")
        if n % 100 == 0:
            print(f"  {n} subs, {s.end:.0f}s of film, {time.time()-t0:.0f}s elapsed", flush=True)
    srt = os.path.splitext(a.output)[0] + f".{a.dst}.srt"
    open(srt, "w", encoding="utf-8").write("\n".join(lines) + "\n")
    print(f"{n} subtitles in {time.time()-t0:.0f}s -> {srt}")

    if a.burn:
        subprocess.run(["ffmpeg", "-y", "-v", "error", "-i", a.input,
                        "-vf", f"subtitles={srt}:force_style='FontSize=22,Outline=1'",
                        "-c:a", "copy", a.output], check=True)
    else:
        subprocess.run(["ffmpeg", "-y", "-v", "error", "-i", a.input, "-i", srt,
                        "-map", "0", "-map", "1", "-c", "copy", "-c:s", "mov_text",
                        "-metadata:s:s:0", f"language={a.dst}",
                        "-disposition:s:0", "default", a.output], check=True)
    print(f"Done -> {a.output}")


if __name__ == "__main__":
    main()
