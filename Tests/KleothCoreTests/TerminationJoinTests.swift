import Testing
@testable import KleothCore

/// The quit waits for every capture still saving (`TerminationJoin`): a
/// meeting and a screen recording both running at quit are both saved.
@MainActor @Suite struct TerminationJoinTests {
    final class Replies {
        var count = 0
    }

    @Test func nothingToWaitForQuitsAtOnceAndNeverReplies() {
        let replies = Replies()
        let join = TerminationJoin { replies.count += 1 }
        // Each capture is asked; neither is running, so each says "done" at once.
        join.expect()()
        join.expect()()
        #expect(join.arm() == false)
        #expect(replies.count == 0)
    }

    @Test func repliesOnceBothCapturesHaveSaved() {
        let replies = Replies()
        let join = TerminationJoin { replies.count += 1 }
        let screen = join.expect()
        let meeting = join.expect()
        #expect(join.arm() == true)
        screen()
        #expect(replies.count == 0)
        meeting()
        #expect(replies.count == 1)
    }

    @Test func oneCaptureRunningIsWaitedForAlone() {
        let replies = Replies()
        let join = TerminationJoin { replies.count += 1 }
        let screen = join.expect()
        join.expect()()   // no meeting recording
        #expect(join.arm() == true)
        #expect(replies.count == 0)
        screen()
        #expect(replies.count == 1)
    }

    @Test func aCompletionCalledTwiceCountsOnce() {
        let replies = Replies()
        let join = TerminationJoin { replies.count += 1 }
        let screen = join.expect()
        let meeting = join.expect()
        #expect(join.arm())
        screen()
        screen()
        #expect(replies.count == 0)
        meeting()
        meeting()
        #expect(replies.count == 1)
    }

    @Test func aCaptureDoneBeforeTheJoinIsArmedNeitherRepliesEarlyNorHangs() {
        let replies = Replies()
        let join = TerminationJoin { replies.count += 1 }
        let screen = join.expect()
        let meeting = join.expect()
        // Finished before `applicationShouldTerminate` returned: no reply may
        // be sent yet (AppKit has not been told to wait).
        screen()
        #expect(replies.count == 0)
        #expect(join.arm() == true)
        meeting()
        #expect(replies.count == 1)
    }

    @Test func everythingDoneBeforeArmingQuitsAtOnce() {
        let replies = Replies()
        let join = TerminationJoin { replies.count += 1 }
        let screen = join.expect()
        screen()
        #expect(join.arm() == false)
        #expect(replies.count == 0)
    }
}
