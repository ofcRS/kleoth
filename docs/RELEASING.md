# Releasing Kleoth

Step-by-step checklist for cutting a public release. Steps marked **[Developer Program]** are
blocked until the maintainer enrolls in the Apple Developer Program ($99/yr) — the self-signed tier
ships today without them, but users must allow the first launch by hand (Privacy & Security →
Open Anyway on macOS 15+, right-click → Open on macOS 14).

The single source of truth for the version is `CFBundleShortVersionString` in
`app/bundle/Info.plist`. `app/make-dmg.sh` reads it to name the DMG.

## 1. Pre-flight

- [ ] Working tree clean, on the release branch (usually `main`), everything intended is committed.
- [ ] Decide the version (semver). Current: `0.4.0`.

## 2. Bump the version

Edit `app/bundle/Info.plist`:

- [ ] `CFBundleShortVersionString` → the marketing version (e.g. `0.2.0`).
- [ ] `CFBundleVersion` → bump the build number (a monotonically increasing integer). The in-app
      updater offers a release only when this number is above the installed one, and step 9 refuses
      a build that isn't above every published one.

## 3. Build & test both packages

```sh
swift build && swift test            # core library + CLI; unit suite must pass
swift build --package-path app       # app + capture packages compile-check
```

- [ ] `swift test` is green.
- [ ] Both `swift build` invocations succeed.

> If you only have the Xcode Command Line Tools (not full Xcode), `swift test` needs the extra
> framework-search-path flags noted in `BUILD-APP.md`. Full Xcode runs it as-is.

## 4. Smoke-test the app bundle

```sh
bash app/setup-signing.sh            # one-time only: creates the "Kleoth Self-Signed" identity
bash app/make-app.sh release         # builds, signs, smoke-tests, installs to /Applications/Kleoth.app
pkill -x Kleoth 2>/dev/null; open -a Kleoth
```

- [ ] The build's smoke test passed (`smoke: PASSED`; `make-app.sh release` stops before installing if
      not). It runs the packaged app with this Mac's build folders out of reach, through its window and
      every Settings page: the crashes #17 and #22 only other Macs saw. CI runs it on every PR too.
      The screen has to be on (locked is fine), or its pictures are blank and it fails.
- [ ] App launches into the menu bar.
- [ ] Quick record → stop → a transcript appears in `~/Kleoth`.
- [ ] Settings opens; Usage / keys behave.
- [ ] After a Sparkle version bump or a change to signing: `bash app/updater-e2e.sh` ends
      `e2e: PASSED` (the updater end to end on copies, with a throwaway key; ~1 min).

`make-app.sh` signs with the local **"Kleoth Self-Signed"** keychain identity if present (so TCC
permission grants persist across rebuilds, and an update satisfies the installed app's signature),
else ad-hoc: Sparkle's helpers first, then Sparkle.framework, then the app (`app/codesign-app.sh`).
It bundles `Kleoth.icns`, every SwiftPM resource bundle and Sparkle.framework, runs
`app/smoke-test.sh` on a release build, then copies the app to `/Applications`
(`KLEOTH_NO_INSTALL=1` stops before that).

## 5. Build the DMG — self-signed tier (ships today)

```sh
KLEOTH_NO_INSTALL=1 bash app/make-dmg.sh     # builds, doesn't touch /Applications
(cd app/dist && shasum -a 256 Kleoth-<version>.dmg > Kleoth-<version>.dmg.sha256)   # step 10 reads it
```

If `marketing/positioning.json` changed since the last `bun marketing/sync.ts apply`, run
`bun marketing/sync.ts apply --no-remote` first: the DMG's *Read Me.txt* heading comes from it.

This runs `make-app.sh release` first (so the DMG always matches what runs), stages the app with an
`/Applications` symlink + a `Read Me.txt` + the volume icon, builds a compressed `UDZO` DMG, signs
the DMG (with "Kleoth Self-Signed", else ad-hoc), verifies it, and prints the size + SHA-256.

- [ ] Output: `app/dist/Kleoth-<version>.dmg`.
- [ ] Note the printed **SHA-256** — it goes in the GitHub release notes and the Homebrew cask.
- [ ] After step 11, install Kleoth from this DMG on each Mac, with no meeting, screen recording or transcription running.
- [ ] Gatekeeper line will say *"not notarized — other Macs must allow the first launch"* (expected
      until step 6).

## 6. Build the DMG — notarized public tier **[Developer Program]**

Once enrolled, `app/make-dmg.sh` auto-detects two environment variables and, when both are set,
produces a Gatekeeper-clean DMG:

- `KLEOTH_SIGN_IDENTITY` — a `"Developer ID Application: <Name> (<TEAMID>)"` identity. When set, the
  script re-signs the `.app` with the **hardened runtime + secure timestamp** (using
  `app/bundle/Kleoth.entitlements`) and signs the DMG with the same identity + timestamp.
- `KLEOTH_NOTARY_PROFILE` — a notarytool keychain profile. When set **together with**
  `KLEOTH_SIGN_IDENTITY`, the script runs `xcrun notarytool submit --wait` and `xcrun stapler staple`
  on the DMG.

One-time setup **[Developer Program]**:

```sh
# Create the Developer ID Application certificate in your Apple Developer account,
# then store notarization credentials as a reusable keychain profile:
xcrun notarytool store-credentials "<profile-name>" \
  --apple-id "<apple-id-email>" --team-id "<TEAMID>" --password "<app-specific-password>"
```

Then build:

```sh
KLEOTH_SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" \
KLEOTH_NOTARY_PROFILE="<profile-name>" \
bash app/make-dmg.sh
```

- [ ] **[Developer Program]** Script prints *"notarized + stapled"* and the final Gatekeeper line
      reads **"Gatekeeper: ACCEPTED (notarized)"**.
- [ ] If only `KLEOTH_SIGN_IDENTITY` is set, it Developer-ID-signs but does **not** notarize (the
      script warns about this) — set the profile too for a true public release.

## 7. Verify

```sh
hdiutil verify app/dist/Kleoth-<version>.dmg
shasum -a 256 app/dist/Kleoth-<version>.dmg
```

- [ ] Image checksum OK.
- [ ] On a *second* Mac (or a fresh user), the install works (the smoke test stands in for the crash
      part of this, not for Gatekeeper or permissions): self-signed → Open Anyway (macOS 15+) or right-click → Open (14);
      notarized → opens cleanly.

## 8. Update the changelog

- [ ] Move the `[Unreleased]` notes (if any) into a dated `[<version>]` section in
      `CHANGELOG.md` (Keep a Changelog format).
- [ ] Short and plain: one line per change, no selling, no bold headlines, no backstory. Always say, in
      one line, what data leaves the Mac and what the user must do by hand.

## 9. The in-app update feed

Every installed Kleoth (0.5.5 and later) reads
`https://github.com/ofcRS/kleoth/releases/latest/download/appcast.xml` once a day: the
`appcast.xml` attached to the newest release. Design: `docs/plans/2026-11-16-updater.md`.

```sh
bun app/make-appcast.ts            # → app/dist/appcast.xml, for app/dist/Kleoth-<version>.dmg
```

Run it after the **last** `make-dmg.sh`: the EdDSA signature covers the DMG's exact bytes, so a
rebuilt DMG needs a new feed (the release gate checks this). It signs with the Sparkle key in this
Mac's login Keychain; the first run shows a Keychain prompt for `sign_update`: **Always Allow**.

- [ ] It ends `==> wrote …/app/dist/appcast.xml` with the new version, and `EdDSA signature
      verifies against the app's SUPublicEDKey`. Any `REFUSED —` line names what to fix; nothing is
      written then (wrong or stale DMG, build number not above the published ones, no CHANGELOG
      section, a key that isn't the app's, a missing signature).
- [ ] The feed keeps the published items (read from the live URL), newest first.

**The signing key** lives only in this Mac's login Keychain (service `https://sparkle-project.org`,
account `ed25519`). Back it up once, never into the repo:
`app/.build/artifacts/sparkle/Sparkle/bin/generate_keys -x <file>` → a password manager, then delete
the file; on another Mac `generate_keys -f <file>`. Without it installed copies can't take updates
(the EdDSA signature is mandatory, `SUVerifyUpdateBeforeExtraction`) and need one manual reinstall.
Back up the "Kleoth Self-Signed" certificate too (`~/Library/Keychains/kleoth-codesign.keychain-db`):
the script refuses a DMG signed with anything else, since a new certificate resets every Mac's
permission grants.

## 10. Commercial info (positioning)

Every public copy of Kleoth's pitch comes from `marketing/positioning.json`
(see [`marketing/README.md`](../marketing/README.md)). A release is where it drifts, so:

- [ ] Read the new `CHANGELOG.md` section against `marketing/positioning.json` and the pages
      `docs/dictation.md`, `docs/meetings.md`, `docs/screen-recording.md`, `docs/ai-providers.md`:
      new jobs, a beta that graduated, a held-back claim that became true, a claim that stopped
      being true. Update the copy.
- [ ] Set `reviewed_for` in `positioning.json` to `<version>`.
- [ ] `bun marketing/sync.ts apply` — rewrites the README hero and download link, the cask
      `desc`/`version`/`sha256`, the Raycast description, the DMG Read Me heading, the images (if
      their text changed) and the GitHub About/topics.
- [ ] If `docs/assets/social-preview.png` changed: upload it (GitHub → Settings → General → Social
      preview; there is no API).
- [ ] `bun marketing/sync.ts check` passes; commit.

In a Claude Code session the `.claude/settings.json` hook runs this check before `git tag v…`
and `gh release create`, and blocks them until it passes. With `--release` (what the hook runs) it
also checks step 9's feed against the DMG, and it blocks a `gh release create` without
`app/dist/appcast.xml`.

## 11. Tag and publish the GitHub release

```sh
git tag -m "Kleoth <version>" v<version>   # signed, so it needs a message
git push origin v<version>

gh release create v<version> \
  app/dist/Kleoth-<version>.dmg app/dist/Kleoth-<version>.dmg.sha256 app/dist/appcast.xml \
  --title "Kleoth <version>" \
  --notes-file <(sed -n '/^## \[<version>\]/,/^## \[/p' CHANGELOG.md | sed '/^## \[/d'
    echo "SHA-256: \`$(cut -d' ' -f1 app/dist/Kleoth-<version>.dmg.sha256)\`")
```

- [ ] Release notes are the changelog lines plus the **SHA-256** from step 5/7, and nothing else that
      isn't needed. A known untested part goes in the PR, not here.
- [ ] The DMG, its `.sha256` and `appcast.xml` are attached. Without `appcast.xml` the latest
      release has no feed and **no installed Kleoth sees this or any later update**.
- [ ] The live feed names the new version:
      `curl -sL https://github.com/ofcRS/kleoth/releases/latest/download/appcast.xml | grep shortVersionString | head -1`.
- [ ] Installs older than 0.5.5 have no updater: update those Macs by hand once.

## 12. Update the Homebrew cask

- [ ] `packaging/homebrew/kleoth.rb` already has the new `version` and `sha256` (step 10's `apply`).
- [ ] Push to the tap repo (e.g. `homebrew-kleoth`). The `livecheck` block tracks GitHub Releases.
- [ ] **[Developer Program]** Once notarized, remove the self-signed `caveats` note from the cask.

## 13. Announce

- [ ] Link the release; note the first-launch step (Open Anyway) until notarized builds land.

---

### What's blocked on the Apple Developer Program

| Capability | Status today | Unblocked by |
| --- | --- | --- |
| Self-signed DMG, installable on this Mac / Open Anyway elsewhere | ✅ Ships now | — |
| In-app updates (Sparkle, EdDSA-signed, asks first) | ✅ From 0.5.5 | — |
| Developer ID signature (hardened runtime + timestamp) | ⛔️ | `KLEOTH_SIGN_IDENTITY` cert |
| Notarization + stapling (Gatekeeper-clean everywhere) | ⛔️ | `KLEOTH_NOTARY_PROFILE` + above |
| Drop the first-launch caveat from README, cask and DMG Read Me | ⛔️ | Notarized build |
