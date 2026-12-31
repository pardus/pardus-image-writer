#!/bin/bash
# bash is required: the NUL delimited "read -d" below is not POSIX sh.
# Copy a mounted ISO tree onto the mounted USB partition, reporting progress.
#
# Progress protocol on stdout, consumed by ISOCopier.py:
#   TOTAL_BYTES:<n>          once, before copying
#   <n>                      copied bytes so far (printed by pv on stderr)
#   COPIED:<done>:<total>    after every file
#
# The loop is driven by 'find -print0' + 'read', so file names containing
# spaces, tabs or quotes are copied correctly.

# pipefail is what makes a failure of the reading 'dd' or of 'pv' visible: the
# status of a pipeline is the status of its last command, so without it a
# truncated file would be counted as copied, get a boot loader installed on top
# and be reported to the user as a finished disk.
set -u -o pipefail

SOURCE=$1
TARGET=$2

if [ ! -d "$SOURCE" ] || [ ! -d "$TARGET" ]; then
	echo "copy_dir_with_dd.sh: source or target directory is missing" >&2
	exit 1
fi

cd "$SOURCE" || exit 1

COPIED_FILES=0
TOTAL_FILE_COUNT=$(find . -type f | wc -l)
TOTAL_BYTES=$(du -sb "$SOURCE" | cut -f1)

echo "TOTAL_BYTES:$TOTAL_BYTES"

# Recreate the directory tree first, so every copy below has its parent.
find . -type d -print0 | while IFS= read -r -d '' directory; do
	mkdir -p "$TARGET/$directory" || exit 1
done || exit 1

# 'find -print0' with a NUL delimited read keeps whole file names intact.
find . -type f -print0 | while IFS= read -r -d '' file; do
	# !!! IMPORTANT !!!
	# Works best if the USB disk not mounted as fuseblk. Mount something like ntfs3 to transfer the files faster.(e.g. mount -t ntfs3 ...)

	dd if="$file" status=none bs=64K \
		| pv --numeric --bytes --buffer-size 64K \
		| dd of="$TARGET/$file" oflag=nocache status=none bs=64K || exit 1

	COPIED_FILES=$((COPIED_FILES + 1))
	echo "COPIED:$COPIED_FILES:$TOTAL_FILE_COUNT"
done || exit 1

# The ISO is untrusted and this script runs as root, so a symbolic link in it
# must neither be followed out of the ISO nor be recreated on the target:
#   - following "x -> /etc/shadow" would copy a file of this machine onto the
#     USB disk, where anybody holding the disk can read it;
#   - recreating "boot -> /etc" on a target that can store links (NTFS) would
#     make grub-install write to this machine instead of the USB disk.
# A link is therefore replaced with the regular file it points to, and only
# when the fully resolved path is still inside the ISO. Links to directories
# are skipped, an ISO carries links like "debian -> ." that would make the copy
# recurse forever. A skipped link is not an error: failing here would throw
# away a copy that is otherwise complete.
SOURCE_ROOT=$(realpath -e -- "$SOURCE") || exit 1

find . -type l -print0 | while IFS= read -r -d '' link; do
	# The trailing "x" keeps newlines at the end of a file name, which command
	# substitution would strip and so resolve to a different file.
	resolved=$(realpath -z -e -- "$link" 2>/dev/null | tr -d '\0'; echo x)
	resolved=${resolved%x}

	# Messages end up in the progress stream, so the name is printed with %q: a
	# newline in it could otherwise forge a protocol line.
	case "$resolved" in
	"$SOURCE_ROOT"/*) ;;
	*)
		printf 'copy_dir_with_dd.sh: skipped symbolic link %q, it is broken or points outside of the ISO\n' "$link" >&2
		continue
		;;
	esac

	if [ ! -f "$resolved" ]; then
		printf 'copy_dir_with_dd.sh: skipped symbolic link %q, it does not point to a regular file\n' "$link" >&2
		continue
	fi

	# The path is already resolved, so -P only refuses a link that appeared
	# after the check above.
	cp -P -- "$resolved" "$TARGET/$link" || exit 1
done || exit 1

sync
