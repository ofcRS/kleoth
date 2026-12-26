import KleothCore
import SwiftUI

/// The one notice of the menu bar window (`MenuNotice.first`).
struct MenuNotices: View {
    /// What the notices are made from.
    struct Source {
        var facts = MenuNotice.Facts()
        var settings = SettingsAvailability.available
        var writeFailure: Int32?
        var elsewhere: RecordingController.MeetingLeftOutside?
        /// What an update waits for: "the meeting recording".
        var updateWaitsFor: String?
        /// Only on a demo launch: dictation is off there. And Next with the others open.
        var canDictate = false, showsAll = false
    }

    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var updates: UpdaterController
    @ObservedObject private var access = SettingsAccess.shared
    @ObservedObject private var model = MenuModel.shared
    @AppStorage(MenuView.calendarSuggestionKey) private var calendarSuggestionDismissed = false
    let isRecording: Bool

    var body: some View {
        let source = source
        if let notice = MenuNotice.first(source.facts, closed: model.closed) { card(notice, source) }
    }

    /// On a demo launch only what the script put there.
    private var source: Source {
        var source = model.demo ?? Source()
        if !DemoMode.isOn {
            source.settings = access.availability
            source.writeFailure = access.writeFailure
            source.elsewhere = controller.meetingsLeftOutside.first
            source.updateWaitsFor = updates.waitingToInstall?.waitingFor
            source.facts.needsAccessibility = dictation.isEnabled && !dictation.isTrusted
            source.facts.pillHiddenUntil = dictation.pillHiddenUntil
            source.facts.suggestsCalendar = controller.consentAcknowledged && controller.calendarAccessUndetermined && !calendarSuggestionDismissed
            source.facts.waitingUpdate = updates.waitingToInstall?.version
            source.facts.availableUpdate = updates.available?.version
        }
        if case .unavailable(let status) = source.settings {
            source.facts.settingsUnreadable = true
            source.facts.canAskForSettings = SettingsKeychainStatus.canAskAgain(status)
        }
        source.facts.settingNotSaved = source.writeFailure != nil
        source.facts.meetingElsewhere = source.elsewhere != nil
        source.facts.isRecording = isRecording
        return source
    }

    @ViewBuilder private func card(_ notice: MenuNotice, _ source: Source) -> some View {
        let close = { model.close(notice) }
        switch notice {
        case .settingsUnreadable(let canAsk):
            SettingsUnavailableCard(availability: source.settings, isReading: access.isReading, retry: access.retry)
                .overlay(alignment: .topTrailing) {
                    if !canAsk { MenuCloseButton(action: close).padding(KleothMetrics.spacingS) }
                }
        case .settingNotSaved:
            if let status = source.writeFailure { SettingsWriteFailureCard(status: status) { access.retryWrite() } }
        case .meetingElsewhere:
            if let meeting = source.elsewhere {
                MeetingLeftOutsideNotice(meeting: meeting) { controller.dismissMeetingLeftOutside(meeting) }
            }
        case .accessibility:
            MenuNoticeCard(MenuText.accessibility, button: MenuText.allow, action: dictation.requestAccessibility, close: close)
        case .pillHidden(let until):
            MenuNoticeCard(MenuText.pillHidden(until: until), button: MenuText.showNow, action: dictation.showPillNow, close: close)
        case .calendar:
            CalendarSuggestionCard(
                summaryAI: controller.aiInUse(.summary),
                notNow: { calendarSuggestionDismissed = true },
                enable: {
                    calendarSuggestionDismissed = true
                    Task { await controller.requestCalendarAccess() }
                })
        case .update(let version, waits: true):
            MenuNoticeCard(MenuText.updateWaits(version, for: source.updateWaitsFor), close: close)
        case .update(let version, waits: false):
            MenuNoticeCard(MenuText.updateAvailable(version), button: MenuText.update, isEnabled: updates.canCheckNow, action: updates.checkForUpdates, close: close)
        }
    }
}

/// A sentence, what helps, and ✕.
private struct MenuNoticeCard: View {
    private let text: String, button: String?, isEnabled: Bool
    private let action: () -> Void, close: () -> Void

    init(_ text: String, button: String? = nil, isEnabled: Bool = true, action: @escaping () -> Void = {}, close: @escaping () -> Void) {
        self.text = text
        self.button = button
        self.isEnabled = isEnabled
        self.action = action
        self.close = close
    }

    var body: some View {
        HStack(spacing: KleothMetrics.spacingS) {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let button { Button(button, action: action).disabled(!isEnabled) }
            MenuCloseButton(action: close)
        }
        .kleothCard(padding: KleothMetrics.spacingM)
    }
}

private struct MenuCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(MenuText.dismiss)
        .accessibilityLabel(MenuText.dismiss)
    }
}

// MARK: - Calendar suggestion

/// Offers calendar access, and says who gets what from it.
struct CalendarSuggestionCard: View {
    private let summaryAI: AIInUse
    private let notNow: () -> Void
    private let enable: () -> Void

    init(summaryAI: AIInUse, notNow: @escaping () -> Void, enable: @escaping () -> Void) {
        self.summaryAI = summaryAI
        self.notNow = notNow
        self.enable = enable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            Label {
                Text(SettingsText.calendarCard(summaryAI: summaryAI))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "calendar")
            }
            .font(.callout)
            HStack(spacing: KleothMetrics.spacingS) {
                Spacer(minLength: 0)
                Button("Not now", action: notNow)
                Button("Enable", action: enable)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .kleothCard(padding: KleothMetrics.spacingM)
    }
}
