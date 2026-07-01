#!/bin/bash
# movie-translator — GPU-host dubbing chain (run ON the GPU host).
#
# Frees the GPU by pausing other GPU workloads (camera AI, inference server),
# dubs a film EN->DE with pyvideotrans (multi-voice via speaker diarization),
# then ALWAYS restarts those services (trap on EXIT — even on error/abort).
# OOM fallback: if the GPU runs out of memory, retries with a smaller Whisper model.
#
# Usage:
#   dub_film.sh <film.mkv|.mp4> [voice_display_name]
#
#   voice_display_name : an Edge-TTS German voice *display name* used as the base
#                        voice, e.g. "Katja(Female/DE)", "Killian(Male/DE)",
#                        "Conrad(Male/DE)". With diarization ON, every detected
#                        speaker is auto-assigned a distinct German voice
#                        (round-robin over the ~10 de voices).
#
# Environment:
#   SUDO_PW    sudo password on the GPU host                 (default: 123456)
#   SERVICES   services to pause during the render           (default: "cam1-ai cam2-ai inference-server")
#
# Output:  <pyvideotrans>/output/<name>-<ext>/<name>.mp4
#
# Paths (this deployment):
#   pyvideotrans : /home/gh/python/pyvideotrans   (its own uv .venv, torch cu128)
#   uv           : /home/gh/.uvenv/bin/uv
set -u
FILM="${1:?Usage: dub_film.sh <film> [voice_display_name]}"
VOICE="${2:-Katja(Female/DE)}"
PW="${SUDO_PW:-123456}"
SERVICES="${SERVICES:-cam1-ai cam2-ai inference-server}"
PVT=/home/gh/python/pyvideotrans
UV=/home/gh/.uvenv/bin/uv

start_services(){ echo "[svc] restart: $SERVICES"; echo "$PW" | sudo -S -p '' systemctl start $SERVICES 2>/dev/null; sleep 2; echo "  status: $(systemctl is-active $SERVICES 2>/dev/null | paste -sd' ')"; }
trap start_services EXIT   # services come back no matter how we exit

echo "[1/3] stop GPU services: $SERVICES"
echo "$PW" | sudo -S -p '' systemctl stop $SERVICES 2>/dev/null; sleep 3
nvidia-smi --query-gpu=memory.used,memory.free --format=csv,noheader 2>/dev/null

render(){  # $1 = whisper model name
  cd "$PVT" || return 2
  "$UV" run python cli.py --task vtv --name "$FILM" \
    --source_language_code en --target_language_code de \
    --recogn_type 0 --model_name "$1" \
    --translate_type 0 \
    --enable_diariz --nums_diariz -1 \
    --tts_type 0 --voice_role "$VOICE" \
    --voice_autorate --align_sub_audio --cuda 2>&1 \
    | tee /tmp/dub_render.log | grep -viE "warnings.warn|Deprecation|FutureWarning"
  return "${PIPESTATUS[0]}"
}

echo "[2/3] render EN->DE multi-voice: $(basename "$FILM")  (base voice: $VOICE)"
t0=$(date +%s)
render medium; RC=$?
if grep -qiE "out of memory|CUDA failed" /tmp/dub_render.log; then
  echo "  !! GPU OOM -> fallback: Whisper model=small"
  render small; RC=$?
fi
echo "  render exit=$RC, duration $(( $(date +%s)-t0 ))s"

NAME=$(basename "$FILM"); STEM="${NAME%.*}"
OUT="$PVT/output/${NAME//./-}/${STEM}.mp4"
[ -f "$OUT" ] || OUT=$(find "$PVT/output" -iname "*.mp4" -newermt "-6 hours" 2>/dev/null | sort | tail -1)
echo "OUTPUT: ${OUT:-<none>}"
