#!/bin/bash
# movie-translator — run FROM the notebook/laptop.
#
# Dub a film that lives on the notebook: uploads it to the GPU host, runs the
# dubbing chain (dub_film.sh) there, and downloads the finished German
# multi-voice video back to the notebook. The GPU host does the heavy lifting;
# the original film may stay on the notebook.
#
# Usage:
#   dub_notebook.sh <film-on-notebook> [voice_display_name]
#
# Environment:
#   DUB_HOST    ssh target of the GPU host          (default: gh@192.168.5.23)
#   DUB_OUTDIR  local output directory              (default: ~/Schreibtisch | ~/Desktop | ~)
#
# Result:  <DUB_OUTDIR>/<name>_DE_multivoice.mp4
set -u
FILM="${1:?Usage: dub_notebook.sh <film-on-notebook> [voice_display_name]}"
VOICE="${2:-Katja(Female/DE)}"
HOST="${DUB_HOST:-gh@192.168.5.23}"
SSH="ssh -o BatchMode=yes -o ConnectTimeout=10 $HOST"
REMOTE_IN="/tmp/$(basename "$FILM")"
OUTDIR="${DUB_OUTDIR:-$HOME/Schreibtisch}"; [ -d "$OUTDIR" ] || OUTDIR="$HOME/Desktop"; [ -d "$OUTDIR" ] || OUTDIR="$HOME"
STEM="$(basename "${FILM%.*}")"

echo "[1/4] upload film -> $HOST:$REMOTE_IN  ($(du -h "$FILM" | cut -f1))"
$SSH "cat > '$REMOTE_IN'" < "$FILM"

echo "[2/4] run chain on $HOST (pause GPU services -> render -> restart) ..."
$SSH "bash /home/gh/dub_film.sh '$REMOTE_IN' '$VOICE'"

echo "[3/4] locate + download result ..."
REMOTE_OUT=$($SSH "find /home/gh/python/pyvideotrans/output -iname '*.mp4' -newermt '-6 hours' | sort | tail -1")
if [ -n "$REMOTE_OUT" ]; then
  LOCAL_OUT="$OUTDIR/${STEM}_DE_multivoice.mp4"
  $SSH "cat '$REMOTE_OUT'" > "$LOCAL_OUT"
  echo "[4/4] done -> $LOCAL_OUT"
else
  echo "[4/4] no output found on $HOST"; exit 1
fi
