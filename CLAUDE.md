# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

`AGENTS.md` is the source of truth for this repository: the code map, toolchain, rules, and the Windows port. It is
imported here in full. Its first part (above the `<!-- … -->` marker line) is compiled into the `openboard` binary as
`openboard help` and the MCP server's instructions, so edit it only when the agent tools change, and keep it in step
with `core/src/agent.rs`.

@AGENTS.md

## Commands at a glance

Run cargo from inside `core/` (or `linux/`), never from the repo root: `core/.cargo/config.toml` and
`core/uniffi.toml` only apply there.

```bash
# Rust core: what CI runs (.github/workflows/ci.yml)
cd core && cargo fmt --check && cargo clippy --locked --all-targets -- -D warnings && cargo test --locked
cd core && cargo test <name_substring>          # one test, or every test whose name contains it
cd core && cargo test <name> -- --nocapture     # with its output

# macOS app (Command Line Tools only, no Xcode)
./build.sh                # Rust core + UniFFI bindings + Swift app, installs ~/Applications/OpenBoard.app
./build.sh --open         # same, then restarts the app
tools/snap.sh             # runs the *installed* app on a seeded /tmp store; shots in /tmp/OpenBoard-shots
tools/stress.sh [rounds] [actions] [store]

# Agent command, against a throwaway copy of the data, never the real store
openboard --store /tmp/ob.sqlite projects

# Linux app (same CI checks as the core)
cd linux && cargo fmt --check && cargo clippy --locked --all-targets -- -D warnings && cargo test --locked

# Windows core library tests (also run on Linux/macOS against the Rust library)
dotnet test windows/tests/OpenBoard.Core.Tests -c Release
```

Notes:

- `tools/snap.sh` launches `~/Applications/OpenBoard.app`, so run `./build.sh` first or it checks the old build. It
  can't capture Liquid Glass; check glass on screen. Besides the shots it runs checks that pass or fail
  (`Testing/SnapshotChecks.swift`, `check(_:_:)`): a failed one logs `FAILED` at the end and the run exits 1.
- `Tests/OpenBoardTests/` holds a few XCTest tests for the Swift app (board drop layout, board move writer). CI does
  not run them, and they import the `OpenBoardCore` bindings that only `./build.sh` generates.
- CI runs the core and Linux checks on Linux, and a `macos` job that runs `./build.sh` and `tools/snap.sh`, so a
  failed app check fails the pull request. `release.yml` runs the same checks before it builds the DMG, so every
  version is checked. Give a fix a check there that fails without it.
- Pull request titles become release-note lines (`CONTRIBUTING.md`): "Add due-date reminders", not "fix stuff".
