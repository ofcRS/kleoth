import SwiftUI
import AppKit
import KleothCore

// MARK: - Kleoth design system
//
// The shared visual vocabulary for the app's SwiftUI surfaces. Every view should
// pull spacing, radii, colors, and the common building blocks (cards, section
// headers, chips, badges) from here so the UI reads as one cohesive,
// "refined native macOS 26 Tahoe" product rather than a pile of one-off styles.
//
// Direction: system materials (`.regularMaterial` / `.thinMaterial`), SF Pro,
// the user's *system accent* (`Color.accentColor` — never a hardcoded brand
// hue), hairline strokes, and rounded cards. Glass comes from the
// system (sidebars and toolbars on macOS 26); our own is the pill and the
// Check that card. All content here sits on materials, per Apple's HIG.
// macOS 26 niceties are gated
// behind `if #available(macOS 26, *)` and degrade gracefully below.

// MARK: - Metrics

/// Spacing, corner-radius, and stroke constants. Sticking to these keeps a
/// consistent rhythm across every view (use `KleothMetrics.m`, not a literal).
enum KleothMetrics {
    // Spacing scale (points). xs → xl, roughly geometric for a clear hierarchy.
    /// 4 — hairline gaps (icon ↔ label, badge inner padding).
    static let spacingXS: CGFloat = 4
    /// 8 — tight rows and chip spacing.
    static let spacingS: CGFloat = 8
    /// 12 — default gap between sibling elements.
    static let spacingM: CGFloat = 12
    /// 16 — default card padding and section spacing.
    static let spacingL: CGFloat = 16
    /// 24 — generous separation between major sections.
    static let spacingXL: CGFloat = 24

    // Corner radii (points).
    /// 14 — content cards (the primary container shape).
    static let cornerRadiusCard: CGFloat = 14
    /// 10 — controls and smaller framed panels.
    static let cornerRadiusControl: CGFloat = 10
    /// 8 — chips and pills clipped to a rounded rect (capsules ignore this).
    static let cornerRadiusChip: CGFloat = 8

    /// 1 — hairline stroke width for card/section borders.
    static let hairline: CGFloat = 1
}

// MARK: - Fonts

/// The sizes besides the system's 13 pt.
enum KleothFont {
    /// A meeting's title.
    static let pageTitle = Font.system(size: 22, weight: .bold)
    /// A meeting's summary; the view adds 4 pt between lines.
    static let lead = Font.system(size: 15)
    /// A section's title.
    static let section = Font.system(size: 15, weight: .semibold)
    /// The line under a row's title.
    static let small = Font.system(size: 12)
}

// MARK: - Palette

/// Semantic colors. Built on the *system accent* and a small curated set so the
/// app inherits the user's chosen tint and stays legible in light and dark mode.
enum KleothPalette {
    /// "You" / the local speaker (mic, `speaker_0`). Always the system accent.
    static let youTint: Color = .accentColor
    /// "Them" / the remote speaker (system audio, `speaker_1`). A calm teal that
    /// reads clearly against the accent without competing with it.
    static let themTint: Color = .teal

    /// Curated palette for any additional speakers beyond You/Them, cycled
    /// deterministically. Chosen to stay distinct and tasteful in both appearances.
    static let extraSpeakerTints: [Color] = [.indigo, .orange, .pink, .green, .purple, .mint, .brown]

    /// Hairline stroke color for cards and section dividers — a faint tint of the
    /// foreground so it adapts to light/dark without a hard edge.
    static let hairlineStroke: Color = Color.primary.opacity(0.06)

    // MARK: Semantic status tints
    //
    // The app is accent-driven (never a hardcoded brand hue), but a few states
    // carry *universal* meaning that should read instantly regardless of the
    // user's chosen accent. These are the deliberate, documented exceptions —
    // use the token, not a bare `.red`/`.orange`/`.green`, so the meaning stays
    // consistent everywhere.

    /// Active recording. Red is the universal record affordance; intentionally
    /// not the accent so "recording" is unmistakable under any system tint.
    static let recordingTint: Color = .red
    /// Pending / unfinished work — untranscribed audio, "no summary yet".
    static let pendingTint: Color = .orange
    /// Success / granted — e.g. calendar access enabled.
    static let successTint: Color = .green
    /// Failure — a transcription/summarization run that did not finish. Drives
    /// the detail view's error card and the History row's "Failed" chip.
    static let failureTint: Color = .red

    /// Words that say something failed: readable where `failureTint` is too
    /// light or too dark for small text. Symbols keep the tint.
    static let failureText = dynamic(light: .failureLight, dark: .failureDark)
    /// Words that say something is pending or missing (see `failureText`).
    static let pendingText = dynamic(light: .pendingLight, dark: .pendingDark)

    /// Behind found words, which are black on it in light and dark.
    static let mark = Color(red: 1, green: 0.88, blue: 0.35)
    /// Of the match that ↑ ↓ are at: orange, and underlined.
    static let currentMark = Color(red: 1, green: 0.65, blue: 0.2)

    private static func dynamic(light: StatusShade, dark: StatusShade) -> Color {
        func color(_ shade: StatusShade) -> NSColor {
            NSColor(srgbRed: shade.red, green: shade.green, blue: shade.blue, alpha: 1)
        }
        let (light, dark) = (color(light), color(dark))
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    /// A stable, tasteful color for a speaker.
    ///
    /// The two-channel capture model means You/Them dominate, so those are pinned:
    /// "You" / `speaker_0` → accent; "Them" / `speaker_1` → teal. Any further
    /// speakers (e.g. a SOTA-diarized recording) cycle `extraSpeakerTints`
    /// deterministically off the speaker id (`SpeakerDisplay.slot`), so the same
    /// speaker always gets the same color, in every view and every launch.
    ///
    /// - Parameters:
    ///   - id: The transcript speaker id, e.g. `"speaker_0"`.
    ///   - name: The display name if mapped (e.g. `"You"`, `"Them"`), else `nil`.
    static func speakerColor(forSpeakerId id: String, name: String?) -> Color {
        switch SpeakerDisplay.slot(id: id, name: name) {
        case .you: youTint
        case .them: themTint
        case .other(let index): extraSpeakerTints[index % extraSpeakerTints.count]
        }
    }
}

// MARK: - Card container

extension View {
    /// Wraps content in the standard Kleoth content card: interior padding, a
    /// `.regularMaterial` fill clipped to a rounded rect, and a hairline border.
    /// This is the primary container shape for grouped content — material, *not*
    /// glass (that is the system's sidebars and toolbars, the pill and the
    /// Check that card).
    ///
    /// - Parameter padding: Interior padding. Defaults to `KleothMetrics.spacingL`.
    func kleothCard(padding: CGFloat = KleothMetrics.spacingL) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                .regularMaterial,
                in: RoundedRectangle(cornerRadius: KleothMetrics.cornerRadiusCard, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: KleothMetrics.cornerRadiusCard, style: .continuous)
                    .strokeBorder(KleothPalette.hairlineStroke, lineWidth: KleothMetrics.hairline)
            )
    }
}

// MARK: - Section header

/// A consistent section header: an accent-tinted SF Symbol next to a `.headline`
/// title, baseline-aligned. Used to open each grouped section so affordances read
/// uniformly across views.
///
/// Usage: `KleothSectionHeader("Tasks", systemImage: "checklist")`
struct KleothSectionHeader: View {
    private let title: String
    private let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
            Image(systemName: systemImage)
                .font(.headline)
                .fontWeight(.semibold)
                .foregroundStyle(Color.accentColor)
                .symbolRenderingMode(.hierarchical)
                .imageScale(.medium)
            Text(title)
                .font(.headline)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Pill / chip

/// A small capsule chip for metadata and tags: an optional SF Symbol plus
/// `.caption` text on a quiet tinted background. Defaults to a neutral secondary
/// look; pass a `tint` to color the symbol and the wash. The words stay
/// `.primary`: a tint is too light to read at this size.
///
/// Usage: `KleothPill("12m 03s", systemImage: "clock")`
///        `KleothPill("#planning", tint: .accentColor)`
struct KleothPill: View {
    private let text: String
    private let systemImage: String?
    private let tint: Color

    /// `.increased` when this pill sits on a vivid background — i.e. its List row
    /// is selected *and focused*, drawing the accent fill. The tinted treatment
    /// would be illegible there (accent-on-accent), so it swaps to white on a
    /// translucent white wash. The gray *inactive* selection stays `.standard`,
    /// where the tint already reads fine — don't "fix" that case.
    @Environment(\.backgroundProminence) private var backgroundProminence

    init(_ text: String, systemImage: String? = nil, tint: Color = .secondary) {
        self.text = text
        self.systemImage = systemImage
        self.tint = tint
    }

    var body: some View {
        let prominent = (backgroundProminence == .increased)
        HStack(spacing: KleothMetrics.spacingXS) {
            if let systemImage {
                Image(systemName: systemImage)
                    .imageScale(.small)
                    .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(tint))
            }
            Text(text)
                .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        }
        .font(.caption)
        .padding(.horizontal, KleothMetrics.spacingS)
        .padding(.vertical, KleothMetrics.spacingXS)
        .background(
            prominent ? AnyShapeStyle(.white.opacity(0.22)) : AnyShapeStyle(tint.opacity(0.14)),
            in: Capsule()
        )
    }
}

// MARK: - Tier badge

/// The transcription-tier badge, worded by where the audio went: "Cloud"
/// (ElevenLabs Scribe, accent) or "On-device" (never left the Mac, green).
/// A compact capsule, 11 pt, its color in the wash only, matching the History
/// list's badge language. (Was "SOTA"/"Local" — jargon the user vetoed.)
///
/// Usage: `KleothTierBadge(isSOTA: TranscriptTier.isSOTA(meeting.transcriptTier))`
struct KleothTierBadge: View {
    let isSOTA: Bool

    /// See `KleothPill` — flips to a white treatment over the focused accent
    /// selection so "Cloud"/"On-device" never disappears into a selected row.
    @Environment(\.backgroundProminence) private var backgroundProminence

    var body: some View {
        let tint: Color = isSOTA ? .accentColor : .green
        let prominent = (backgroundProminence == .increased)
        Text(TranscriptTier.label(isSOTA ? TranscriptTier.sotaScribe : TranscriptTier.local))
            .font(.subheadline.weight(.medium))
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, KleothMetrics.spacingS)
            .padding(.vertical, 2)
            .background(
                prominent ? AnyShapeStyle(.white.opacity(0.22)) : AnyShapeStyle(tint.opacity(0.15)),
                in: Capsule()
            )
    }
}

extension KleothPalette {
    /// Convenience builder for the tier badge, for call sites that prefer a
    /// function over the `KleothTierBadge` view.
    ///
    /// Usage: `KleothPalette.tierBadge(isSOTA: false)`
    static func tierBadge(isSOTA: Bool) -> some View {
        KleothTierBadge(isSOTA: isSOTA)
    }
}

// MARK: - Status label

/// A status line: the symbol in its tint, the words in a shade that reads
/// (`failureText`, `pendingText`; `.primary` for success). The font is the
/// caller's.
///
/// Usage: `KleothStatusLabel("Not signed in", systemImage: "circle.dashed", tone: .pending)`
struct KleothStatusLabel: View {
    enum Tone { case success, pending, failure }

    private let text: String
    private let systemImage: String
    private let tone: Tone

    init(_ text: String, systemImage: String, tone: Tone) {
        self.text = text
        self.systemImage = systemImage
        self.tone = tone
    }

    var body: some View {
        Label {
            Text(text).foregroundStyle(words)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(tint)
        }
    }

    private var words: Color {
        switch tone {
        case .success: .primary
        case .pending: KleothPalette.pendingText
        case .failure: KleothPalette.failureText
        }
    }

    private var tint: Color {
        switch tone {
        case .success: KleothPalette.successTint
        case .pending: KleothPalette.pendingTint
        case .failure: KleothPalette.failureTint
        }
    }
}

// MARK: - Stat tile

/// A label-over-value stat cell for compact metric rows (e.g. the cost
/// breakdown): a `.caption2` secondary label above a `.caption` monospaced-digit
/// value, so columns of numbers align cleanly.
///
/// Usage: `KleothStatTile(label: "Total", value: "$0.0123")`
struct KleothStatTile: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospacedDigit())
        }
    }
}

// MARK: - Speaker dot

/// A small filled circle used to color-code a speaker before their name in
/// transcript rows. Pair with `KleothPalette.speakerColor(forSpeakerId:name:)`.
///
/// Usage: `SpeakerDot(color: KleothPalette.speakerColor(forSpeakerId: id, name: name))`
struct SpeakerDot: View {
    let color: Color
    var size: CGFloat = 8
    /// Optional speaker name, surfaced to assistive tech so speaker identity is
    /// not conveyed by color alone.
    var speakerName: String?

    init(color: Color, size: CGFloat = 8, speakerName: String? = nil) {
        self.color = color
        self.size = size
        self.speakerName = speakerName
    }

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .accessibilityLabel(speakerName.map { "Speaker: \($0)" } ?? "")
            .accessibilityHidden(speakerName == nil)
    }
}

// MARK: - Wrapping flow layout

/// A minimal left-to-right wrapping layout: lays children out in rows, wrapping
/// to the next row when the proposed width is exceeded. Shared by the detail
/// header's metadata chips and the summary's tag chips so a long run (e.g. a long
/// model slug) wraps instead of clipping in a narrow pane.
struct KleothFlowLayout: Layout {
    var spacing: CGFloat = KleothMetrics.spacingS

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth > 0, rowWidth + spacing + size.width > maxWidth {
                totalWidth = max(totalWidth, rowWidth)
                totalHeight += rowHeight + spacing
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth += (rowWidth > 0 ? spacing : 0) + size.width
                rowHeight = max(rowHeight, size.height)
            }
        }
        totalWidth = max(totalWidth, rowWidth)
        totalHeight += rowHeight
        return CGSize(width: totalWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let maxWidth = bounds.width
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width - bounds.minX > maxWidth {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Bundled brand assets

/// Loads brand images bundled with the app target, cached.
/// Used for the menu-bar template glyph and the empty-state illustrations. All
/// access is on the main actor (UI), which also keeps the cache concurrency-safe.
@MainActor
enum KleothAssets {
    /// The app target's resource bundle: in `Contents/Resources`, where
    /// `make-app.sh` puts it, or beside an unbundled binary. `nil` when missing
    /// (callers go without the image or sound).
    ///
    /// Never `Bundle.module`: SwiftPM's accessor looks only at the `.app` root
    /// and at the build folder of the Mac that built it, and calls `fatalError`
    /// when neither exists. That folder exists only on the build Mac, so every
    /// release crashed at launch everywhere else (issue #17).
    static let resources: Bundle? = [Bundle.main.resourceURL, Bundle.main.bundleURL]
        .compactMap { $0?.appendingPathComponent("KleothApp_KleothApp.bundle") }
        .lazy.compactMap { Bundle(url: $0) }.first

    /// A bundled resource's URL, or `nil` when it (or the bundle) is missing.
    static func url(forResource name: String, withExtension ext: String) -> URL? {
        resources?.url(forResource: name, withExtension: ext)
    }

    /// Named full-bleed illustrations under `Sources/KleothApp/Resources`.
    enum Illustration: String {
        case noMeetings = "EmptyNoMeetings"
        case notTranscribed = "EmptyNotTranscribed"
        case selectMeeting = "EmptySelect"
    }

    private static var cache: [String: NSImage] = [:]

    /// The menu-bar glyph as an AppKit *template* image, so it follows the menu
    /// bar's light/dark appearance. `nil` when the asset is missing (callers fall
    /// back to an SF Symbol).
    static func menuBarGlyph() -> NSImage? {
        // Cache the *prepared* template under its own key, so we never mutate the
        // shared raw-image cache entry in place (NSImage is a reference type).
        let key = "MenuBarGlyph.template"
        if let cached = cache[key] { return cached }
        guard let url = Self.url(forResource: "MenuBarGlyph", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        // Size to the menu-bar icon height (~18pt), preserving aspect, so the
        // high-res source renders crisply at status-bar size.
        let height: CGFloat = 18
        let aspect = image.size.height > 0 ? image.size.width / image.size.height : 0.8
        image.size = NSSize(width: (height * aspect).rounded(), height: height)
        cache[key] = image
        return image
    }

    /// A full-bleed brand illustration, or `nil` if missing.
    static func illustration(_ which: Illustration) -> NSImage? {
        image(named: which.rawValue)
    }

    private static func image(named name: String) -> NSImage? {
        if let cached = cache[name] { return cached }
        guard let url = Self.url(forResource: name, withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        cache[name] = image
        return image
    }
}

// MARK: - Illustration tile

/// A brand spot illustration for empty states. Since the 2026-09 ident the art
/// is a transparent cutout (a satin-silver object on alpha, see
/// `app/branding-src/BRAND.md`), so it floats on the surface with a soft
/// drop shadow — no tile, no clip, no border: a rounded tile would cut the
/// object's own margin and fight the transparent background it was drawn for.
/// Decorative, so it is hidden from assistive tech (the surrounding
/// title/message carry the meaning).
struct KleothIllustration: View {
    let image: NSImage
    var size: CGFloat = 132

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            .accessibilityHidden(true)
    }
}

// MARK: - Row button style

/// `.plain` for the popover's text rows, with one fix: the whole label frame is
/// the hit target. A plain `Label` only hit-tests its glyph and its text — the
/// gap between them, and any padding, is transparent to clicks, so "History"
/// registered only on the letters. `contentShape` fills the frame; the press
/// feedback matches `.plain`.
struct KleothRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension ButtonStyle where Self == KleothRowButtonStyle {
    /// Popover rows: icon + text buttons whose entire frame should click.
    static var kleothRow: KleothRowButtonStyle { KleothRowButtonStyle() }
}
