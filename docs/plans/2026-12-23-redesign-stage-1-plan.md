# Redesign stage 1: link with the current SDK

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. One builder, one independent reviewer.

**Goal:** macOS 26 and 27 draw Kleoth with current controls.

**Architecture:** `app/make-app.sh` passes the SDK version to the linker for the app product only and refuses a bundle
that lacks it. Whatever then looks broken is fixed in place.

**Spec:** `docs/plans/2026-12-23-redesign.md`, §8 stage 1.

## Global constraints

- Minimum macOS of the app stays 14.4. The bundled `kleoth` tool keeps its own minimum (13) and gets no app flag.
- No redesign work here: fix only what the new look breaks.
- Texts are short and plain. Changelog: one line per change.
- No UI scripting, no window on the user's screen, the installed app and `~/Kleoth` are not touched.

## Review focus

1. A build on a Mac with an older SDK: `make-app.sh` stops and says which SDK it found.
2. A debug build and the demo copy: they get the same look as the release, or the films lie.
3. The pill: glass, edges and size unchanged at every dock edge.
4. The empty History page: the window must not be forced to about 905 pt high.
5. Text over glass or a sidebar in dark mode: still readable.

## Task 1: the link flag and its guard

**Files:** `app/make-app.sh`; a check script or function next to it; `.github/workflows/tests.yml` only if it builds the
app another way.

- [ ] Take "before" pictures from an unchanged build: `KLEOTH_SMOKE_FRAMES=<dir>` smoke test, light and dark, and the
      full `app/pill-film-check.sh`.
- [ ] Write the guard first: it reads `otool -l` of `Contents/MacOS/Kleoth` (`LC_BUILD_VERSION`) and exits non-zero
      when `sdk` < 26 or `minos` != 14.4, printing both values. Run it on the unchanged build. Expected: it fails with
      `sdk 14.4`.
- [ ] Pass `-Xlinker -platform_version -Xlinker macos -Xlinker 14.4 -Xlinker $(xcrun --show-sdk-version)` to the app
      product's `swift build` only. Read 14.4 from one place if the script already has it.
- [ ] Run the guard again. Expected: `minos 14.4, sdk 27.x`. `otool -l` of `Contents/Helpers/kleoth`: minimum unchanged.
- [ ] Commit.

## Task 2: look at what changed

**Files:** the views that break, nothing else.

- [ ] Same pictures after the change, side by side with "before". Look at every pair: History, a meeting, each Settings
      page, consent, onboarding, popover, Check that card, pill.
- [ ] List each difference as better, same or broken. Fix the broken ones. Each fix keeps macOS 14.4 working
      (`if #available` where needed).
- [ ] Full pill films again. Expected: all pass, and no visual change to the capsule beyond what is listed.
- [ ] `swift test`, `swift build --package-path app`, `swift test --package-path app`, `KLEOTH_NO_INSTALL=1 bash
      app/make-app.sh release` with its smoke test. Expected: all pass.
- [ ] Changelog line under `[Unreleased]`: "Windows and controls use the current macOS look on macOS 26 and 27."
      Update the matching gotcha in `CLAUDE.md`. Commit.

## Task 3: review and release

- [ ] Independent review of the branch against this page.
- [ ] Merge when CI is green, release as 0.9.1, install on both Macs. The second Mac runs macOS 27.
