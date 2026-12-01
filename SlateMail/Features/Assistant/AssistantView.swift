import SwiftUI
import SlateMailDomain
import SlateMailDesignSystem

/// One exchange in an assistant conversation. Answers cite the emails they are based on.
struct AssistantTurn: Identifiable {
    struct Source: Identifiable {
        let id: String
        let sender: String
        let subject: String
    }

    let id: String
    let question: String
    let answer: String
    let sources: [Source]
}

/// Dedicated assistant experience.
struct AssistantView: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        Group {
            if let content = environment.previewContent {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: SlateSpacing.xl) {
                            ForEach(content.assistantTranscript) { turn in
                                AssistantTurnView(turn: turn, modelName: content.modelName)
                            }
                        }
                        .frame(maxWidth: SlateLayout.readableWidth, alignment: .leading)
                        .padding(SlateSpacing.xl)
                        .frame(maxWidth: .infinity)
                    }
                    Divider()
                    AssistantComposerUnavailable()
                        .frame(maxWidth: SlateLayout.readableWidth)
                        .padding(SlateSpacing.m)
                        .frame(maxWidth: .infinity)
                }
            } else {
                AssistantUnavailableState()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SlateColor.canvas)
    }
}

/// Quick-access panel shown in the window's trailing inspector.
struct AssistantPanel: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        Group {
            if let content = environment.previewContent, let turn = content.assistantTranscript.first {
                ScrollView {
                    AssistantTurnView(turn: turn, modelName: content.modelName)
                        .padding(SlateSpacing.l)
                }
            } else {
                AssistantUnavailableState()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct AssistantUnavailableState: View {
    @Environment(NavigationModel.self) private var navigation
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        SlateEmptyState("Assistant Not Set Up", systemImage: "bubble.left.and.text.bubble.right",
                        message: "Ask questions about your email once an account is connected and an AI model is configured. Local models keep your email on this Mac.") {
            Button("Open AI Settings") {
                navigation.settingsTab = .ai
                openSettings()
            }
        }
    }
}

private struct AssistantTurnView: View {
    let turn: AssistantTurn
    let modelName: String

    var body: some View {
        VStack(alignment: .leading, spacing: SlateSpacing.m) {
            Text(turn.question)
                .font(SlateFont.headline)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .multilineTextAlignment(.trailing)
            AIContentBlock(title: "Answer", modelName: modelName, locality: .onDevice) {
                VStack(alignment: .leading, spacing: SlateSpacing.s) {
                    Text(turn.answer)
                    if !turn.sources.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: SlateSpacing.xs) { sourceChips }
                            VStack(alignment: .leading, spacing: SlateSpacing.xs) { sourceChips }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var sourceChips: some View {
        ForEach(turn.sources) { source in
            Label("\(source.sender) · \(source.subject)", systemImage: "envelope")
                .font(SlateFont.caption)
                .lineLimit(1)
                .padding(.horizontal, SlateSpacing.s)
                .padding(.vertical, SlateSpacing.xxs)
                .background(SlateColor.surfaceRaised, in: Capsule())
                .overlay(Capsule().strokeBorder(SlateColor.separator))
                .accessibilityLabel("Source: \(source.subject) from \(source.sender)")
        }
    }
}

/// In preview mode the composer is shown for layout review only; it is disabled and says so.
private struct AssistantComposerUnavailable: View {
    var body: some View {
        TextField("Asking questions arrives in Milestone 5", text: .constant(""))
            .textFieldStyle(.roundedBorder)
            .controlSize(.large)
            .disabled(true)
    }
}
