import SwiftUI
import KleothCore

/// The rating of a meeting's cover: a question for a new one, what was saved
/// after Rate This Cover… for a rated one, else nothing.
struct MeetingRating: View {
    @EnvironmentObject private var covers: CoverController

    private let meeting: RecentMeeting
    private let isWide: Bool

    init(meeting: RecentMeeting, isWide: Bool) {
        self.meeting = meeting
        self.isWide = isWide
    }

    var body: some View {
        switch covers.ratingState(for: meeting.directory) {
        case .none, .dismissed:
            EmptyView()
        case .ask(let record):
            row(record, nil)
        case .rated(let record, let rating):
            if covers.isRatingReopened(in: meeting.directory) { row(record, rating) }
        }
    }

    private func row(_ record: CoverRecord, _ rating: CoverRating?) -> some View {
        CoverRatingRow(
            directory: meeting.directory, record: record, rating: rating,
            draft: covers.ratingDraft(for: record, in: meeting.directory), isWide: isWide
        )
        .id(record.createdAt)
    }
}

/// The quiet question about a new cover (covers looks and rating design §4.1):
/// five stars, then two optional comments once a star is chosen. Save and Not
/// now put it away for this cover.
///
/// Give it `.id(record.createdAt)`: a new cover is a new row with nothing
/// typed in it. What is typed is mirrored to `CoverController` so it survives
/// a look at another meeting, and New Cover can save it first.
struct CoverRatingRow: View {
    @EnvironmentObject private var covers: CoverController
    /// Names the AI that gets what is written here (`aiInUse`).
    @EnvironmentObject private var controller: RecordingController

    let directory: URL
    let record: CoverRecord
    /// What was saved; nil while the row still asks.
    let rating: CoverRating?
    /// Room for the two comments side by side.
    let isWide: Bool

    @State private var draft: CoverRatingDraft
    @State private var problem: String?
    /// A write is on its way: a second Save or Not now waits for it.
    @State private var isSaving = false

    init(directory: URL, record: CoverRecord, rating: CoverRating?, draft: CoverRatingDraft?, isWide: Bool) {
        self.directory = directory
        self.record = record
        self.rating = rating
        self.isWide = isWide
        _draft = State(initialValue: draft ?? CoverRatingDraft(record: record, rating: rating))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            HStack(spacing: KleothMetrics.spacingS) {
                Text(rating == nil ? "Rate this cover" : "Your rating")
                    .foregroundStyle(.secondary)
                CoverStarsControl(stars: $draft.stars)
                Spacer(minLength: 0)
                if draft.stars == 0 {
                    Button("Not now") { putAway() }
                        .buttonStyle(.link)
                        .help("Hide this for this cover. Rate This Cover… in the … menu brings it back.")
                }
            }
            if draft.stars > 0 {
                comments
                HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
                    Text(SettingsText.coverRating(summaryAI: controller.aiInUse(.summary)))
                        .font(KleothFont.small)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: KleothMetrics.spacingM)
                    Button(rating == nil ? "Not now" : "Cancel") { putAway() }
                    Button("Save") { save() }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.small)
            }
            if let problem {
                Text(problem)
                    .font(KleothFont.small)
                    .foregroundStyle(KleothPalette.pendingText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onExitCommand { putAway() }
        .onChange(of: draft) { _, new in covers.keep(new, in: directory) }
    }

    @ViewBuilder
    private var comments: some View {
        let layout = isWide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: KleothMetrics.spacingM))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: KleothMetrics.spacingS))
        layout {
            comment("What do you like?", text: $draft.liked)
            comment("What don't you like?", text: $draft.disliked)
        }
    }

    private func comment(_ question: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            Text(question)
                .font(KleothFont.small)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(question, text: text, prompt: Text("Optional"), axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .onSubmit { save() }
                .accessibilityLabel(question)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Actions

    private func save() {
        guard draft.stars > 0, !isSaving else { return }
        isSaving = true
        let draft = self.draft
        Task {
            defer { isSaving = false }
            do {
                try await covers.saveRating(draft, in: directory)
            } catch {
                problem = "Couldn't save your rating — \(error.localizedDescription)"
            }
        }
    }

    /// Not now for a cover nobody rated; Cancel for a rated one.
    private func putAway() {
        guard rating == nil else { return covers.closeRating(in: directory) }
        guard !isSaving else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await covers.dismissRating(of: record, in: directory)
            } catch {
                problem = "Couldn't save that — \(error.localizedDescription)"
            }
        }
    }
}

/// What is chosen and typed in the row but not saved.
struct CoverRatingDraft: Equatable {
    let record: CoverRecord
    /// 0 = none yet.
    var stars: Int
    var liked: String
    var disliked: String

    init(record: CoverRecord, rating: CoverRating?) {
        self.record = record
        stars = rating?.stars ?? 0
        liked = rating?.liked ?? ""
        disliked = rating?.disliked ?? ""
    }
}

/// The stars as one control: a click on a star, the arrow keys, the keys 1–5,
/// or VoiceOver's adjust.
private struct CoverStarsControl: View {
    @Binding var stars: Int
    @State private var hovered: Int?
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { star in
                let isLit = star <= (hovered ?? stars)
                Image(systemName: isLit ? "star.fill" : "star")
                    .foregroundStyle(isLit ? AnyShapeStyle(Color.yellow) : AnyShapeStyle(.secondary))
                    .padding(.horizontal, KleothMetrics.spacingXS / 2)
                    .padding(.vertical, KleothMetrics.spacingXS)
                    .contentShape(Rectangle())
                    .onTapGesture { set(star) }
                    .onHover { hovered = $0 ? star : (hovered == star ? nil : hovered) }
                    .help(Self.spoken(star))
            }
        }
        .font(.title3)
        // `.edit`: a click focuses it and Tab reaches it, as with a text field.
        .focusable(interactions: .edit)
        .focused($isFocused)
        .onKeyPress(keys: [.leftArrow, .downArrow]) { _ in set(max(1, stars - 1)) }
        .onKeyPress(keys: [.rightArrow, .upArrow]) { _ in set(min(5, stars + 1)) }
        .onKeyPress(characters: .decimalDigits) { press in
            guard let digit = Int(press.characters), (1...5).contains(digit) else { return .ignored }
            return set(digit)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rating")
        .accessibilityValue(Self.spoken(stars))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(min(5, stars + 1))
            case .decrement: set(max(1, stars - 1))
            @unknown default: break
            }
        }
    }

    private static func spoken(_ stars: Int) -> String {
        stars == 0 ? "Not rated" : "\(stars) of 5 stars"
    }

    @discardableResult
    private func set(_ value: Int) -> KeyPress.Result {
        stars = value
        return .handled
    }
}
