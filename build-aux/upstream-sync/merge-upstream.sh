#!/bin/sh
# Copyright 2026 Gale contributors
# SPDX-License-Identifier: LGPL-2.1-or-later
#
# Merges new commits from Geary into Gale. See docs/merging-upstream.md.
#
#   merge-upstream.sh start [GEARY-REF]   (default: upstream/main)
#   merge-upstream.sh finish
#   merge-upstream.sh abort
#
# Gale renamed nearly every file and identifier of Geary, so a plain
# "git merge" conflicts everywhere. This instead applies the same
# rename to Geary's side first: it merges (Geary's new commit, renamed)
# into Gale, with (the last merged Geary commit, renamed) as the base.
# Only real conflicts are left.
set -e

here=$(dirname "$(realpath "$0")")
state=$(git rev-parse --git-dir)/GALE_UPSTREAM_MERGE
renamed() { python3 "$here/rename-tree.py" "$1"; }

case "$1" in
start)
    new=$(git rev-parse --verify "${2:-upstream/main}^{commit}")
    branch=$(git symbolic-ref --short HEAD)
    head=$(git rev-parse HEAD)
    if [ -e "$state" ]; then
        echo "A merge is already under way; finish or abort it" >&2; exit 1
    fi
    if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
        echo "Commit or stash your changes first" >&2; exit 1
    fi
    old=$(git merge-base "$head" "$new")
    if [ "$old" = "$new" ]; then
        echo "Already up to date with $new"; exit 0
    fi
    base=$(git commit-tree "$(renamed "$old")" -m "Geary $old, renamed")
    theirs=$(git commit-tree "$(renamed "$new")" -p "$base" \
                 -m "Geary $new, renamed")
    ours=$(git commit-tree "$head^{tree}" -p "$base" -m "Gale $head")
    printf '%s\n%s\n%s\n%s\n' "$branch" "$head" "$new" "$old" > "$state"
    git switch --quiet --detach "$ours"
    echo "Merging $(git rev-list --count "$old..$new") commits from Geary"
    if git merge --no-commit --no-ff "$theirs"; then
        echo "No conflicts. Build and test, then run: $0 finish"
    else
        echo "Resolve the conflicts and 'git add' the files, build and"
        echo "test, then run: $0 finish"
    fi
    ;;
finish)
    { read -r branch; read -r head; read -r new; read -r old; } < "$state"
    if [ -n "$(git diff --name-only --diff-filter=U)" ]; then
        echo "There are still unresolved conflicts" >&2; exit 1
    fi
    tree=$(git write-tree)
    commit=$(git commit-tree "$tree" -p "$head" -p "$new" \
                 -m "Merge Geary $(git describe --always "$new")" \
                 -m "Merged with build-aux/upstream-sync/merge-upstream.sh, which renames Geary to Gale on the incoming side.")
    git merge --abort 2>/dev/null || git reset --quiet --hard
    git switch --quiet "$branch"
    git merge --quiet --ff-only "$commit"
    rm "$state"
    echo "Merged as $(git rev-parse --short "$commit") on $branch"
    ;;
abort)
    { read -r branch; read -r head; read -r new; read -r old; } < "$state"
    git merge --abort 2>/dev/null || git reset --quiet --hard
    git switch --quiet "$branch"
    rm "$state"
    ;;
*)
    sed -n '5,9p' "$0" >&2; exit 2
    ;;
esac
