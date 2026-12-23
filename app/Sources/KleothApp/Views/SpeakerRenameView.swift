import SwiftUI
import KleothCore

/// Sheet for assigning human-readable names to diarized speakers.
///
/// For each speaker id it shows representative sample utterances (from
/// `SpeakerMapper.samples`) and a text field; Save builds a `SpeakerMap` and
/// hands it to the controller, which re-renders and persists the meeting.
struct SpeakerRenameView: View {
    @EnvironmentObject private var controller: RecordingController
    @Environment(\.dismiss) private var dismiss

    let meetingDir: URL
    let transcript: Transcript
    /// Whose name was clicked: that field is in view and has the focus.
    var speakerId: String?

    /// Speaker ids in order of first appearance.
    @State private var speakerIds: [String] = []
    /// Sample utterances per speaker id.
    @State private var samples: [String: [String]] = [:]
    /// Editable name per speaker id.
    @State private var names: [String: String] = [:]
    @FocusState private var focusedId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
            KleothSectionHeader("Rename speakers", systemImage: "person.2")

            if speakerIds.isEmpty {
                Text("No speakers were detected in this transcript.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: KleothMetrics.spacingL) {
                            ForEach(speakerIds, id: \.self) { speakerId in
                                speakerRow(speakerId)
                            }
                        }
                    }
                    .frame(maxHeight: 320)
                    .onAppear {
                        guard let speakerId else { return }
                        proxy.scrollTo(speakerId, anchor: .top)
                        focusedId = speakerId
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") {
                    save()
                }
                .buttonStyle(.borderedProminent)
                // Also while a run owns the meeting — `kleoth://summarize-latest`
                // or its intent can start one with this sheet open. The
                // controller would refuse the save, and `save()` closing the
                // sheet would then drop the user's edits.
                .disabled(speakerIds.isEmpty || controller.isProcessingMeeting(meetingDir))
            }
        }
        .padding()
        .frame(width: 460)
        .onAppear(perform: load)
    }

    // MARK: - Rows

    private func speakerRow(_ speakerId: String) -> some View {
        let number = SpeakerDisplay.name(id: speakerId, name: nil)
        return VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            HStack(spacing: KleothMetrics.spacingS) {
                SpeakerDot(
                    color: KleothPalette.speakerColor(forSpeakerId: speakerId, name: names[speakerId]),
                    speakerName: SpeakerDisplay.name(id: speakerId, name: names[speakerId])
                )
                TextField(
                    number,
                    text: Binding(
                        get: { names[speakerId] ?? "" },
                        set: { names[speakerId] = $0 }
                    ),
                    prompt: Text("Name for \(number)")
                )
                .textFieldStyle(.roundedBorder)
                .focused($focusedId, equals: speakerId)
            }

            let speakerSamples = samples[speakerId] ?? []
            if !speakerSamples.isEmpty {
                VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                    ForEach(Array(speakerSamples.enumerated()), id: \.offset) { _, sample in
                        Text("“\(sample)”")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                }
                .padding(.leading, KleothMetrics.spacingL)
                .padding(.top, KleothMetrics.spacingXS)
            }
        }
    }

    // MARK: - Load / save

    private func load() {
        // Preserve first-appearance order for the ids.
        var seen = Set<String>()
        var ordered: [String] = []
        for utterance in transcript.utterances where !seen.contains(utterance.speakerId) {
            seen.insert(utterance.speakerId)
            ordered.append(utterance.speakerId)
        }
        speakerIds = ordered
        samples = SpeakerMapper.samples(from: transcript, perSpeaker: 3)

        // Seed any names already present on the transcript.
        var seeded: [String: String] = [:]
        for utterance in transcript.utterances {
            if let name = utterance.speakerName, !name.isEmpty {
                seeded[utterance.speakerId] = name
            }
        }
        names = seeded
    }

    private func save() {
        var mapped: [String: String] = [:]
        for (speakerId, rawName) in names {
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                mapped[speakerId] = trimmed
            }
        }
        controller.rename(meetingDir: meetingDir, map: SpeakerMap(names: mapped))
        dismiss()
    }
}
