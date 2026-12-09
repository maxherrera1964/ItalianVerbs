#!/bin/bash
# sort_shokz.command — double-click on a Mac to run.
# Finds the plugged-in SWIM PRO drive automatically, sorts its folder entries
# by name (natural order: 2 before 10) so the Shokz plays files in filename
# order, then ejects it.

set -u

VOLUME="/Volumes/SWIM PRO"

alert() {
    osascript -e "display dialog \"$1\" buttons {\"OK\"} default button \"OK\" with title \"Sort Shokz\"" >/dev/null 2>&1
}

# Install fatsort if it's missing
if ! command -v fatsort >/dev/null; then
    echo "Installing fatsort..."
    if ! brew install fatsort; then
        alert "Could not install fatsort.\nRun this in Terminal:\nbrew install fatsort"
        exit 1
    fi
fi

# Find the SWIM PRO drive (disk number changes every time it's plugged in)
if [ ! -d "$VOLUME" ]; then
    alert "SWIM PRO drive not found.\n\nPlug in the headset and wait for the SWIM PRO drive to appear, then try again."
    exit 1
fi

PART=$(diskutil info "$VOLUME" | awk -F': *' '/Device Identifier/ {print $2}')   # e.g. disk18s1
DISK=$(echo "$PART" | sed -E 's/s[0-9]+$//')                                     # e.g. disk18

if [ -z "$PART" ] || [ -z "$DISK" ]; then
    alert "Could not identify the SWIM PRO disk."
    exit 1
fi

ANSWER=$(osascript -e "button returned of (display dialog \"Sort the SWIM PRO drive (/dev/$PART) so files play in name order?\n\nYou'll be asked for your Mac password in the Terminal window.\" buttons {\"Cancel\", \"Sort\"} default button \"Sort\" with title \"Sort Shokz\")" 2>/dev/null)
[ "$ANSWER" = "Sort" ] || { echo "Cancelled."; exit 0; }

echo "Found SWIM PRO on /dev/$PART"
diskutil unmountDisk "/dev/$DISK" || { alert "Could not unmount the drive. Close any windows using it and try again."; exit 1; }

echo "Sorting... enter your Mac password if asked."
if ! sudo fatsort -n "/dev/$PART"; then
    diskutil mountDisk "/dev/$DISK"
    alert "fatsort failed. The drive was remounted; nothing was ejected."
    exit 1
fi

diskutil eject "/dev/$DISK"
alert "Done! SWIM PRO is sorted and ejected. Safe to unplug."
