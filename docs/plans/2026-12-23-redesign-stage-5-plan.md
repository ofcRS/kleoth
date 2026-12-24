# Redesign stage 5: The cover

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. One builder per task, one
> independent reviewer for the branch. Steps use checkboxes.

**Goal:** A meeting opens on a 190 pt band of its picture. Scrolling up shows the whole picture, scrolling down leaves a slim
bar with the title.

**Architecture:** Where the page rests, what a change of shape does to the offset and when the bar shows is pure code in
KleothCore with tests. In the app one object, `MeetingPageScroll`, owns the offset and corrects it inside the layout pass.
The picture and the bar get a file each. The `page` script checks it, the `cover` script takes the pictures.

**Tech stack:** Swift 6.4, SwiftUI, AppKit, Swift Testing, bash, bun. No new dependency.

**Spec:** `docs/plans/2026-12-23-redesign.md`: §4.3, §8 stage 5, §9, §10. Mockups:
`.scratch/redesign/mock/d-mix-cover-rest.png`, `d-mix-cover-scrolled.png`. Line numbers are for `3ba7a38` (0.12.0).

**Trial:** done, 2026-12-24, an app of its own outside the repo. MacBook Air M1, macOS 26.6.2, load 1.3 to 4.8 for every
timing. "Old look" is the same trial linked against 14.4 and run on macOS 26. It is not macOS 14 or 15.

**Reviewed** the same day, corrected here: the place is kept when the page gets shorter, the bar has a width, the checks fit
the real window (sidebar 300 pt). The numbers below were measured again after that, with the output saved. What was only looked
at in a picture says so.

## Global Constraints

- macOS 14.4. No `ScrollPosition`, no other macOS 15 call without a way for 14.
- The app is complete after this stage. The window is still "Meeting History" with today's list.
- The transcript stays a plain `VStack`. `.scrollTargetBehavior` is not used (see Snap).
- Nothing about drawing a cover changes: engines, prompts, `cover.json`, what is sent. Nothing new leaves the Mac.
- Every text is in `Setup/MeetingText.swift`, with a test. No emojis.
- The repo is public: invented names only. Never read `~/Kleoth`, the Keychain, `.env` or `config.json`. Never touch the
  installed app. No window is ordered to the front.
- A new KleothCore file is invisible to a warm app build until `rm -f app/.build/arm64-apple-macosx/debug/description.json`.
- `CHANGELOG.md` is edited in Task 5 only.

## Decisions

W: width of the column. V: height of the page, from the window's top. H: height of the whole picture. B: 190, or H if that is
less. s: offset, 0 = whole picture. Rest = H − B.

**The idea works as designed.** The first state ever drawn is at rest, with the title at 206 pt. The same for an hour of
transcript, a short meeting, an old square cover, a picture that arrives 0.4 s later, and one meeting chosen after another. A
film from the window server (a look every 5 to 7 ms) saw no other place and no empty frame. The design's fallback, a page
that is invisible for up to 100 ms, is not needed.

**Who sets the offset.** Marker views behind the page and its parts call `settle()` from their own `setFrameSize`; the page's
finds the `NSScrollView`. Not from the document's `frameDidChange`: that comes before SwiftUI has placed the views.
W is the marker's width, not the document's: on macOS 26 the document also lies under the sidebar.

**AppKit moves the page too.** When the document gets shorter than the page is scrolled, AppKit moves the clip at once, before the
markers have their new size. That is not the reader. So the owner remembers four things: W, the clip's height, the document's
height and the head. A `boundsDidChange` while one of them differs is AppKit's and is not noted. `settle()` also runs when the
clip's frame changes: a lower window changes no marker. The offset that is kept is the one before it was cut to the page's end,
so narrow and wide again ends where it began. Without this a short meeting with a cover, 1,100 to 860 pt and back, was at 121
instead of 256, and an hour read at its end was 4,928 pt off. With it both are exact.

**A part that only moves says nothing.** A marker reports a new size, not that a view around it moved. So the place of the first
text is worked out from two heights that are reported: the picture's box (`.picture`) and title, facts and state lines (`.top`).

**One layout pass has several steps.** The document gets its height first, then the page, then its parts, and in between a view is
still converted to where it was. The first build settled in between and was wrong: a short page 1,100 to 1,080 pt went to 232.5
for 244, a swipe while blocks were drawn lost 72 of 240 pt, a second cover moved the text by 214 pt. So `settle()` waits until
document, page, picture and the first text agree. The last part to report finds them so, also when a lower cover and a new line
leave the page as high as it was.

**Another cover, as high as the old one** (1,536 × 864 and 1,365 × 768) gives no part a new size, so nothing reports. The page
compared the pictures' shapes and took the reader's next scroll for AppKit's: 4,600 went back to 4,000. It compares the heights now.

| Way | Opening | Window 1,100 to 860 pt, at rest | Verdict |
|---|---|---|---|
| Marker and `setBoundsOrigin` in the layout pass | right in the first commit | the title moves 0 pt | taken |
| `ScrollViewReader.scrollTo` in `onAppear` | right in the first commit | 135 pt | nothing keeps it |
| `defaultScrollAnchor` | wrong, then jumps with the transcript's blocks (title at 411, −570 … −7,592 pt) | 135 pt | out |
| `contentMargins(.top, H)` | title at 462 pt | 135 pt | out; a click on a time also lands 745 pt off |

**Width changes**, an hour of transcript. At rest, half way up, at the top, 120 pt below rest, 9,000 pt down, 40 steps of 20 pt
each: wrong after a step 0, wrong when committed 0, picture off by 0.0 pt. A short meeting is the harder case, see above. Also with scroll bars that always show, and when the sidebar is hidden or
shown. A step costs 0.21 s with an hour of transcript, 0.19 s without a cover: the text costs, not the picture.

**What is read stays where it is.** The design adds H − 52 when a cover arrives. That is not enough: "Drawing a cover…" goes
at the same moment, a title can get a second line, and there are 16 pt of air under a picture. So below rest the page holds on
to a marker at the first text under the facts, state lines and cards. A cover arrives, changes its shape, is removed: that text
moved 0.0 pt, on film too.

**Snap: none. The page stays where it stops.** Every place shows the exact middle of the picture, so no place looks wrong.

- Snapping to rest or top breaks a plain mouse wheel: three notches up from rest should end 60 pt higher and end at rest. A short swipe springs back.
- A softer rule, a throw from below stops at rest, worked (it stopped at rest instead of 15 to 30 pt above) but needs
  `.scrollTargetBehavior`. With it a step of a width change is laid out twice: 0.37 s instead of 0.19 s with an hour of
  transcript.

**Keys: rest is a stop on the way up.** Home, Page Up and ↑ stop at rest when they would pass it. Pressed again, they go on to
the picture. So Home is where the meeting opened, Home twice is the whole picture. AppKit's own `pageUp` went from 100 pt
below rest to the top of the picture. Page Down keeps 10 + 78 (player) + 52 (bar) pt of the last screen: it moves 620 of the
630 pt that can be read, so no line is skipped.

**A click on a time, then Home.** SwiftUI's animated `scrollTo` started a second time after Home and brought the page back, 6 of 40
times; not animated, 0 of 40. So SwiftUI only finds the turn and the way there is animated here (`glide`): 0 of 40.

**A jump during a jump.** ⌥→ four times quickly ended at a wrong turn, 10 of 36 times: a step of the first way was taken for the second
jump. `glide` stops what still runs. A cover that came during a jump stopped it short, 22 of 40 times: SwiftUI finds the turn
again. Both 0 now.

**Copy and "…" on a cover.** The glass follows the picture up to 3 s later. A menu with `.menuIndicator(.hidden)` keeps its old
colour then: "…" was black on black (contrast 1.1). Without the modifier it has a small arrow and 14.6. The bar's width still fits.

**The scroller** begins under the bar (`contentMargins(.top, 52, for: .scrollIndicators)`), or the hole in the mask cuts its knob.

**Toolbar.** Hiding its background is not enough. On macOS 26 a blur over the top 52 to 80 pt washes the band out once s > 0;
`scrollEdgeEffectHidden`, a soft edge and no edge at all don't remove it. In the old look the band's top is grey.
`titlebarAppearsTransparent = true` clears both. All seen in pictures.

**The title in the bar.** The window keeps its title (Window menu, Mission Control, VoiceOver) but doesn't show it:
`titleVisibility = .hidden`. SwiftUI shows it again with every new meeting and every new title, so it is observed and hidden
again. `toolbar(removing: .title)` needs macOS 15. Without a title the buttons jump to the left; `ToolbarItem { Spacer() }`
before them keeps them right. Both settings belong to the window, so they are given back when the last meeting page in it
goes. The new page comes before the old one leaves, so pages are counted (tried: Dictations gets its title back).

**Slim bar.** Clicks in the top 52 pt go to the toolbar, never to the page. A bar drawn in the page can't be clicked. So:

- Thumbnail and title are a button in a toolbar item, `.navigation`, on macOS 26 with `sharedBackgroundVisibility(.hidden)`.
  No `Spacer` inside its label: AppKit then takes the whole item for a space.
- Its width is worked out: W − 190, with the sidebar hidden W − 340, at most 560; under 160 only the thumbnail, 50. Hidden
  means that the page starts less than 100 pt from the window's left edge. With a fixed 560 pt, Copy and "…" were cut off
  from 1,020 pt of window down. With this they stay right from 1,100 to 760 pt, and to 460 with the sidebar hidden.
- When the window gets much narrower in one step, AppKit puts items behind a » before the bar has its new width, and doesn't
  look again (760 to 620 pt without the sidebar). After a new width the item is laid out and its priority changed, which makes
  AppKit look; the low priority also keeps Copy and "…" and drops the bar first (`fitBar`).
- The bar's surface is a hole in the page's mask, as stage 4 does under the player, plus a hairline. A painted bar has another
  colour than the page, which the desktop picture tints (read off a picture, dark: 30, 30, 30 beside 36, 41, 41).
- A click goes to rest, without a cover to 0.

**The picture is a button.** `onTapGesture` got no clicks between 52 and about 108 pt when the window touched the screen's top.
A `Button` with `.plain` works on the whole visible picture below the toolbar.

**Below macOS 26** the two toolbar buttons have no glass, and "Copy" is hard to read on a dark sky. There a gradient lies over the
top 84 pt of what is seen of the picture: the window's colour at 85 to 80 % behind the buttons, then down to clear. It belongs to the picture's box and is cut
with it: it leaves with the picture and never lies over the text.

**Reduce Motion.** As designed: the same crop at rest, no slide, no stretch, the still copy fades over 40 pt. Half way through
the fade both pictures are seen at once (seen only in a picture, with Reduce Motion imitated).

**VoiceOver.** "Read after the title" needs sort priorities: title 2, cover 1, the rest 0. With a lower one the cover came after
the whole transcript. Read from the trial's accessibility tree.

**Picture cost.** Its shape comes from the decoded picture, which the page needs anyway: no second reading of the file's
header. Decoding 1536×864: 29 ms the first time,
then 6 ms; 5 MB. 1024×1024: 5 ms, 4 MB. Once per picture, not per width. `CoverThumbnailCache` and its 2,048 px stay.

### Cases

"Trial": measured there, the output is saved. "Arithmetic": only a core test.

| Case | What happens | Proof |
|---|---|---|
| Opens; another meeting is chosen | at rest; the old place is not kept | trial |
| Cover 16:9 | H = W × 9/16: 468 at 832 pt, rest 278 | trial |
| Square | H = W: 832, rest 642 | trial |
| Taller than square | H = W, cut equally at top and bottom | arithmetic |
| Flat, H under 190 | B = H, rest 0, nothing to scroll up to | arithmetic |
| H taller than the window | the bottom of the picture is a scroll away; a click shows it whole | trial, a picture |
| Short meeting | rests, scrolls only up, never gets the bar | trial |
| Short meeting, window narrower, lower, back | at rest | trial |
| Width changes at rest / above / below | rest / same share of rest / same text at the same height | trial |
| Width changes at the page's end | the end, and back where it was | trial |
| Cover arrives, s ≤ 4 | goes to rest; the title moves from 52 to 206 pt | trial |
| Cover arrives, s > 4 | the text doesn't move; the bar has a thumbnail if s is far enough | trial |
| New cover, same shape | changes in place, nothing moves | arithmetic |
| New cover, another shape | the width rule | trial |
| Cover removed | at or above rest: 0; below: the text doesn't move, not under 0 | trial |
| No cover | 52 pt for the toolbar, opens at 0, bar at s > 4 | trial |
| The transcript is still being drawn while you scroll | nothing corrects you | trial |
| File can't be read | quiet 190 pt band, no scrolling up, no Quick Look; the menu still has Remove Cover; bar without thumbnail | arithmetic |
| Click on a time, following | the turn at a third of the height, 250 pt under the top at V = 760, clear of the bar | trial |
| Pulled past the top | stretches from its bottom edge. On macOS 26 its left edge shows through the sidebar's glass meanwhile | trial, a picture |
| Sidebar hidden | the band is also under the window's three buttons; the bar starts beside them | trial, a picture |

## Where everything goes

| Today | New place | Change |
|---|---|---|
| Band, W ÷ 2, 200 to 400 pt high | band of 190 pt, the whole picture above | |
| Slower scrolling of the picture (0.35, 80 pt hidden) | s ÷ 2, nothing hidden | |
| Stretch past the top | same | |
| Click on the picture: Quick Look, closes when the picture changes or goes | same | a `Button`; the top 52 pt belong to the toolbar |
| Right-click: Cover menu | same | |
| "…", Cover | same | |
| Help and VoiceOver: legend, "Meeting cover, show full size" | same | read after the title |
| Dragging the picture out | there is none today, and none now | |
| "Drawing a cover…", "Drawing a new cover…", "No cover: *reason*", ✕ | same line under the facts | when it comes or goes, what you read no longer jumps |
| Rating row after the tasks, Not now, Rate This Cover… | same | |
| Info button: look and engine, "None. The meeting looked personal." | same | |
| File that can't be read: a grey band | same, 190 pt | |
| Covers off: no picture, no gap | same | |
| Meeting's title in the window's bar | in the slim bar, once the page's title is under it | still the window's title elsewhere |
| Copy, "…" | same place | over the picture |
| Pictures in the list | same | not touched |
| `CoverHeroGeometry` and its tests | gone | `CoverPlace` |

## States

| State | Band | Bar |
|---|---|---|
| Cover | at rest | from H − s < 52, thumbnail; the title once the page's title is under it |
| First cover being drawn | none; line under the facts | without thumbnail |
| New cover being drawn | the old one stays | old thumbnail |
| Drawing failed, skipped, removed, covers off | none, or the old one | as above |
| File can't be read | grey, 190 pt | without thumbnail |
| Demo | the folder's pictures; in the scripts a click opens nothing | same |

Column of 792 pt (window 1,100, sidebar 300): H 446, rest 256. Of 440 pt: H 248, rest 58. Thumbnail 50 × 28, corner 5. Title 13
semibold, one line, cut at its end.

## Texts

| Function | Text |
|---|---|
| `backToTitle` | Back to the title (VoiceOver and help of the bar's button) |

Everything else is as it is.

## Known limits

- The top 52 pt of the band don't open Quick Look. 138 of 190 pt can be clicked at rest.
- Covers are 1536 px wide. On a Retina screen a column over 768 pt enlarges them: 1.4 times at 1,100 pt, 2.1 at 1,600.
  Sharper ones would have to be drawn bigger, which is not this stage.
- Under 744 pt of column the text wraps anew when the width changes, so further down in a transcript another line is at the
  top, as today.
- What changes between the first text and the line you read (Show All, the rating row) still moves the line, as today.
- A throw from far below can end inside the picture.
- The gradient below macOS 26 stays at the window's top while the picture is there and is cut with it. Fixed to the picture itself
  it would be in the middle of it once scrolled up.
- A cover that arrives during a jump (0.2 s) renews the jump. Home or a click on the slim bar in the next 0.15 s or so can then
  end at the turn instead of the title; a second Home puts it right. Without the renewal any cover during a jump could stop it
  up to 2,100 pt short, so it stays (`MeetingPageScroll.swift:115`).
- A jump without animation that starts while an animated one runs can lose to it (`MeetingPageScroll.swift:374`). Seen only by
  calling the two directly, 0 of 36 through the page. `stop()` before it is the likely fix, untested.

## Review Focus

1. **A cover arrives while you read.** Pinned by `CoverPlaceTests.aCoverThatArrivesLeavesTheTextWhereItIs` (Task 1) and the
   `page` script (Task 4).
2. **The first frame.** Every state committed for a chosen meeting is at rest. Pinned by the `page` script (Task 4).
3. **The offset fights nobody:** scrolling by hand, following, a click on a time, a transcript still being drawn. `settle()` changes
   the offset only when the page's shape changed.
4. **The title bar is given back.** Dictations and Recordings show their titles and a normal toolbar after a meeting. Pinned by the
   `page` script (Task 4).
5. **`contentInsets.top` is 0 now.** Everything that added it: following, keys, the demo.

## Order

| Wave | Tasks | Notes |
|---|---|---|
| 1 | 1 | core only |
| 2 | 2, then 3 | both change `MeetingDetailView` |
| 3 | 4 | checks and pictures |
| 4 | 5, then 6 | in order |

Branch `feature/redesign-5-cover` from `main` and this plan. One builder can do 1 to 5.

---

### Task 1: The arithmetic, in core

**Files:**
- Create: `Sources/KleothCore/Covers/CoverPlace.swift`, `Sources/KleothCore/Covers/CoverPageOffset.swift`
- Test: `Tests/KleothCoreTests/CoverPlaceTests.swift`, `Tests/KleothCoreTests/CoverPageOffsetTests.swift`
- `CoverHeroGeometry` stays until Task 3.

**Interfaces, produced:**

```swift
public struct CoverPlace: Sendable, Equatable {
    public enum Head: Sendable, Equatable { case none, unreadable, picture(aspect: CGFloat) }
    public enum Place: Sendable, Equatable { case rest, above(share: CGFloat), below }
    public static let bandHeight: CGFloat = 190, bar: CGFloat = 52, fade: CGFloat = 40
    public init(width: CGFloat, head: Head)
    public let height: CGFloat                       // 52, 190, or H
    public let band: CGFloat                         // B; 52 without a cover
    public let rest: CGFloat
    public func place(at offset: CGFloat) -> Place
    /// The page has this shape now. `textMoved`: how far the first text moved in the document.
    public func offset(keeping place: Place, from offset: CGFloat, textMoved: CGFloat) -> CGFloat
    public func showsBar(at offset: CGFloat) -> Bool
    public func pictureMove(at offset: CGFloat, reduceMotion: Bool) -> CGFloat
    public func stretch(at offset: CGFloat, reduceMotion: Bool) -> CGFloat
    public func stillCopyOpacity(at offset: CGFloat) -> CGFloat
    /// Home, Page Up, ↑: never past rest in one press.
    public func stop(from: CGFloat, wanted: CGFloat) -> CGFloat
    /// Of the bar's button: 50 is only the thumbnail.
    public static func barWidth(column: CGFloat, isSidebarHidden: Bool) -> CGFloat
}

/// Who moved the page, the reader or AppKit, and where it belongs after a change.
public struct CoverPageOffset: Sendable, Equatable {
    public struct Shape: Sendable, Equatable { public var width, visible, page: CGFloat; public var head: CoverPlace.Head }
    /// The clip moved. Nothing is noted while the shape isn't the one of the last `settle`: AppKit cut it.
    public mutating func moved(to offset: CGFloat, _ shape: Shape, text: CGFloat)
    /// The page was laid out. Nil: it is where it belongs.
    public mutating func settle(at offset: CGFloat, _ shape: Shape, text: CGFloat) -> CGFloat?
}
```

- [ ] **Step 1: Failing tests**

```swift
private let wide: CGFloat = 16.0 / 9
private func page(_ width: CGFloat, _ aspect: CGFloat = wide) -> CoverPlace { .init(width: width, head: .picture(aspect: aspect)) }

@Test(arguments: [(832.0, 16.0 / 9, 468.0, 278.0), (440, 16.0 / 9, 248, 58), (1_100, 16.0 / 9, 619, 429),
                  (832, 1, 832, 642), (832, 0.75, 832, 642), (440, 4, 110, 0)])
func aPictureRestsWithItsBandAtTheTop(width: Double, aspect: Double, height: Double, rest: Double) {
    #expect(page(width, aspect).height == height && page(width, aspect).rest == rest)
}
@Test(arguments: [0.0, 70, 139, 278, 400, 468])
func whatIsSeenIsTheMiddleOfThePicture(offset: Double) {
    let below = page(832).pictureMove(at: offset, reduceMotion: false)     // cut at the bottom
    #expect(offset - below == below)                                      // cut at the top
}
@Test func aCoverThatArrivesLeavesTheTextWhereItIs() {
    let before = CoverPlace(width: 832, head: .none)
    #expect(page(832).offset(keeping: before.place(at: 60), from: 60, textMoved: 392) == 452)
    #expect(page(832).offset(keeping: before.place(at: 3), from: 3, textMoved: 392) == 278)
}
```

- [ ] **Step 2: More failing tests**

| Test | Expected |
|---|---|
| `aWidthChangeKeepsTheShareAboveRest` | 139 at 832 pt becomes 214.5 at 1,100, and 139 again |
| `belowRestTheTextStays` | 3,000 at 832 pt, text moved by 151: 3,151 at 1,100; by −151: 3,000 again |
| `aRemovedCoverGoesToTheTop` | at 278, 100 and 0: 0. At 452 with the text moved by −432: 20. Never under 0 |
| `belowRestNeverEndsAboveIt` | 300 at 832 pt, a square cover arrives, text moved by 0: 642 |
| `restHasATolerance` | 277.6 and 278.4 are at rest, 276 is not; without a cover 4 is, 5 is not |
| `theBarComesWhenLessThan52PointsAreLeft` | at H − 52 no, at H − 51 yes; without a cover 4 no, 5 yes; unreadable: 138 no, 139 yes |
| `anUnreadableFileHasABandAndNothingAbove` | height 190, rest 0 |
| `homeAndPageUpStopAtRest` | from 9,000 wanted 0: 278; from 278 wanted 0: 0; from 200 wanted 0: 0; from 9,000 wanted 8,380: 8,380 |
| `reduceMotionMovesNothing` | move 0; stretch 1 at −60; copy 1 at rest and below, 0.5 at rest − 20, 0 at rest − 40 |
| `pulledPastTheTopItStretches` | at −46.8 with H 468: 1.1; at 0 and below: 1 |
| `brokenNumbers` | width 0, aspect 0 or not a number, offset not a number: finite results, no height under 0 |
| `theBarLeavesRoomForTheButtons` | 792: 560; 652: 462; hidden 960: 560; 700: 360; 440: 50 |

`CoverPageOffsetTests` plays AppKit: it cuts the offset to the shorter page and calls `moved` before `settle`.

| Test | Expected |
|---|---|
| `aShortPageStaysAtRestWhenItGetsNarrower` | 792 to 552 pt and back: 121, 256 |
| `aLowerWindowMovesNothing` | clip 760 to 600 and back, short page: 256 |
| `theEndIsLeftAndFoundAgain` | hour at its end, wider: the new end; back: where it was |
| `aPageThatGrowsAfterACutStaysPut` | cut, then more transcript: no correction |
| `theReaderIsNotCorrected` | scrolled by hand while blocks are drawn: nil |
| `aCoverAfterARemovedOneOpensAtRest` | from 300 with a cover, removed, a new one: rest |
| `pulledPastTheTopIsLeftAlone` | −40 while blocks are drawn: nil |

- [ ] **Step 3:** `swift test --filter Cover`. Expected: FAIL. Implement. Run again: PASS. `swift test`: all pass.
- [ ] **Step 4: Commit** `git commit -m "Where a meeting's cover rests"`

---

### Task 2: Who sets the offset

**Files:**
- Modify: `Views/Meeting/MeetingPageScroll.swift`, `Views/MeetingDetailView.swift:188-226,256-291`, `DemoPage.swift:66-77`,
  `DemoDirector.swift:872-930`

**Interfaces:**
- Consumes: `CoverPlace`.
- Produces: `MeetingPageScroll.head: CoverPlace.Head` (set in `body`), `goToRest()`, `rest: CGFloat`, and `bar: MeetingBarModel`
  with `isShown`, `showsTitle` and `maxWidth`, published only when they change. `MeetingPageMarker` gets the parts `.picture`,
  `.top` and `.title`; all but `.transcript` call `settle()` from `setFrameSize`.
- `MeetingCover`: file, decoded picture and `head`. The reviewed plan had `CoverThumbnailCache.aspect(url:)` for the shape; the
  picture is decoded anyway, so there is one source.

- [ ] **Step 1: Layout.** The page starts at the window's top: `.ignoresSafeArea(edges: .top)` on the scroll view. First a box as high as
      `CoverPlace.height`, by a `Layout` that takes the width it is offered, so always visible scroll bars are right. Under it the
      parts, at least V − B high. Until Task 3 the box holds today's picture.
- [ ] **Step 2: Parts in two groups.** Title, facts, lines and cards, with the `.top` marker behind them; then the rest.
- [ ] **Step 3: `settle()`.** `CoverPageOffset` decides; `setBoundsOrigin` and `reflectScrolledClipView` do it. Called by the markers and
      by the clip's `frameDidChange`. A `boundsDidChange` that isn't our own goes to `moved`. `bar.maxWidth` is set here.
- [ ] **Step 4: Keys.** `stop(from:wanted:)` for Home, Page Up and ↑. Page Up and Down by our own distance, animated as AppKit does, not
      animated with Reduce Motion. 52 pt more overlap than today. `transcriptIsOnScreen` leaves out the top 52 pt.
- [ ] **Step 5: Demo.** `DemoPage.offset` and `DemoDirector`'s helpers are measured from the picture's top. "At rest" is
      `MeetingPageScroll.rest`: where `meetingScript` starts and where it scrolls back to.
- [ ] **Step 6:** `swift build --package-path app`; the `page` script passes. **Commit** `git commit -m "The meeting page owns its place"`

---

### Task 3: Picture, bar and title bar

**Files:**
- Create: `Views/Meeting/MeetingCover.swift` (picture), `Views/Meeting/MeetingPageBar.swift` (bar, its button, the window)
- Rename: `Views/MeetingCoverBand.swift` to `Views/MeetingCoverMenu.swift`; it keeps only the menus
- Modify: `Views/MeetingDetailView.swift`, `Views/Meeting/MeetingPageHeader.swift` (marker, sort priority),
  `Sources/KleothCore/Setup/MeetingText.swift`
- Delete: `Sources/KleothCore/Covers/CoverHeroGeometry.swift`, `Tests/KleothCoreTests/CoverHeroGeometryTests.swift`

- [ ] **Step 1: Picture.** Slide, stretch and still copy by `.visualEffect` with `.frame(in: .scrollView)`, as today, with the numbers of `CoverPlace`. A plain
      `Button`; context menu, help and legend as today; sort priority 1. A file that can't be read: no button.
- [ ] **Step 2: Bar.** The mask in `MeetingDetailView.fade` gets a 52 pt hole at the top while `bar.isShown`, in a view of its own that alone
      watches the bar; a hairline under it. `MeetingBarButton` in the toolbar: thumbnail through the cache at 100 px, the title with
      `showsTitle`, as wide as `bar.maxWidth` at most.
- [ ] **Step 3: Window.** A small view in the page's background counts the meeting pages in its window. The first sets
      `titlebarAppearsTransparent`, `titleVisibility = .hidden` and its observer; the last one gone sets both back. `ToolbarItem { Spacer() }`
      before Copy.
- [ ] **Step 4: Below macOS 26:** the gradient in the picture's box, at the window's top while the picture is there; it takes no clicks.
- [ ] **Step 5:** Test for `backToTitle`. `swift test`, `swift build --package-path app`. **Commit**
      `git commit -m "The cover rests as a band, with a slim bar"`

---

### Task 4: Lasting checks and pictures

**Files:** `DemoPageChecks.swift`, `DemoPage.swift`, `DemoDirector.swift:154,337-378`, `DemoMeetingPictures.swift`,
`app/branding-src/demo/make-pages-data.ts`

- [ ] **Step 1: Data.** December 2025: an hour with a cover, a square cover (1024×1024), a cover and three sentences, a `cover.jpg` that
      is no picture. Invented, as the others. Day 113 stays without a cover: its checks measure from 0.
- [ ] **Step 2: `DemoPage`.** Its window ignores `setFrame`, or the hosting view would change it. `resize(to:)` sets `pinned`. The first
      check is that the column got another width. `click` and `find` measure from the frame as it is then.
- [ ] **Step 3: `DemoDirector`.** `measureSections` leaves out the top 52 pt, `scroll(toSection:)` stops 52 + 14 pt above the title. The
      `meeting` script runs once.
- [ ] **Step 4: `page` script.** What is expected comes from `CoverPlace` and `MeetingPageScroll.rest`, never a number of the trial: the
      sidebar is 300 pt, so a window of 1,100 has a column of 792 and rests at 256. `DemoPage` gets `states`: a run loop observer before CoreAnimation's commit that notes offset and width of
      every state. A cover arrives by a changed `RecentMeeting` in memory; the folder is not written to. A click on the picture is noted
      instead of opening Quick Look: the panel would come up on the user's screen.

| Check | Expected |
|---|---|
| Open the hour, a short one, the square one; then four quickly one after another | every state is at rest |
| Width 1,100 to 760 and back in steps of 20: the short one at rest; the hour at rest, half way up, at the top, 120 pt below, 9,000 down, at the end | each state as `CoverPlace` says; back where it was |
| Height 760 to 600 to 960 and back, the short one and the hour, at rest | at rest |
| A cover arrives, changes to a square one, goes; at 0, 60, 6,000 pt and the end; once with "Drawing a cover…" | the first text stays within 0.5 pt, or the page is at rest |
| Home from the transcript, Home again; Page Up from 100 pt below rest | rest, 0; rest |
| Page Down from rest, the hour | V − 140 further |
| Swipe up while the hour is still drawn | the offset is the swipe's, no correction |
| Click on the band, on the whole picture, on the bar | noted, noted, at rest |
| The bar at H − 52 and H − 51 of the hour, and in the short meeting | no, yes, never |
| The bar's colour beside the page's, light and dark | equal |
| Dictations after a meeting, and back | its title is shown and the title bar isn't clear; hidden and clear again |
| Copy and "…" with a title of 120 characters, window 1,100, 960 and 760, and 1,100 to 460 with the sidebar hidden | in the window's right corner |
| Window 960×640, a cover, at rest (design §1.1) | the first three tasks are seen whole, above the player |
| The list scrolled under its header, title bar clear | no row shows through |

- [ ] **Step 5: See each check fail once:** without `settle()`, without the cut offset, without the title's observer, with a painted bar, with AppKit's `pageUp`.
      Note it in the commit.
- [ ] **Step 6: `cover` script.** Light and dark: at rest, half way up, 0, H − 40, H + 300; the square one at rest and at 0; short;
      unreadable; no cover at 0 and 200; 960×640 at rest. Also windows of 460 and 1,400 pt without the sidebar, and Reduce Motion at rest, −20 and half way up.
      `pages`: the pages drawn whole stay at rest.
- [ ] **Step 7: Run** both under `caffeinate -d -u -i -s` (with the display off the window server gives empty pictures) and look at every
      picture beside the mockups. Once more with the app linked for 14.4, for the old look.
- [ ] **Step 8: Commit** `git commit -m "Checks and pictures of the cover"`

---

### Task 5: Documents and full check

**Files:** `CHANGELOG.md`, `CLAUDE.md` (the views' list, "Presentation" under Meeting covers, the gotcha about `contentInsets.top`, one State
line), `docs/plans/2026-12-23-redesign.md` (the places in the last table).

- [ ] **Step 1: Changelog**
  - Changed: "A meeting opens on a band of its cover. Scroll up for the whole picture."
  - Added: "A slim bar with the meeting's title while you read. A click goes back to the title."
  - Changed: "Home goes to the title, pressed again to the whole cover."
  - Fixed: "A cover that arrives while you read no longer moves the text."
- [ ] **Step 2: `CLAUDE.md`.** `CoverPlace`; who sets the offset, and from where; no `.scrollTargetBehavior` (each width is laid out twice); the
      clear title bar and its observer; clicks in the top 52 pt; a hole, not a colour; `contentInsets.top` is 0.
- [ ] **Step 3: Tick off** "Where everything goes", "Cases" and "States" against the code and a picture.
- [ ] **Step 4: Full check**

```bash
D=$(mktemp -d)
swift build && swift test
swift build --package-path app && swift test --package-path app
KLEOTH_NO_INSTALL=1 KLEOTH_SMOKE_FRAMES="$D/smoke" bash app/make-app.sh release
bun app/branding-src/demo/make-pages-data.ts "$D/data"
for S in page cover pages rating meeting; do
  KLEOTH_DEMO_SCRIPT=$S KLEOTH_DEMO_FRAMES="$D/$S" caffeinate -d -u -i -s bash app/branding-src/demo/make-app-demos.sh "$D/data"
done
git grep -nE 'CoverHeroGeometry|MeetingCoverBand' -- app/Sources Sources Tests
```

  Expected: all pass; the last command prints nothing.
- [ ] **Step 5: Commit** `git commit -m "Docs: the cover"`

---

### Task 6: Review and release

- [ ] Independent review of the branch against this page: Review Focus first, then Cases. Fixes in KleothCore with a test that failed first.
- [ ] The owner looks at the pictures before the release.
- [ ] Merge when CI is green. Release by `docs/RELEASING.md` and install it on both Macs.
- [ ] Neither a test nor a picture covers these. Say so in the report: a real trackpad and mouse, the feel of scrolling up; Quick Look opening;
      VoiceOver itself; Reduce Motion switched on in macOS; full screen; a screen wider than 1,280 pt; macOS 14 and 15.
      AppKit's `scrollToVisible` (Tab, VoiceOver) can put what it shows under the slim bar: it counts from the window's top, and
      the views it asks are SwiftUI's, so there is nothing of ours to correct it in.
- [ ] Give the user this list, and nothing longer: 1. Open yesterday's meeting, scroll up to the whole picture, press Home twice.
      2. Scroll down, click the bar. 3. Open a long meeting, scroll to the middle, make the window narrow and wide again.
      4. Read in a meeting while New Cover draws.

---

## The owner's choices

Decided on 2026-12-24: as built, in all three.

| Choice | Built | Instead |
|---|---|---|
| Letting go half way up | it stays there | jump to the band or to the whole picture; one notch of a mouse wheel then never leaves the band |
| Home and Page Up | stop at the band, pressed again they show the whole picture | straight to the top of the picture |
| README films | not made again in this stage | new films with the band |

## What differs from the approved design

The only list of departures. The builder keeps it true.

**The owner would notice**

| Approved | Now | Why |
|---|---|---|
| A click opens the picture | not in its top 52 pt | They belong to the toolbar. |
| The title moves down 138 pt when a cover arrives | 154 pt | 16 pt of air under a picture. |
| Nothing about Home and Page Up | they stop at rest first | Page Up jumped over the title. |
| macOS 14 and 15: only a clear toolbar | also a light gradient at the picture's top | "Copy" can't be read on a dark picture. |
| Slim bar always with a thumbnail when there is a cover, and room for the title | only the thumbnail in a very narrow window without the sidebar | Copy and "…" need the room. |

**Only the builder would**

| Approved | Now | Why |
|---|---|---|
| `toolbarBackground(.hidden)` | `titlebarAppearsTransparent`, given back after the last page | The first leaves a blur on 26 and grey in the old look. |
| Watch the document's frame | the markers' `setFrameSize`, settled when all parts agree | The document's frame changes before the views are placed. |
| Invisible until placed, at most 100 ms | not built | The first frame is right. |
| Add or subtract H − 52; keep s − rest | hold on to the first text under the facts | The drawing line and a second line of the title move it too. |
| Bar with the window's background, in the page | a hole in the mask, and a button in the toolbar | Another colour otherwise, and no clicks. |
| Stills at −rest, 0, 320 | at rest, half way, 0, H − 40, H + 300 | 320 pt means something else at every width. |
