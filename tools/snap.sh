#!/bin/zsh
# Opens the installed app on a fresh sample store in /tmp, saves a light and a
# dark PNG of every page to /tmp/OpenBoard-shots, runs the checks, then quits.
# Exits 1 if a check failed; the log's FAILED lines at the end name them.
set -euo pipefail
name=OpenBoard
store_dir=/tmp/$name-snap
shots=/tmp/$name-shots

rm -rf "$store_dir" "$shots"
# A crashed run leaves saved window state, and the next launch then blocks on a "reopen windows?" alert.
rm -rf "$HOME/Library/Saved Application State/com.igorsyrbu.openboard.savedState"

APP_STORE="$store_dir/store.sqlite" APP_SEED=1 APP_SNAPSHOT="$shots" \
  "$HOME/Applications/$name.app/Contents/MacOS/$name"
