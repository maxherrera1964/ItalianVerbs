#!/bin/bash
# Render an audio script exported from italianverbs.html into m4a files.
# Lives in the same folder as italianverbs.html — italianverbs.html's "Copy
# command" button (Deck settings > Export audio script) builds the exact
# command to paste, using that co-location to find this script.
#
# Every io (first-person) line in the export is followed by its English
# translation, on its own line marked with a leading "¶EN¶ ". Each language
# is rendered with its own separate `say -v` call — the voice always goes in
# as a real command-line argument, never as text inside a bracketed command,
# so a compound voice name like "Paola (Enhanced)" can't get half-parsed and
# end up spoken aloud instead of acted on. The pieces are stitched back
# together with ffmpeg afterwards.
#
#   ./render-audio.sh ~/Downloads/audio-script-12verbs-2s.txt
#   ./render-audio.sh audio-script.txt "Luca (Enhanced)" "Alex"   # bare filename -> looked up in ~/Downloads
#
# Produces, next to this script (and so next to italianverbs.html too):
#   <name>/per-verbo-tempo/essere/07_accadere/01_Presente-indicativo.m4a
#   <name>/per-verbo-tempo/avere/...
#                           one file per verb and tense: a folder per verb
#                           (numbered in selection order) inside essere/ or
#                           avere/ by its auxiliary, tenses numbered in export
#                           order. A verb whose auxiliary can't be told goes
#                           straight under per-verbo-tempo/. An older script
#                           with no tense announcements gives one
#                           01_Tutti-i-tempi.m4a per verb.
#
# Requires: say, afconvert (both ship with macOS), ffmpeg (brew install ffmpeg).

set -euo pipefail

# Homebrew's folders aren't always on PATH when this is launched by
# double-clicking Crea_audio.command — add them so an installed ffmpeg is found.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

SCRIPT_FILE="${1:-}"
VOICE="${2:-Paola (Enhanced)}"
EN_VOICE="${3:-Samantha}"
BITRATE=64000

if [ -z "$SCRIPT_FILE" ] || [ ! -f "$SCRIPT_FILE" ]; then
  # A bare filename (no "/") that doesn't exist where we are: try the
  # browser's default Downloads folder before giving up — this is the
  # common case when the copy-paste command from the html couldn't
  # detect your actual download location.
  if [ -n "$SCRIPT_FILE" ] && [[ "$SCRIPT_FILE" != */* ]] && [ -f "$HOME/Downloads/$SCRIPT_FILE" ]; then
    SCRIPT_FILE="$HOME/Downloads/$SCRIPT_FILE"
  fi
fi

if [ -z "$SCRIPT_FILE" ] || [ ! -f "$SCRIPT_FILE" ]; then
  echo "usage: $(basename "$0") <exported-script.txt> [Italian voice] [English voice]" >&2
  echo >&2
  echo "Italian voices installed on this Mac:" >&2
  say -v '?' | grep it_IT | grep -viE "eddy|flo|grandma|grandpa|reed|rocko|sandy|shelley" | sed 's/^/  /' >&2
  exit 1
fi

if ! say -v '?' | grep -qF "$VOICE"; then
  echo "error: voice '$VOICE' is not installed." >&2
  echo "Install more in System Settings > Accessibility > Spoken Content > Manage Voices." >&2
  exit 1
fi

if ! say -v '?' | grep -qF "$EN_VOICE"; then
  echo "error: English voice '$EN_VOICE' is not installed." >&2
  echo "Install more in System Settings > Accessibility > Spoken Content > Manage Voices." >&2
  exit 1
fi

command -v ffmpeg >/dev/null || { echo "error: ffmpeg not found (brew install ffmpeg)" >&2; exit 1; }

HERE="$(cd "$(dirname "$0")" && pwd)"
NAME="$(basename "$SCRIPT_FILE" .txt)"
OUT="$HERE/$NAME"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

rm -rf "$OUT"
mkdir -p "$OUT/per-verbo-tempo" "$WORK/parts" "$WORK/segs" "$WORK/segaiff" "$WORK/aiff" "$WORK/maps"

# Pass 1 — split on verb-announcement lines. Two formats are accepted:
#   old: "[[slnc NNNN]] <infinitive>. [[slnc 1000]]"
#   new: "[[slnc NNNN]] [[rate -40]] <Tense>. [[rate +40]] [[slnc 700]] <infinitive>. [[slnc 1000]]"
# The infinitive is everything after the last "]] " and before ". [[slnc 1000]]"
# — it can be several words (rendersi conto, legarsela al dito). In the new
# format every tense block repeats the announcement, so a new file is started
# only when the infinitive changes — one file per verb, all its tenses inside.
# Spaces become hyphens in the file name: 07_rendersi-conto.m4a.
awk -v dir="$WORK/parts" '
  /^\[\[slnc [0-9]+\]\] .*[a-zà-ù]+\. \[\[slnc 1000\]\]$/ {
    line = $0; sub(/\. \[\[slnc 1000\]\]$/, "", line)
    sub(/^.*\]\] /, "", line); verb = line
    if (verb != last) {
      if (file) close(file)
      fname = verb; gsub(/[ \/]+/, "-", fname)
      file = sprintf("%s/%02d_%s.txt", dir, n++, fname); last = verb
    }
  }
  # "¶AUX¶ essere" / "¶AUX¶ avere" (written by the export) is never spoken:
  # it goes into a side file next to the verb'"'"'s part so the verb can be filed
  # under per-verbo-tempo/essere or per-verbo-tempo/avere.
  /^¶AUX¶ / { if (file) { af = file ".aux"; print $2 > af; close(af) } next }
  file && NF { print > file }
' "$SCRIPT_FILE"

COUNT=$(ls "$WORK/parts" | grep -c '\.txt$' || true)
[ "$COUNT" -gt 0 ] || { echo "error: no verbs found — is this an exported script?" >&2; exit 1; }
echo "Rendering $COUNT verb(s) with '$VOICE' (English lines: '$EN_VOICE')…"

# A real script file, not an inline one-liner — cramming an awk program inside
# a bash -c string inside an xargs call gets the quoting wrong sooner or
# later. This one splits a single verb's file into alternating Italian/
# English segments, voices each separately, then stitches them back into
# that verb's own per-tense files in per-verbo-tempo/.
cat > "$WORK/render_one.sh" << 'HELPER'
#!/bin/bash
set -euo pipefail
f="$1"
b="$(basename "$f" .txt)"

# Which auxiliary? The export's ¶AUX¶ tag if there is one; otherwise (older
# scripts) read it off the conjugation lines themselves — the first auxiliary
# form that is followed by another word (the participle): "io sarò andato",
# "me la sono presa", "ce l'avrò fatta". A bare "io sono." / "io ho." is the
# verb itself in a simple tense and doesn't count.
aux=""
[ -f "$f.aux" ] && aux="$(head -1 "$f.aux")"
if [ -z "$aux" ]; then
  aux="$(awk -v q="'" '
    BEGIN {
      split("sono sei è siamo siete ero eri era eravamo eravate erano fui fosti fu fummo foste furono sarò sarai sarà saremo sarete saranno sia siate siano fossi fosse fossimo fossero sarei saresti sarebbe saremmo sareste sarebbero", E, " ")
      for (k in E) ess[E[k]] = 1
      split("ho hai ha abbiamo avete hanno avevo avevi aveva avevamo avevate avevano ebbi avesti ebbe avemmo aveste ebbero avrò avrai avrà avremo avrete avranno abbia abbiate abbiano avessi avesse avessimo avessero avrei avresti avrebbe avremmo avreste avrebbero", A, " ")
      for (k in A) av[A[k]] = 1
    }
    /^¶EN¶ / { next }
    /\[\[slnc 500\]\]/ {
      s = $0; sub(/ \[\[slnc 500\]\].*/, "", s)
      gsub(/[.!?,]/, "", s); gsub(q, " ", s); gsub("’", " ", s)
      n = split(s, w, " ")
      for (i = 1; i < n; i++) {
        if (w[i] in ess) { ne++; break }
        if (w[i] in av)  { na++; break }
      }
    }
    END { if (ne > na) print "essere"; else if (na > ne) print "avere" }
  ' "$f")"
fi
case "$aux" in
  essere|avere) tdest="$RA_OUT/per-verbo-tempo/$aux/$b" ;;
  *)            tdest="$RA_OUT/per-verbo-tempo/$b"; aux="?" ;;
esac

# Pass 2 — split this verb into alternating language segments. Every line
# starting with "¶EN¶ " is a standalone English sentence; everything else
# accumulates as Italian until the next one (or end of file).
# Each tense announcement ("[[rate -40]] Imperfetto. [[rate +40]] ...")
# starts a new tense: its number and name go to maps/<verb>.tenses, and every
# segment's tense number goes to maps/<verb>.segmap, so the tenses can be cut
# out into their own files afterwards. (Older scripts have no tense
# announcements: then no .tenses file is written and only the per-verb file
# is made.)
map="$RA_WORK/maps/$b.segmap"
tl="$RA_WORK/maps/$b.tenses"
awk -v outdir="$RA_WORK/segs" -v base="$b" -v map="$map" -v tl="$tl" '
  BEGIN { seg = 0; lang = "it"; buf = ""; t = 0 }
  function flush() {
    if (buf != "") {
      fname = sprintf("%s/%s__%03d.%s.txt", outdir, base, seg, lang)
      print buf > fname
      close(fname)
      printf "%03d %d\n", seg, t > map
      seg++
      buf = ""
    }
  }
  /\[\[rate -40\]\] .*\. \[\[rate \+40\]\]/ {
    flush()
    name = $0
    sub(/^.*\[\[rate -40\]\] /, "", name)
    sub(/\. \[\[rate \+40\]\].*$/, "", name)
    t++
    printf "%d\t%s\n", t, name > tl
  }
  /^¶EN¶ / {
    flush()
    sub(/^¶EN¶ /, "")
    lang = "en"; buf = $0
    flush()
    lang = "it"
    next
  }
  { buf = buf $0 "\n" }
  END { flush(); close(map); if (t) close(tl) }
' "$f"

# Voice each segment on its own — the voice is always a real -v argument,
# never text inside [[ ]], so it can never get spoken instead of switched to.
for seg in "$RA_WORK/segs/${b}__"*.txt; do
  [ -e "$seg" ] || continue
  sb="$(basename "$seg" .txt)"
  case "$sb" in
    *.en) v="$RA_EN_VOICE" ;;
    *)    v="$RA_VOICE" ;;
  esac
  say -v "$v" -f "$seg" -o "$RA_WORK/segaiff/$sb.aiff" --file-format=AIFF
done

# Older scripts have no tense announcements: treat the whole verb as one
# "tense" so it still gets a file.
if [ ! -s "$tl" ]; then
  printf '1\tTutti i tempi\n' > "$tl"
  awk '{ print $1, 1 }' "$map" > "$map.tmp" && mv "$map.tmp" "$map"
fi

# One file per tense, stitched from this verb's voiced segments:
# per-verbo-tempo/<aux>/<NN_verb>/<TT_Tense-name>.m4a
nt=0
if [ -s "$tl" ]; then
  mkdir -p "$tdest"
  while IFS=$'\t' read -r t name; do
    tc="$RA_WORK/maps/$b.t$t.concat.txt"
    : > "$tc"
    for s in $(awk -v t="$t" '$2 == t { print $1 }' "$map"); do
      for a in "$RA_WORK/segaiff/${b}__$s."*.aiff; do
        [ -e "$a" ] && printf "file '%s'\n" "$a" >> "$tc"
      done
    done
    [ -s "$tc" ] || continue
    tn="$(printf '%s' "$name" | tr ' /' '--')"
    ffmpeg -nostdin -y -loglevel error -f concat -safe 0 -i "$tc" $RA_FLOOR "$RA_WORK/aiff/$b.t$t.aiff"
    afconvert -f m4af -d aac -s 2 -b "$RA_BITRATE" "$RA_WORK/aiff/$b.t$t.aiff" "$tdest/$(printf '%02d' "$t")_$tn.m4a" < /dev/null
    nt=$((nt + 1))
  done < "$tl"
fi
echo "  $b  ($aux, $nt tense file(s))"
HELPER
chmod +x "$WORK/render_one.sh"

# Values go through the environment: `xargs -I` caps the built command at 255
# chars, which long iCloud paths overrun.
# Noise floor: a very faint pink hiss (~-70 dB, inaudible) mixed under the
# every file so it never contains pure digital silence. Bluetooth headphones,
# AirPods and car stereos go to sleep during long stretches of exact silence
# and need ~0.5 s to wake — which swallowed the first word after each pause
# ("Passato prossimo" heard as just "prossimo"). amix halves each input, so
# volume=2 restores the speech to its original level.
RA_FLOOR='-f lavfi -i anoisesrc=color=pink:amplitude=0.002:sample_rate=22050 -filter_complex [0:a][1:a]amix=inputs=2:duration=first,volume=2'
export RA_FLOOR
export RA_VOICE="$VOICE" RA_EN_VOICE="$EN_VOICE" RA_WORK="$WORK" RA_BITRATE="$BITRATE" RA_OUT="$OUT"
find "$WORK/parts" -name '*.txt' -print0 | xargs -0 -P 6 -n 1 "$WORK/render_one.sh"

printf '\nDone — %s verb(s)\n' "$COUNT"
NE=$(find "$OUT/per-verbo-tempo/essere" -name '*.m4a' 2>/dev/null | wc -l | tr -d ' ')
NA=$(find "$OUT/per-verbo-tempo/avere"  -name '*.m4a' 2>/dev/null | wc -l | tr -d ' ')
NT=$(find "$OUT/per-verbo-tempo"        -name '*.m4a' | wc -l | tr -d ' ')
echo "  $OUT/per-verbo-tempo/essere/  ($NE files)"
echo "  $OUT/per-verbo-tempo/avere/   ($NA files)"
NU=$((NT - NE - NA))
[ "$NU" -gt 0 ] && echo "  $OUT/per-verbo-tempo/  ($NU files — auxiliary not shown in this script)"
true
