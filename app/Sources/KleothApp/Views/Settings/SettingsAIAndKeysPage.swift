import KleothCore
import SwiftUI

/// Settings → AI and Keys: which AI writes, the keys, the apps that read your
/// meetings, and what it all costs. The only page with money on it.
struct SettingsAIAndKeysPage: View {
    @Binding private var aiProvider: String
    @Binding private var localServerURL: String
    @Binding private var localServerKey: String
    @Binding private var elevenLabsKey: String
    @Binding private var openRouterKey: String
    private let usage: SettingsUsage
    private let refreshUsage: () -> Void
    private let save: SettingsSave

    init(
        aiProvider: Binding<String>, localServerURL: Binding<String>, localServerKey: Binding<String>,
        elevenLabsKey: Binding<String>, openRouterKey: Binding<String>,
        usage: SettingsUsage, refreshUsage: @escaping () -> Void, save: @escaping SettingsSave
    ) {
        _aiProvider = aiProvider
        _localServerURL = localServerURL
        _localServerKey = localServerKey
        _elevenLabsKey = elevenLabsKey
        _openRouterKey = openRouterKey
        self.usage = usage
        self.refreshUsage = refreshUsage
        self.save = save
    }

    var body: some View {
        SettingsAIProviderSection(
            aiProvider: $aiProvider, localServerURL: $localServerURL, localServerKey: $localServerKey, save: save)
            .id(SettingsAnchor.provider)
        keysSection
            .id(SettingsAnchor.keys)
        SettingsAIAppsSection()
            .id(SettingsAnchor.aiApps)
        usageSection
    }

    private var keysSection: some View {
        Section {
            SettingsField("ElevenLabs API key", line: SettingsText.elevenLabsKey, text: $elevenLabsKey, isSecret: true) {
                save(.elevenLabsKey)
            }
            SettingsField("OpenRouter API key (optional)", line: SettingsText.openRouterKey, text: $openRouterKey, isSecret: true) {
                save(.openRouterKey)
            }
            LabeledContent("Get a key") {
                HStack(spacing: KleothMetrics.spacingM) {
                    if let url = URL(string: "https://elevenlabs.io/app/settings/api-keys") {
                        Link("ElevenLabs", destination: url)
                    }
                    if let url = URL(string: "https://openrouter.ai/settings/keys") {
                        Link("OpenRouter", destination: url)
                    }
                }
            }
        } header: {
            SettingsSectionHeader("Keys", line: SettingsText.keys)
        }
    }

    // MARK: - Usage

    /// Whether there is a key to fetch usage with.
    private var hasKeys: Bool { SettingsUsage.hasKeys(elevenLabs: elevenLabsKey, openRouter: openRouterKey) }

    /// Account usage as the providers report it, live: the only money in the
    /// app. ElevenLabs reports its billing cycle's credits, OpenRouter its
    /// balance; Kleoth itself adds up the covers and "Your prompt" rows.
    private var usageSection: some View {
        Section {
            if !hasKeys {
                Text(SettingsText.usageWithoutKey)
                    .foregroundStyle(.secondary)
            } else {
                if let account = usage.elevenLabs {
                    elevenLabsRow(account)
                }
                if let credits = usage.openRouter {
                    row("OpenRouter", "\(Self.money(credits.remaining)) left of \(Self.money(credits.totalCredits)) purchased · \(Self.money(credits.totalUsage)) used all-time")
                }
                // Only what cost something is counted, so covers from Codex
                // or a local server never show here.
                if let tally = usage.covers, tally.covers > 0, tally.cost > 0 {
                    row("Meeting covers", "\(Self.money(tally.cost)) in the last 30 days (\(tally.covers) cover\(tally.covers == 1 ? "" : "s"))")
                }
                if let tally = usage.prompt, tally.answers > 0, tally.cost > 0 {
                    row("Your prompt", "\(Self.money(tally.cost)) in the last 30 days (\(tally.answers) answer\(tally.answers == 1 ? "" : "s"))")
                }
                if usage.isLoading && usage.elevenLabs == nil && usage.openRouter == nil {
                    HStack(spacing: KleothMetrics.spacingS) {
                        ProgressView().controlSize(.small)
                        Text("Fetching from the providers…")
                            .foregroundStyle(.secondary)
                    }
                }
                if let error = usage.error {
                    KleothStatusLabel(error, systemImage: "exclamationmark.triangle", tone: .pending)
                        .font(.callout)
                }
            }
        } header: {
            SettingsSectionHeader("Usage", line: hasKeys ? SettingsText.usage : nil) {
                if usage.isLoading {
                    ProgressView()
                        .controlSize(.small)
                }
                SettingsRefreshButton(
                    label: "Refresh usage", help: "Refresh usage from ElevenLabs and OpenRouter", action: refreshUsage)
                    .disabled(usage.isLoading || !hasKeys)
            }
        }
    }

    private func row(_ title: String, _ detail: String) -> some View {
        SettingsRowLabel(title, detail)
            .monospacedDigit()
    }

    /// "17,231 of 100,000 credits this cycle · resets Jun 12", with the plan and a thin gauge.
    private func elevenLabsRow(_ account: ElevenLabsUsage) -> some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            LabeledContent {
                if let tier = account.tier, !tier.isEmpty {
                    Text(tier.capitalized)
                }
            } label: {
                row("ElevenLabs", Self.detail(account))
            }
            if account.characterLimit > 0 {
                ProgressView(value: min(1, Double(account.characterCount) / Double(account.characterLimit)))
                    .controlSize(.small)
                    .tint(.accentColor)
            }
        }
    }

    private static func detail(_ account: ElevenLabsUsage) -> String {
        var text = "\(account.characterCount.formatted()) of \(account.characterLimit.formatted()) credits this cycle"
        if let reset = account.nextReset {
            text += " · resets \(shortDate(reset))"
        }
        return text
    }

    /// "$12.34": the providers' balances are in USD.
    private static func money(_ value: Double) -> String {
        value.formatted(.currency(code: "USD"))
    }

    /// "Jun 12, 2026"
    private static func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }
}

/// A section's title with a small control beside it, its line and "How this
/// works" under it: for a section whose line is about all its rows.
struct SettingsSectionHeader<Beside: View>: View {
    private let title: String
    private let line: String?
    private let help: SettingsHelpPopover?
    private let beside: Beside

    init(_ title: String, line: String? = nil, help: SettingsHelpPopover? = nil, @ViewBuilder beside: () -> Beside = { EmptyView() }) {
        self.title = title
        self.line = line
        self.help = help
        self.beside = beside()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: KleothMetrics.spacingS) {
                SettingsSectionTitle(title)
                beside
            }
            if let line {
                Text(line)
                    .font(KleothFont.small)
                    .foregroundStyle(.secondary)
                    .textCase(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            help
        }
    }
}
