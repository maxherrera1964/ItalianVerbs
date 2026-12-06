#!/bin/bash
# tag_verbs.command — double-click on a Mac to run.
# Adds Finder tags to the verb audio files so you can filter them in Finder.
#
# Expects:  SOURCE/<auxiliary>/<NN_verb>/<NN_Tense-name>.m4a
#   e.g.    per-verbo-tempo/essere/99_morire/07_Passato-prossimo.m4a
# Tags:     "essere", "Passato prossimo"  (+ "morire" if you choose verb tags)
#
# Note: this REPLACES any existing Finder tags on these audio files.

set -u

pick_folder() {
    osascript <<EOF 2>/dev/null
try
    set f to choose folder with prompt "$1" default location (POSIX file "$2")
    return POSIX path of f
on error
    return ""
end try
EOF
}

alert() {
    osascript -e "display dialog \"$1\" buttons {\"OK\"} default button \"OK\" with title \"Tag Verbs\"" >/dev/null 2>&1
}

xml_escape() {
    local s="$1"
    s="${s//&/&amp;}"; s="${s//</&lt;}"; s="${s//>/&gt;}"
    printf '%s' "$s"
}

SRC="$(pick_folder "Choose the per-verbo-tempo folder (the one containing avere / essere)" "$HOME")"
[ -n "$SRC" ] || { echo "Cancelled."; exit 0; }
SRC="${SRC%/}"

FILES=$(cd "$SRC" && find . -mindepth 3 -maxdepth 3 -type f ! -name '._*' \
            \( -iname '*.m4a' -o -iname '*.mp3' \) | sed 's|^\./||' | LC_ALL=C sort)
TOTAL=$(printf '%s\n' "$FILES" | grep -c .)

if [ "$TOTAL" -eq 0 ]; then
    alert "No audio files found in the expected layout:\n<auxiliary>/<verb>/<tense>.m4a\n\nin: $SRC"
    exit 1
fi

CHOICE=$(osascript -e "button returned of (display dialog \"Tag $TOTAL file(s) in:\n$SRC\n\nTags: auxiliary + tense.\nAlso add a tag for each verb? (adds ~200 tags to your tag list)\" buttons {\"Cancel\", \"Aux + tense + verb\", \"Aux + tense\"} default button \"Aux + tense\" with title \"Tag Verbs\")" 2>/dev/null)
case "$CHOICE" in
    "Aux + tense")        VERB_TAGS=0 ;;
    "Aux + tense + verb") VERB_TAGS=1 ;;
    *) echo "Cancelled."; exit 0 ;;
esac

cd "$SRC" || exit 1
count=0
while IFS= read -r f; do
    [ -n "$f" ] || continue
    aux="${f%%/*}"                    # essere
    rest="${f#*/}"
    verbdir="${rest%%/*}"             # 99_morire
    file="${rest#*/}"                 # 07_Passato-prossimo.m4a

    base="${file%.*}"                 # 07_Passato-prossimo
    tense="${base#*_}"                # Passato-prossimo
    tense="${tense//-/ }"             # Passato prossimo
    verb="${verbdir#*_}"              # morire

    tags="<string>$(xml_escape "$aux")</string><string>$(xml_escape "$tense")</string>"
    [ "$VERB_TAGS" -eq 1 ] && tags="$tags<string>$(xml_escape "$verb")</string>"

    plist="<?xml version=\"1.0\" encoding=\"UTF-8\"?><!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\"><plist version=\"1.0\"><array>$tags</array></plist>"
    hex=$(printf '%s' "$plist" | plutil -convert binary1 -o - - | xxd -p | tr -d '\n')

    if ! xattr -wx com.apple.metadata:_kMDItemUserTags "$hex" "$f"; then
        alert "Tagging failed on:\n$f\n\n$count file(s) were tagged before the error."
        exit 1
    fi
    count=$((count + 1))
    echo "[$count/$TOTAL] $f  ->  $aux | $tense$([ "$VERB_TAGS" -eq 1 ] && echo " | $verb")"
done <<< "$FILES"

alert "Done! $count file(s) tagged.\n\nIn Finder, search for e.g.:\ntag:essere tag:Imperfetto"
