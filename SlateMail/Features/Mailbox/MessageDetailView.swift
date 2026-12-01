import SwiftUI
import SlateMailDomain
import SlateMailDesignSystem

/// Reading pane for DEBUG design-preview fixtures (`-SlateMailPreviewFixtures YES`): header, optional AI summary
/// (clearly attributed), then the original message. Real mail uses `MessageReaderView`.
struct PreviewMessageDetailView: View {
    let message: MessageSummary
    let bodyText: String
    let summary: String?
    let modelName: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SlateSpacing.l) {
                header
                if let summary {
                    AIContentBlock(title: "Summary", modelName: modelName, locality: .onDevice) {
                        Text(summary)
                    }
                }
                Divider()
                Text(bodyText)
                    .font(SlateFont.body)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: SlateLayout.readableWidth, alignment: .leading)
            .padding(SlateSpacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(SlateColor.canvas)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: SlateSpacing.s) {
            Text(message.displaySubject)
                .font(SlateFont.title)
                .textSelection(.enabled)
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: SlateSpacing.xxs) {
                    Text(message.from.displayName)
                        .font(SlateFont.headline)
                    Text(message.from.address)
                        .font(SlateFont.caption)
                        .foregroundStyle(SlateColor.textSecondary)
                        .textSelection(.enabled)
                }
                Spacer()
                Text(message.date.formatted(date: .abbreviated, time: .shortened))
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
            }
        }
    }
}
