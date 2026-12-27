# The public texts about Kleoth

The short texts (About, README top, cask, Raycast, DMG, images) are in one file, and a script writes
them everywhere else.

## How to write them

Short and plain (the owner, 2026-12-23: "I don't like that everything you write looks like
marketing"). This holds for the README and the `docs/` pages too.

- Say what the app does, what it needs, and what leaves the Mac and to whom.
- No slogans, no bold headline claims, no calls to star the repo.
- No comparison with other products, and none named to describe Kleoth ("X-style", "alternative to X").
  A service Kleoth uses or connects to is named: ElevenLabs, OpenRouter, Claude Code, Zoom.
- Every sentence must be true in the version being released. Check it against the code. Not true yet:
  dictation on the Mac alone, a notarized build, `brew install`, trimming or sharing of recordings.
- Say a thing once. The README has what everybody needs; details are in the `docs/` pages.

| File | What it is |
|---|---|
| `positioning.json` | **The source.** Tagline, GitHub About/topics/homepage, the three jobs and their status, the line about the AI, short descriptions, image text, `reviewed_for`. |
| `sync.ts` | `check` reports drift, `apply` writes everything below, `hook` is the release gate. |
| `positioning.lock.json` | Written by `apply`: a fingerprint of the image text, so `check` knows when the images are stale. |
| `sync.test.ts` | `bun test ./marketing/sync.test.ts`: the hook's command parser (what counts as tagging or publishing a release). |

What `apply` writes from it:

- `README.md`: the block between `<!-- positioning:start -->` and `<!-- positioning:end -->`, and
  the download link between `<!-- release:start -->` and `<!-- release:end -->` (version, size and
  SHA-256 from `app/bundle/Info.plist` and `app/dist/`)
- `docs/assets/hero.png` and `docs/assets/social-preview.png`, via
  `app/branding-src/readme-images/generate.swift`
- `packaging/homebrew/kleoth.rb`: `desc`, and `version` + `sha256` from `app/dist/`
- `integrations/raycast-extension/package.json`: `description`
- `app/make-dmg.sh`: the DMG's *Read Me.txt* heading
- GitHub: the repo's About text, homepage and topics (`gh repo edit` and the topics API; skip with
  `--no-remote`)

The rest of the README and the pages `docs/dictation.md`, `docs/meetings.md`,
`docs/screen-recording.md`, `docs/ai-providers.md`, `docs/after-meeting.md` and `docs/cli.md` are
written by hand. `check` can't see into them, so the release review below
covers them.

```sh
bun marketing/sync.ts check              # what's stale (exit 1 if anything)
bun marketing/sync.ts check --offline    # without the live GitHub About/topics
bun marketing/sync.ts apply              # write it all, including GitHub
bun marketing/sync.ts apply --no-remote  # files only
```

## Every release

The release gate is `reviewed_for`. The copy can't be generated from a changelog, so the gate
makes a person (or Claude) review it. `check` fails while `reviewed_for` is not the version in
`Info.plist`. The Claude Code hook in `.claude/settings.json` runs that check before any
`git tag vX.Y.Z` or `gh release create` (also through `git -C`, `gh -R`, `env`, subshells) and
blocks it until it passes. It also requires everything `apply` writes to be committed, and it
blocks when the check itself errors. `docs/RELEASING.md` has the
same step for releases cut by hand, and the `announce-release` workflow warns if the live
About/topics don't match after a release.

1. Read the new `CHANGELOG.md` section against `positioning.json`, the README and the `docs/` pages:
   - A new job or a big new capability? Add it to `jobs`, the About text and the topics, and give
     it a page.
   - Something left beta? Change its `status`, and drop "beta" from its page and the README section.
   - A limit gone? Take it out of the text.
   - A limit added, or a claim no longer true? Take it out.
   - Features described as "from the next release" that this release ships? Drop the qualifier.
2. Set `reviewed_for` to the new version.
3. After `bash app/make-dmg.sh`, run `bun marketing/sync.ts apply`. That writes the copy, the
   download link, the cask version and SHA, the images if their text changed, and the GitHub
   About/topics.
4. If the pill changed this release, re-render the pill demos: `bash app/branding-src/demo/make-demos.sh`
   (the real pill on a drawn stage; nothing is captured from the screen). If the window, the page of a
   meeting or a call, or the menu bar window changed, make their pictures again, light and dark:
   `bash app/branding-src/demo/make-app-demos.sh` (invented meetings, no window on the screen).
   Look at each one. One picture or film per job is enough.
5. The images need `app/branding-src/Kleoth.iconset`, which is not in git: `iconutil -c iconset
   app/bundle/Kleoth.icns -o app/branding-src/Kleoth.iconset`. If `social-preview.png` changed, upload it by hand: GitHub → Settings → General → Social
   preview. GitHub has no API for it; `check` and `apply` remind you.
6. Commit, then tag and release.

## The Kleoth landing page on shck.dev

Live at **shck.dev/apps/kleoth**, on the Astro site in `~/projects/shck.dev`. That site also
receives a `tool-release` dispatch from `.github/workflows/announce-release.yml`, rebuilds
`/changelog` and drafts a release post. From the plan of 2026-09-24, not checked since the page
went live (`github.homepage` is still empty):

- Feed it from `positioning.json` (fetched at build time, or sent in the dispatch payload) so it
  can't drift from the README.
- Set `github.homepage` here to its URL, and `apply`.
- shck.dev still calls Kleoth a meeting recorder in three hand-written places: the `kleoth` blurb
  in `src/site.config.ts` `TOOLS`, `SITE.description`, and the hero sentence in
  `src/pages/index.astro`.
