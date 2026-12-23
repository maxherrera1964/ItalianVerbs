#!/bin/bash
# Render an audio script exported from italianverbs.html into m4a files.
# Lives in the same folder as italianverbs.html — italianverbs.html's "Copy
# command" button (Deck settings > Export audio script) builds the exact
# command to paste, using that co-location to find this script.
#
# Every io (first-person) line in the export is followed by its English
# translation, on its own line marked with a leading "¶EN¶ ". Each language
# is rendered separately with its own voice — the voice always goes in as a
# real argument, never as text inside a bracketed command, so a compound
# voice name like "Paola (Enhanced)" can't get half-parsed and end up spoken
# aloud instead of acted on. The pieces are stitched back together with
# ffmpeg afterwards.
#
#   ./render-audio.sh ~/Downloads/audio-script-12verbs-2s.txt
#   ./render-audio.sh audio-script.txt "Luca (Enhanced)" "Alex"   # bare filename -> looked up in ~/Downloads
#   ./render-audio.sh --benchmark audio-script.txt [voices]        # time speech settings, make no files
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
# Speed:
#   1. Speech cache. Every spoken piece (an Italian stretch, or one English
#      line) is kept in ~/Library/Caches/italianverbs-audio/<voice>/, named
#      by a hash of its exact text. A later run only speaks pieces whose text
#      or voice changed; everything else is reused. Delete that folder to
#      start fresh (it is safe to delete at any time).
#   2. A piece that appears several times in one run (the verb's English
#      meaning before every tense, say) is spoken once.
#   3. speak-helper.swift (next to this script) keeps each voice loaded and
#      speaks piece after piece, instead of starting `say` — and loading the
#      voice — once per piece. It is compiled once (needs Xcode's command
#      line tools: xcode-select --install) and checked against `say` at the
#      start of each run; if it can't be built, or its output doesn't match,
#      `say` is used as before. RA_NOHELPER=1 forces `say`.
#   4. Pieces are spoken RA_JOBS at a time (default: the Mac's performance
#      cores). Run with --benchmark to time several settings on your Mac,
#      then set RA_JOBS (in Crea_audio.command, or before the command) to
#      the fastest.
#
# Requires: say, afconvert (both ship with macOS), ffmpeg (brew install ffmpeg).

set -euo pipefail

# Homebrew's folders aren't always on PATH when this is launched by
# double-clicking Crea_audio.command — add them so an installed ffmpeg is found.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

BENCH=0
if [ "${1:-}" = "--benchmark" ]; then BENCH=1; shift; fi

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
  echo "usage: $(basename "$0") [--benchmark] <exported-script.txt> [Italian voice] [English voice]" >&2
  echo >&2
  echo "Italian voices installed on this Mac:" >&2
  say -v '?' | grep it_IT | grep -viE "eddy|flo|grandma|grandpa|reed|rocko|sandy|shelley" | sed 's/^/  /' >&2
  exit 1
fi

if ! say -v "?" | grep -F "$VOICE" > /dev/null; then
  echo "error: voice '$VOICE' is not installed." >&2
  echo "Install more in System Settings > Accessibility > Spoken Content > Manage Voices." >&2
  exit 1
fi

if ! say -v "?" | grep -F "$EN_VOICE" > /dev/null; then
  echo "error: English voice '$EN_VOICE' is not installed." >&2
  echo "Install more in System Settings > Accessibility > Spoken Content > Manage Voices." >&2
  exit 1
fi

command -v ffmpeg >/dev/null || { echo "error: ffmpeg not found (brew install ffmpeg)" >&2; exit 1; }

HERE="$(cd "$(dirname "$0")" && pwd)"
NAME="$(basename "$SCRIPT_FILE" .txt)"
OUT="$HERE/$NAME"
CACHE="${RA_CACHE:-$HOME/Library/Caches/italianverbs-audio}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# How many pieces to speak at once: RA_JOBS if set, else the performance
# cores (Apple silicon), else all cores, else 4.
JOBS="${RA_JOBS:-}"
if [ -z "$JOBS" ]; then
  JOBS="$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)"
fi
case "$JOBS" in ''|*[!0-9]*|0) JOBS=4 ;; esac

T_START=$(date +%s)
elapsed() { local s=$(( $(date +%s) - $1 )); printf '%dm %02ds' $((s/60)) $((s%60)); }

# Cache folders, one per voice (the voice name made filename-safe).
vtag() { printf '%s' "$1" | tr -c 'A-Za-z0-9' '_'; }
IT_DIR="$CACHE/$(vtag "$VOICE")"
EN_DIR="$CACHE/$(vtag "$EN_VOICE")"
mkdir -p "$IT_DIR" "$EN_DIR"

[ "$BENCH" = 1 ] || rm -rf "$OUT"
mkdir -p "$WORK/parts" "$WORK/segs" "$WORK/maps" "$WORK/synth" "$WORK/aiff"

# ---------------------------------------------------------------------------
# Pass 1 — split on verb-announcement lines. Two formats are accepted:
#   old: "[[slnc NNNN]] <infinitive>. [[slnc 1000]]"
#   new: "[[slnc NNNN]] [[rate -40]] <Tense>. [[rate +40]] [[slnc 700]] <infinitive>. [[slnc 1000]]"
# The infinitive is everything after the last "]] " and before ". [[slnc 1000]]"
# — it can be several words (rendersi conto, legarsela al dito). In the new
# format every tense block repeats the announcement, so a new part is started
# only when the infinitive changes — one part per verb; its tenses are split
# out later. Spaces become hyphens in the name: 07_rendersi-conto.
#
# Vocabulary scripts (italianvocabulary.html) open each word with a line
# "¶VOC¶ <word>" instead. It is never spoken; it starts a new part, and the
# .voc side file makes that part one flat file: <name>/07_braccio.m4a.
awk -v dir="$WORK/parts" '
  /^¶VOC¶ / {
    fname = $0; sub(/^¶VOC¶ /, "", fname); gsub(/[ \/]+/, "-", fname)
    if (file) close(file)
    file = sprintf("%s/%02d_%s.txt", dir, ++voc, fname)
    vf = file ".voc"; print fname > vf; close(vf); next
  }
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

# ---------------------------------------------------------------------------
# Pass 2 — for each verb: work out its auxiliary and split it into
# alternating Italian/English pieces, noting which tense each piece is in.
#   segs/<verb>__SSS.it.txt / .en.txt   the pieces, in order
#   maps/<verb>.segmap                  "SSS <tense number>" per piece
#   maps/<verb>.tenses                  "<tense number><TAB><tense name>"
#   maps/<verb>.dest                    the folder its tense files go in
#   maps/<verb>.aux                     essere / avere / ?
for f in "$WORK/parts/"*.txt; do
  b="$(basename "$f" .txt)"

  # Which auxiliary? The export's ¶AUX¶ tag if there is one; otherwise (older
  # scripts) read it off the conjugation lines themselves — the first
  # auxiliary form that is followed by another word (the participle): "io
  # sarò andato", "me la sono presa", "ce l'avrò fatta". A bare "io sono." /
  # "io ho." is the verb itself in a simple tense and doesn't count.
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
  [ -f "$f.voc" ] && { aux="vocabolario"; : > "$WORK/maps/$b.voc"; }
  case "$aux" in
    vocabolario)  dest="$OUT" ;;
    essere|avere) dest="$OUT/per-verbo-tempo/$aux/$b" ;;
    *)            dest="$OUT/per-verbo-tempo/$b"; aux="?" ;;
  esac
  printf '%s\n' "$dest" > "$WORK/maps/$b.dest"
  printf '%s\n' "$aux"  > "$WORK/maps/$b.aux"

  # Every line starting with "¶EN¶ " is a standalone English piece;
  # everything else accumulates as Italian until the next one (or the end).
  # Each tense announcement ("[[rate -40]] Imperfetto. [[rate +40]] ...")
  # starts a new tense and a new piece.
  map="$WORK/maps/$b.segmap"
  tl="$WORK/maps/$b.tenses"
  awk -v outdir="$WORK/segs" -v base="$b" -v map="$map" -v tl="$tl" '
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

  # Older scripts have no tense announcements: treat the whole verb as one
  # "tense" so it still gets a file.
  if [ ! -s "$tl" ]; then
    printf '1\tTutti i tempi\n' > "$tl"
    awk '{ print $1, 1 }' "$map" > "$map.tmp" && mv "$map.tmp" "$map"
  fi
done

# ---------------------------------------------------------------------------
# Pass 3 — name every piece by a hash of its text; its cache file is
# <voice folder>/<hash>.caf. Pieces already in the cache need no speaking;
# the rest are listed once each (identical pieces share one hash).
#   maps/<verb>.cache   "SSS <cache file>" per piece
#   jobs.it / jobs.en   "<text file><TAB><cache file>", one per new piece
(cd "$WORK/segs" && find . -name '*.txt' -print0 | xargs -0 shasum -a 1) \
  | awk '{ h = $1; sub(/^[^ ]+  \.\//, ""); print h "\t" $0 }' \
  | sort -t"$(printf '\t')" -k2,2 > "$WORK/hashes.tsv"
# (the "- -" line keeps awk's first-file test working when the cache is empty)
{ echo "- -"; ls "$IT_DIR" | sed 's/^/it /'; ls "$EN_DIR" | sed 's/^/en /'; } > "$WORK/have.txt"

awk -F'\t' -v segs="$WORK/segs" -v maps="$WORK/maps" -v itdir="$IT_DIR" -v endir="$EN_DIR" \
    -v jit="$WORK/jobs.it" -v jen="$WORK/jobs.en" -v stats="$WORK/stats" '
  FNR == NR { split($0, h, " "); have[h[1] " " h[2]] = 1; next }
  {
    hash = $1; name = $2                       # 07_accadere__003.it.txt
    lang = (name ~ /\.en\.txt$/) ? "en" : "it"
    dir = (lang == "en") ? endir : itdir
    cf = dir "/" hash ".caf"
    b = name; sub(/__[0-9]+\.(it|en)\.txt$/, "", b)
    s = name; sub(/^.*__/, "", s); sub(/\..*$/, "", s)
    if (b != lastb) { if (mf) close(mf); mf = maps "/" b ".cache"; lastb = b }
    print s, cf > mf
    total++
    if ((lang " " hash ".caf") in have) { cached++; next }
    if (cf in queued) { dup++; next }
    queued[cf] = 1; new++
    print segs "/" name "\t" cf > ((lang == "en") ? jen : jit)
  }
  END { printf "%d %d %d %d\n", total, cached + 0, dup + 0, new + 0 > stats }
' "$WORK/have.txt" "$WORK/hashes.tsv"
touch "$WORK/jobs.it" "$WORK/jobs.en"
read -r N_TOTAL N_CACHED N_DUP N_NEW < "$WORK/stats"

# ---------------------------------------------------------------------------
# The speech helper (idea 3): compile speak-helper.swift once per version of
# its source, then check it against `say` on a short sample before trusting
# it. Any problem → plain `say`, exactly as before.
HELPER=""
setup_helper() {
  [ "${RA_NOHELPER:-0}" = 1 ] && { echo "Speech helper: off (RA_NOHELPER=1) — using say."; return; }
  local src="$HERE/speak-helper.swift"
  [ -f "$src" ] || { echo "Speech helper: speak-helper.swift not found — using say."; return; }
  command -v swiftc >/dev/null 2>&1 || {
    echo "Speech helper: swiftc not found (xcode-select --install) — using say."; return; }
  local ver bin
  ver="$(shasum -a 1 "$src" | cut -c1-12)"
  bin="$CACHE/speak-helper-$ver"
  if [ ! -x "$bin" ]; then
    echo "Compiling the speech helper (one time)…"
    if ! swiftc -O -o "$bin.tmp" "$src" > "$WORK/swiftc.log" 2>&1; then
      echo "Speech helper: didn't compile (see below) — using say."; sed 's/^/  /' "$WORK/swiftc.log" | tail -5
      rm -f "$bin.tmp"; return
    fi
    mv "$bin.tmp" "$bin"
  fi
  # Same sample through both: it must come out (the voice was found) and
  # last about as long as say's version (so the [[slnc]] pauses and
  # [[rate]] changes were honoured, not skipped or read aloud).
  local t="$WORK/selftest.txt"
  printf '%s\n' "[[slnc 300]] [[rate -40]] Prova. [[rate +40]] [[slnc 1500]] Questa è una prova. [[slnc 1500]]" > "$t"
  local v
  for v in "$VOICE" "$EN_VOICE"; do
    rm -f "$WORK/st-h.aiff" "$WORK/st-s.aiff"
    printf '%s\t%s\n' "$t" "$WORK/st-h.aiff" | "$bin" "$v" > /dev/null 2>&1 || true
    say -v "$v" -f "$t" -o "$WORK/st-s.aiff" --file-format=AIFF
    local dh ds
    dh="$(afinfo "$WORK/st-h.aiff" 2>/dev/null | awk -F': ' '/estimated duration/{print $2+0}')"
    ds="$(afinfo "$WORK/st-s.aiff" 2>/dev/null | awk -F': ' '/estimated duration/{print $2+0}')"
    if [ -z "$dh" ] || [ -z "$ds" ] || ! awk -v a="$dh" -v b="$ds" 'BEGIN { exit !(b > 0 && a > 0 && a/b > 0.85 && a/b < 1.15) }'; then
      echo "Speech helper: its test with '$v' didn't match say (${dh:-no output}s vs ${ds:-?}s) — using say."
      return
    fi
  done
  HELPER="$bin"
  echo "Speech helper: on."
}

# One worker: speak every piece in a chunk file ("<text><TAB><aiff><TAB><cache>"
# per line) with one voice, storing each in the cache (lossless ALAC) the
# moment it is spoken — so progress shows as it goes, and a run that is
# stopped keeps every piece finished so far. Pieces the helper didn't
# produce are then redone with say.
cat > "$WORK/synth_chunk.sh" << 'HELPER_EOF'
#!/bin/bash
set -uo pipefail
voice="$1"; chunk="$2"; tag="$3"; dir="$4"     # dir empty: benchmark, keep the aiff
total=$(wc -l < "$chunk" | tr -d ' ')
n=0
store() {  # <aiff> <cache file>
  if [ -n "$2" ]; then
    afconvert -f caff -d alac "$1" "$2.tmp.caf" < /dev/null && mv "$2.tmp.caf" "$2"
    rm -f "$1"
  fi
  n=$((n + 1))
  if [ $((n % 250)) -eq 0 ] && [ -z "${RA_QUIET:-}" ]; then echo "    $tag: $n/$total"; fi
}
if [ -n "${RA_HELPER:-}" ]; then
  # The helper prints "ok<TAB><aiff>" after each piece; the aiff is named
  # <hash>.<n>.aiff, which gives its cache file.
  while IFS=$'\t' read -r status aiff; do
    [ "$status" = ok ] && [ -s "$aiff" ] || continue
    h="$(basename "$aiff")"; h="${h%%.*}"
    store "$aiff" "${dir:+$dir/$h.caf}"
  done < <(cut -f1,2 "$chunk" | "$RA_HELPER" "$voice" 2> /dev/null)
fi
while IFS=$'\t' read -r txt aiff cf; do
  if [ -n "$cf" ]; then [ -s "$cf" ] && continue; else [ -s "$aiff" ] && continue; fi
  say -v "$voice" -f "$txt" -o "$aiff" --file-format=AIFF < /dev/null
  store "$aiff" "$cf"
done < "$chunk"
HELPER_EOF
chmod +x "$WORK/synth_chunk.sh"

# speak_jobs <jobs file> <voice> <lang> <workers> <keep: cache|aiff>
# Splits the jobs round-robin into <workers> chunks and runs them together.
speak_jobs() {
  local jobs="$1" voice="$2" lang="$3" p="$4" keep="$5"
  [ -s "$jobs" ] || return 0
  rm -f "$WORK/chunk.$lang."*
  awk -F'\t' -v p="$p" -v pre="$WORK/chunk.$lang." -v sd="$WORK/synth" -v keep="$keep" '
    { h = $2; sub(/^.*\//, "", h); sub(/\.caf$/, "", h)
      print $1 "\t" sd "/" h "." NR ".aiff\t" (keep == "cache" ? $2 : "") > (pre (NR % p)) }
  ' "$jobs"
  local c i=0 dir=""
  [ "$keep" = cache ] && { [ "$lang" = en ] && dir="$EN_DIR" || dir="$IT_DIR"; }
  for c in "$WORK/chunk.$lang."*; do
    i=$((i + 1))
    RA_HELPER="$HELPER" "$WORK/synth_chunk.sh" "$voice" "$c" "$lang $i" "$dir" &
  done
  wait
}

# ---------------------------------------------------------------------------
# --benchmark: time speaking the same sample of pieces with several worker
# counts (and with/without the helper), straight from text — the cache is
# neither used nor filled — then stop.
if [ "$BENCH" = 1 ]; then
  setup_helper
  cat "$WORK/jobs.it" > "$WORK/all.it"
  # (awk stops reading by itself here — "| head" would cut the pipe short,
  # and with pipefail set that counts as a failure and stops the script)
  ls "$WORK/segs" | awk -v d="$WORK/segs" '/\.it\.txt$/ && n++ < 400 { print d "/" $0 "\tx/x.caf" }' >> "$WORK/all.it"
  awk -F'\t' -v max="${RA_BENCH_PIECES:-48}" '!seen[$1]++ && n++ < max' "$WORK/all.it" > "$WORK/bench.jobs"
  NB=$(wc -l < "$WORK/bench.jobs" | tr -d ' ')
  echo
  echo "Benchmark: speaking the same $NB Italian pieces with '$VOICE' each time."
  echo "(This Mac's default would be RA_JOBS=$JOBS.)"
  run_bench() {  # <label> <workers> <helper or empty>
    rm -f "$WORK/synth/"*
    local t0 h_save="$HELPER"; HELPER="$3"
    t0=$(date +%s)
    RA_QUIET=1 speak_jobs "$WORK/bench.jobs" "$VOICE" it "$2" aiff
    local s=$(( $(date +%s) - t0 ))
    HELPER="$h_save"
    printf '  %-22s %4ds   (%s pieces/min)\n' "$1" "$s" "$(awk -v n="$NB" -v s="$s" 'BEGIN { printf "%.0f", s ? n*60/s : 0 }')"
  }
  for p in 1 2 4 6 8 10 12; do
    [ -n "$HELPER" ] && run_bench "helper, RA_JOBS=$p" "$p" "$HELPER"
  done
  for p in 1 "$JOBS"; do run_bench "say only, RA_JOBS=$p" "$p" ""; done
  echo
  echo "Set RA_JOBS in Crea_audio.command to the fastest helper line"
  echo "(or put RA_NOHELPER=1 there if 'say only' wins). Total: $(elapsed "$T_START")"
  exit 0
fi

echo "Rendering $COUNT verb(s) with '$VOICE' (English lines: '$EN_VOICE'), $JOBS at a time…"
echo "  $N_TOTAL spoken pieces: $N_CACHED already cached, $N_DUP repeats, $N_NEW to speak"

# ---------------------------------------------------------------------------
# Pass 4 — speak the new pieces into the cache.
if [ "$N_NEW" -gt 0 ]; then
  setup_helper
  T_SPEAK=$(date +%s)
  speak_jobs "$WORK/jobs.it" "$VOICE"    it "$JOBS" cache
  speak_jobs "$WORK/jobs.en" "$EN_VOICE" en "$JOBS" cache
  echo "  speaking done in $(elapsed "$T_SPEAK")"
fi

# ---------------------------------------------------------------------------
# Pass 5 — assemble one file per verb and tense from the cached pieces:
# per-verbo-tempo/<aux>/<NN_verb>/<TT_Tense-name>.m4a
# Noise floor: a very faint pink hiss (~-70 dB, inaudible) mixed under every
# file so it never contains pure digital silence. Bluetooth headphones,
# AirPods and car stereos go to sleep during long stretches of exact silence
# and need ~0.5 s to wake — which swallowed the first word after each pause
# ("Passato prossimo" heard as just "prossimo"). amix halves each input, so
# volume=2 restores the speech to its original level.
cat > "$WORK/assemble_one.sh" << 'ASSEMBLE_EOF'
#!/bin/bash
set -euo pipefail
b="$1"
m="$RA_WORK/maps"
dest="$(cat "$m/$b.dest")"; aux="$(cat "$m/$b.aux")"
mkdir -p "$dest"
nt=0
while IFS=$'\t' read -r t name; do
  tc="$m/$b.t$t.concat.txt"
  # pieces of tense t, in order → their cache files
  awk -v t="$t" 'FNR == NR { if ($2 == t) want[$1] = 1; next } ($1 in want) { print $1, $2 }' \
    "$m/$b.segmap" "$m/$b.cache" | sort -k1,1 | while read -r s cf; do
      if [ -s "$cf" ]; then printf "file '%s'\n" "$cf"; else echo "  warning: $b piece $s was not spoken" >&2; fi
    done > "$tc"
  [ -s "$tc" ] || continue
  tn="$(printf '%s' "$name" | tr ' /' '--')"
  # Some cached pieces end in an empty ALAC packet (no samples). Newer ffmpeg
  # reports each one with these two lines while joining, then skips the
  # packet; no audio is lost (checked: every tense file comes out the full
  # length of its pieces). Drop just those two lines; show any other message.
  ef="$RA_WORK/aiff/$b.t$t.err"
  rc=0
  ffmpeg -nostdin -y -loglevel error -f concat -safe 0 -i "$tc" $RA_FLOOR "$RA_WORK/aiff/$b.t$t.aiff" 2> "$ef" || rc=$?
  grep -v -e 'invalid samples per frame: 0$' \
          -e 'alac.*Error submitting packet to decoder: Invalid data found when processing input$' "$ef" >&2 || true
  rm -f "$ef"
  if [ "$rc" -ne 0 ]; then echo "  error: ffmpeg failed on $b tense $t ($name)" >&2; continue; fi
  out="$dest/$(printf '%02d' "$t")_$tn.m4a"
  if [ -f "$m/$b.voc" ]; then out="$dest/$b.m4a"; fi
  afconvert -f m4af -d aac -s 2 -b "$RA_BITRATE" "$RA_WORK/aiff/$b.t$t.aiff" "$out" < /dev/null
  rm -f "$RA_WORK/aiff/$b.t$t.aiff"
  nt=$((nt + 1))
done < "$m/$b.tenses"
echo "  $b  ($aux, $nt tense file(s))"
ASSEMBLE_EOF
chmod +x "$WORK/assemble_one.sh"

RA_FLOOR='-f lavfi -i anoisesrc=color=pink:amplitude=0.002:sample_rate=22050 -filter_complex [0:a][1:a]amix=inputs=2:duration=first,volume=2'
export RA_FLOOR RA_WORK="$WORK" RA_BITRATE="$BITRATE"
T_ASM=$(date +%s)
# Values go through the environment: `xargs -I` caps the built command at 255
# chars, which long iCloud paths overrun.
ls "$WORK/parts" | grep '\.txt$' | sed 's/\.txt$//' | xargs -P "$JOBS" -n 1 "$WORK/assemble_one.sh" \
  || echo "  (some files failed — see the errors above)"
echo "  assembling done in $(elapsed "$T_ASM")"

if ls "$WORK/maps/"*.voc > /dev/null 2>&1; then
  printf '\nDone — %s word(s) in %s\n  %s/\n' "$COUNT" "$(elapsed "$T_START")" "$OUT"
  exit 0
fi
printf '\nDone — %s verb(s) in %s\n' "$COUNT" "$(elapsed "$T_START")"
NE=$(find "$OUT/per-verbo-tempo/essere" -name '*.m4a' 2>/dev/null | wc -l | tr -d ' ')
NA=$(find "$OUT/per-verbo-tempo/avere"  -name '*.m4a' 2>/dev/null | wc -l | tr -d ' ')
NT=$(find "$OUT/per-verbo-tempo"        -name '*.m4a' 2>/dev/null | wc -l | tr -d ' ')
echo "  $OUT/per-verbo-tempo/essere/  ($NE files)"
echo "  $OUT/per-verbo-tempo/avere/   ($NA files)"
NU=$((NT - NE - NA))
[ "$NU" -gt 0 ] && echo "  $OUT/per-verbo-tempo/  ($NU files — auxiliary not shown in this script)"
CS=$(du -sh "$CACHE" 2>/dev/null | cut -f1)
echo "  speech cache: $CACHE (${CS:-?})"
true
