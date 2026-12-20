#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Pin every external dependency as a real git submodule.
#
# WHY
#
# .gitmodules listed four of the six dependencies and the index held no gitlink
# for any of them, so "git submodule update --init" exited 0 and did nothing.
# Every build therefore fell through to the "git clone --depth 1" fallback in
# lwext4.vcxproj / squashfuse.vcxproj and took whatever the default branch
# pointed at that day. Builds were not reproducible, and upstream could change
# the plugin's behaviour without a single commit here.
#
# This script adds all six as proper submodules with gitlinks, so Stage 1 of the
# build obtains exact commits and the clone fallback only ever fires for someone
# building from a source archive rather than a clone.
#
# Run once from the repository root, then review and commit:
#
#   sh tools/pin-submodules.sh
#   git status
#   git commit -m "Pin external dependencies as submodules"
#
# Safe to re-run: it tears down any existing registration before re-adding.
#
# To move a dependency later, bump it deliberately rather than re-running this:
#
#   git -C external/<name> fetch --depth 1 origin refs/tags/<tag>:refs/tags/<tag>
#   git -C external/<name> checkout <tag>
#   git add external/<name> && git commit
#
# lwext4 is pinned to a commit rather than a tag: its only tag, v1.0.0, is from
# 2016 and hundreds of commits behind. The pinned commit is HEAD as of
# 2026-11-21 and carries a run of on-disk correctness fixes that land in the
# paths this plugin writes through - extent tree node depth endianness,
# journal checksum endianness, zeroing unwritten blocks on the device rather
# than in the cache, and four "leave write-back mode on failure" fixes.
#
# Everything else is pinned to its latest release tag.

set -e

if [ ! -f tclwext4.sln ]; then
	echo "error: run this from the repository root (tclwext4.sln not found)." >&2
	exit 1
fi

if [ ! -d .git ]; then
	echo "error: not a git repository. Pinning only works in a clone; a source" >&2
	echo "       archive has no index to hold gitlinks." >&2
	exit 1
fi

# path:url:ref  - a ref of HEAD means "pin to the default branch tip now".
# cut -f2-3 reassembles the URL, whose scheme contains the field separator.
DEPS="
external/lwext4:https://github.com/gkostka/lwext4.git:HEAD
external/fatfs:https://github.com/abbrev/fatfs.git:R0.16
external/squashfuse:https://github.com/vasi/squashfuse.git:v0.5.1
external/lz4:https://github.com/lz4/lz4.git:v1.11.1
external/zstd:https://github.com/facebook/zstd.git:v1.6.0
external/xz-embedded:https://github.com/tukaani-project/xz-embedded.git:v2024-12-30
"

# --- phase 1: refuse to throw away local edits -------------------------------
#
# These trees are meant to be untouched upstream, but check rather than assume.
for d in $DEPS; do
	path=$(echo "$d" | cut -d: -f1)
	[ -e "$path/.git" ] || continue
	if [ -n "$(git -C "$path" status --porcelain 2>/dev/null)" ]; then
		echo "error: $path has uncommitted changes." >&2
		echo "       Save them elsewhere first; this script replaces the tree." >&2
		exit 1
	fi
done

# --- phase 2: tear down any existing registration ----------------------------
#
# This must happen while .gitmodules still holds the mappings: "git submodule
# deinit" needs them to find the submodule, and "git rm --cached" on its own
# does not clear a registered submodule from the index. Clearing .gitmodules
# first would strand the gitlinks and leave the repository unbuildable.
for d in $DEPS; do
	path=$(echo "$d" | cut -d: -f1)
	git submodule deinit -q -f "$path" 2>/dev/null || true
	git rm -q -f --ignore-unmatch "$path" 2>/dev/null || true
	rm -rf "$path" ".git/modules/$path"
done

# --- phase 3: clear stale declarations ---------------------------------------
#
# .gitmodules itself must stay in the working tree: "git submodule add" refuses
# to run when the file is in the index but missing on disk. So clear the stale
# sections in place rather than deleting the file.
#
# A stray "gitmodules" (no dot) holds a single lwext4 entry, left over from
# before the dot was added. Nothing reads it.
git rm -q -f --ignore-unmatch gitmodules 2>/dev/null || true
rm -f gitmodules

touch .gitmodules
for d in $DEPS; do
	path=$(echo "$d" | cut -d: -f1)
	git config -f .gitmodules --remove-section "submodule.$path" 2>/dev/null || true
done

# --- phase 4: add each dependency at its pinned ref ---------------------------
for d in $DEPS; do
	path=$(echo "$d" | cut -d: -f1)
	url=$(echo  "$d" | cut -d: -f2-3)
	ref=$(echo  "$d" | cut -d: -f4)

	git submodule add -q --depth 1 "$url" "$path"

	if [ "$ref" != "HEAD" ]; then
		# A shallow clone of the default branch does not contain the tag, so
		# fetch that one commit. -b cannot be used here: it would try to create
		# a branch, and a tag is not a branch.
		git -C "$path" fetch -q --depth 1 origin "refs/tags/$ref:refs/tags/$ref"
		git -C "$path" -c advice.detachedHead=false checkout -q "$ref"
	fi

	git add "$path"
	git config -f .gitmodules "submodule.$path.shallow" true

	printf "  %-24s %s  (%s)\n" "$path" \
	       "$(git -C "$path" rev-parse --short HEAD)" "$ref"
done

git add .gitmodules

echo
echo "Pinned. Review with:  git status  and  git submodule status"
echo "Verify a clean checkout reproduces it:"
echo "  git clone . /tmp/t && cd /tmp/t && git submodule update --init --recursive"
