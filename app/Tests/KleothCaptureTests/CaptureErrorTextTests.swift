import Foundation
import KleothCore
import Testing
@testable import KleothCapture

/// Errors of a start, a stop or a mix are shown on the meeting and in the popover.
@Suite struct CaptureErrorTextTests {
    @Test func everyCaptureErrorReadsAsASentence() {
        let file = URL(fileURLWithPath: "/tmp/mic.m4a")
        let errors: [any Error] = [
            RecorderError.notStopped, RecorderError.missingSourceFile(file), RecorderError.formatUnavailable,
            RecorderError.bufferAllocationFailed,
            SystemAudioTapError.createProcessTapFailed(-50), SystemAudioTapError.readTapUIDFailed(-50),
            SystemAudioTapError.readTapFormatFailed(-50), SystemAudioTapError.invalidTapFormat,
            SystemAudioTapError.createAggregateDeviceFailed(-50), SystemAudioTapError.createIOProcFailed(-50),
            SystemAudioTapError.startFailed(-50),
            ChannelAudio.AudioError.missingSourceFile(file), ChannelAudio.AudioError.formatUnavailable,
            ChannelAudio.AudioError.bufferAllocationFailed,
        ]
        for error in errors {
            let text = error.localizedDescription
            #expect(text.hasSuffix(".") && !text.contains("KleothCapture"), "\(error)")
            #expect(MeetingProblem.reason(for: error, engine: .cloud) == text)
        }
        #expect(SystemAudioTapError.startFailed(-50).localizedDescription.contains("-50"))
    }
}
