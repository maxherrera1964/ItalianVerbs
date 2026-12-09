#!/bin/bash
# sort_shokz.sh — sort the SWIM PRO drive's folder entries by name (natural order)
# so the Shokz plays files in filename order.
#
# Usage: sort_shokz.sh [disk]     e.g.  sort_shokz.sh disk18   (default: disk18)
#
# Safety: refuses to run unless the partition's volume name is "SWIM PRO",
# because the disk number can change each time you plug the headset in.

set -u

DISK="${1:-disk18}"
DISK="${DISK#/dev/}"
PART="/dev/${DISK}s1"
EXPECTED_NAME="SWIM PRO"

# Install fatsort if it's missing
if ! command -v fatsort >/dev/null; then
    echo "Installing fatsort..."
    brew install fatsort || { echo "Error: brew install fatsort failed" >&2; exit 1; }
fi

# Make sure this really is the Shokz drive
NAME=$(diskutil info "$PART" 2>/dev/null | awk -F': *' '/Volume Name/ {print $2}')
if [ "$NAME" != "$EXPECTED_NAME" ]; then
    echo "Error: $PART is '${NAME:-not found}', not '$EXPECTED_NAME'." >&2
    echo "Find the right disk with:  diskutil list" >&2
    echo "Then run:  $(basename "$0") diskN" >&2
    exit 1
fi

echo "Found '$NAME' on $PART"

diskutil unmountDisk "/dev/$DISK" || { echo "Error: could not unmount /dev/$DISK" >&2; exit 1; }

echo "Sorting (you may be asked for your Mac password)..."
if ! sudo fatsort -n "$PART"; then
    echo "Error: fatsort failed. Remounting the drive." >&2
    diskutil mountDisk "/dev/$DISK"
    exit 1
fi

diskutil eject "/dev/$DISK" && echo "Done. Sorted and ejected — safe to unplug."
