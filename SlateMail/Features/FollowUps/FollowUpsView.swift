import SwiftUI
import SlateMailDomain
import SlateMailDesignSystem

/// A conversation waiting on a reply. Detected in Milestone 5.
struct FollowUpItem: Identifiable {
    let id: String
    let contact: String
    let subject: String
    let daysWaiting: Int
    let waitingOnMe: Bool
    let suggestion: String?
}

struct FollowUpsView: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        Group {
            if let content = environment.previewContent {
                List {
                    section("Waiting on you", content.followUps.filter(\.waitingOnMe), modelName: content.modelName)
                    section("Waiting on others", content.followUps.filter { !$0.waitingOnMe }, modelName: content.modelName)
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            } else {
                SlateEmptyState("No Follow-ups", systemImage: SidebarDestination.followUps.systemImage,
                                message: "Conversations that need a reply, and messages you're waiting to hear back on, will appear here.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SlateColor.canvas)
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [FollowUpItem], modelName: String) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: SlateSpacing.xs) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(item.contact).font(SlateFont.headline)
                            Spacer()
                            Text(item.daysWaiting == 1 ? "1 day" : "\(item.daysWaiting) days")
                                .font(SlateFont.caption)
                                .foregroundStyle(item.daysWaiting >= 5 ? SlateColor.warning : SlateColor.textSecondary)
                                .monospacedDigit()
                        }
                        Text(item.subject)
                            .font(SlateFont.subheadline)
                            .foregroundStyle(SlateColor.textSecondary)
                        if let suggestion = item.suggestion {
                            AIContentBlock(title: "Suggested nudge", modelName: modelName, locality: .onDevice) {
                                Text(suggestion)
                            }
                            .padding(.top, SlateSpacing.xs)
                        }
                    }
                    .padding(.vertical, SlateSpacing.xs)
                }
            }
        }
    }
}
