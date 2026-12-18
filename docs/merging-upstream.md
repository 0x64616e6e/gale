# Merging changes from Geary

Gale is a fork of [Geary](https://gitlab.gnome.org/GNOME/geary) and
keeps Geary's history: Geary's `main` branch is an ancestor of Gale's.
New Geary commits are merged in from time to time.

Gale renamed Geary throughout: file names, namespaces (`Geary.` →
`Gale.`), the application id (`org.gnome.Geary` →
`io.github.dragosboca.Gale`), settings paths and translations. A plain
`git merge` of Geary therefore conflicts in nearly every file it
touched. `build-aux/upstream-sync/merge-upstream.sh` avoids that by
applying the same rename to Geary's side before merging, so only real
conflicts are left.

## Steps

    git remote add upstream https://gitlab.gnome.org/GNOME/geary.git
    git fetch upstream
    git switch -c merge-geary main
    build-aux/upstream-sync/merge-upstream.sh start upstream/main

This leaves you on a detached HEAD with the merge in progress. Then:

1. Resolve the conflicts and `git add` the files. `git diff` and
   `git checkout --ours/--theirs` work as in any merge; "ours" is
   Gale.
2. Look for names the rename gets wrong. It keeps references to the
   Geary project ("GNOME/geary", "Geary contributors"), but new user
   visible text that talks about Geary as a project, new links to
   GNOME's GitLab, and new migration code that must keep reading
   Geary's files (`org.gnome.Geary`, `~/.config/geary`) need a look:

       git diff --cached HEAD | grep -i '^+.*g[ea][al][re]y\?'

3. Build and run the tests.
4. `build-aux/upstream-sync/merge-upstream.sh finish`

`finish` records a normal merge commit on your branch whose parents
are Gale's previous commit and Geary's commit, so the next merge
starts from there. `abort` gives up and returns to your branch.

## What to watch for

* **`po/` and `help/`**: translations are renamed mechanically. A
  translated sentence that mentions Geary's history may need to keep
  the name.
* **`meson.build`, `meson.options`, the Flatpak manifest**: Gale has
  its own options (the Google OAuth client, calendar support) next to
  Geary's.
* **Code Gale replaced**: the conversation list, the composer's
  headers and the accounts editor differ a lot from Geary's. A Geary
  fix to those often has to be redone by hand rather than merged.
* **The IMAP engine and message parsing** are shared nearly unchanged
  and usually merge cleanly.
