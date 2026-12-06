#!/bin/bash
# flatten_to_shokz.command — double-click on a Mac to run.
# Asks for a SOURCE and TARGET folder, then copies the audio files,
# flattening nested folders to ONE level so the Shokz can find them.
#
#   SOURCE/avere/01_accendere/xyz.mp3  ->  TARGET/avere/01_accendere_xyz.mp3
#
# Files are copied one at a time in sorted order, which sets playback order.

set -u

pick_folder() {   # $1 = prompt, $2 = default location
    osascript <<EOF 2>/dev/null
try
    set f to choose folder with prompt "$1" default location (POSIX file "$2")
    return POSIX path of f
on error
    return ""
end try
EOF
}

alert() {         # $1 = message
    osascript -e "display dialog \"$1\" buttons {\"OK\"} default button \"OK\" with title \"Flatten to Shokz\"" >/dev/null 2>&1
}

SRC="$(pick_folder "Choose the SOURCE folder (e.g. per-verbo-tempo)" "$HOME")"
[ -n "$SRC" ] || { echo "Cancelled."; exit 0; }

DEST="$(pick_folder "Choose the TARGET folder (e.g. the SWIM PRO drive)" "/Volumes")"
[ -n "$DEST" ] || { echo "Cancelled."; exit 0; }

SRC="${SRC%/}"
DEST="${DEST%/}"

if [ "$SRC" = "$DEST" ]; then
    alert "Source and target are the same folder. Nothing copied."
    exit 1
fi

# Count files first and confirm
FILES=$(cd "$SRC" && find . -type f ! -name '._*' \( -iname '*.mp3' -o -iname '*.m4a' -o -iname '*.wav' \
            -o -iname '*.aac' -o -iname '*.flac' -o -iname '*.wma' -o -iname '*.ape' \) \
         | sed 's|^\./||' | LC_ALL=C sort)
TOTAL=$(printf '%s\n' "$FILES" | grep -c .)

if [ "$TOTAL" -eq 0 ]; then
    alert "No audio files found in:\n$SRC"
    exit 1
fi

ANSWER=$(osascript -e "button returned of (display dialog \"Copy $TOTAL audio file(s)\n\nFrom: $SRC\nTo: $DEST\" buttons {\"Cancel\", \"Copy\"} default button \"Copy\" with title \"Flatten to Shokz\")" 2>/dev/null)
[ "$ANSWER" = "Copy" ] || { echo "Cancelled."; exit 0; }

cd "$SRC" || exit 1
count=0
while IFS= read -r f; do
    [ -n "$f" ] || continue
    if [[ "$f" == */* ]]; then
        top="${f%%/*}"            # first folder level, kept as a folder
        rest="${f#*/}"
        name="${rest//\//_}"      # flatten: slashes become underscores
        outdir="$DEST/$top"
    else
        name="$f"
        outdir="$DEST"
    fi
    mkdir -p "$outdir"
    if ! cp "$f" "$outdir/$name"; then
        alert "Copy failed on:\n$f\n\n$count file(s) were copied before the error."
        exit 1
    fi
    count=$((count + 1))
    echo "[$count/$TOTAL] $outdir/$name"
done <<< "$FILES"

# Remove macOS "._" files that confuse MP3 players
dot_clean -m "$DEST" 2>/dev/null

alert "Done! $count file(s) copied to:\n$DEST\n\nRemember to eject the drive before unplugging."
