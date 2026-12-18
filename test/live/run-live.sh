#!/bin/sh
# Copyright 2026 Gale contributors
# SPDX-License-Identifier: LGPL-2.1-or-later
# Runs gmail-live-test with two accounts the app is signed in to.
#
#   run-live.sh BUILDDIR CLIENT-JSON ID-A ADDRESS-A ID-B ADDRESS-B
#
# ID is the app's id for the account, which its sign-in is stored
# under in the keyring. Set GALE_LIVE_SCHEMA to the name of the keyring
# schema if that is not this build's. The sign-ins are only read. Sends a
# message each way between the accounts.
#
# If a run crashes, set GALE_LIVE_CLEAN_UP to its id, which starts with
# "gt" and is in the subject of its messages, to remove what it left.
set -e
build=$(realpath "$1"); client=$(realpath "$2"); shift 2
dir=$(mktemp -d "${TMPDIR:-/tmp}/gale-live-XXXXXX")
trap 'rm -rf "$dir"' EXIT INT TERM
mkdir -p "$dir/config/gale" "$dir/a" "$dir/b"
ln -s "$client" "$dir/config/gale/google-oauth-client.json"
# Never open a browser: without a stored sign-in, this has to fail
XDG_CONFIG_HOME="$dir/config" XDG_CACHE_HOME="$dir/cache" \
    GALE_OAUTH_BROWSER=false "$build/test/gmail-live-test" "$dir" "$@"
