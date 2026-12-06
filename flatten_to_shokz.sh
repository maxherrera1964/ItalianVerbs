#!/bin/bash
# flatten_to_shokz.sh — copy audio files to a Shokz (or any MP3 player) drive,
# flattening nested folders to ONE level so the player can find them.
#
#   SOURCE/avere/01_accendere/xyz.mp3  ->  TARGET/avere/01_accendere_xyz.mp3
#   SOURCE/song.mp3                    ->  TARGET/song.mp3
#
# Files are copied one at a time in sorted order, which sets playback order.
#
# Usage: flatten_to_shokz.sh [-n] SOURCE TARGET
#   -n   dry run: show what would be copied, copy nothing

set -u

usage() {
    echo "Usage: $(basename "$0") [-n] SOURCE TARGET" >&2
    echo "  -n   dry run (show what would be copied)" >&2
    exit 1
}

DRY_RUN=0
while getopts ":n" opt; do
    case $opt in
        n) DRY_RUN=1 ;;
        *) usage ;;
    esac
done
shift $((OPTIND - 1))

[ $# -eq 2 ] || usage

SRC="${1%/}"
DEST="${2%/}"

[ -d "$SRC" ]  || { echo "Error: source '$SRC' is not a directory" >&2; exit 1; }
[ -d "$DEST" ] || { echo "Error: target '$DEST' is not a directory (is the drive mounted?)" >&2; exit 1; }

# Resolve to absolute paths so relative arguments work after cd
SRC="$(cd "$SRC" && pwd)"
DEST="$(cd "$DEST" && pwd)"

cd "$SRC" || exit 1

count=0
while IFS= read -r f; do
    if [[ "$f" == */* ]]; then
        top="${f%%/*}"            # first folder level, kept as a folder
        rest="${f#*/}"            # everything below it
        name="${rest//\//_}"      # flatten: slashes become underscores
        outdir="$DEST/$top"
    else
        name="$f"                 # file sits directly in SOURCE
        outdir="$DEST"
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        echo "$f  ->  ${outdir#"$DEST"}/$name"
    else
        mkdir -p "$outdir"
        cp "$f" "$outdir/$name" || { echo "Copy failed: $f" >&2; exit 1; }
        echo "Copied: $outdir/$name"
    fi
    count=$((count + 1))
done < <(find . -type f ! -name '._*' \( -iname '*.mp3' -o -iname '*.m4a' -o -iname '*.wav' \
            -o -iname '*.aac' -o -iname '*.flac' -o -iname '*.wma' -o -iname '*.ape' \) \
         | sed 's|^\./||' | LC_ALL=C sort)

if [ "$DRY_RUN" -eq 1 ]; then
    echo "Dry run: $count file(s) would be copied."
    exit 0
fi

# Remove macOS "._" resource-fork files that confuse MP3 players
command -v dot_clean >/dev/null && dot_clean -m "$DEST"

echo "Done: $count file(s) copied to $DEST"
echo "Eject before unplugging:  diskutil eject \"$DEST\""
