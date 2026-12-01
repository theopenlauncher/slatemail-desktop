import SwiftUI

/// A designed empty state: why it's empty, and the one real next step (if any).
public struct SlateEmptyState<Actions: View>: View {
    private let title: String
    private let systemImage: String
    private let message: String
    private let actions: Actions

    public init(_ title: String, systemImage: String, message: String, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.systemImage = systemImage
        self.message = message
        self.actions = actions()
    }

    public var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
                .frame(maxWidth: 360)
        } actions: {
            actions
        }
    }
}

extension SlateEmptyState where Actions == EmptyView {
    public init(_ title: String, systemImage: String, message: String) {
        self.init(title, systemImage: systemImage, message: message) { EmptyView() }
    }
}

/// A designed error state with a retry action and expandable technical detail.
public struct SlateErrorState: View {
    private let title: String
    private let message: String
    private let detail: String?
    private let retry: (() -> Void)?
    @State private var showsDetail = false

    public init(_ title: String, message: String, detail: String? = nil, retry: (() -> Void)? = nil) {
        self.title = title
        self.message = message
        self.detail = detail
        self.retry = retry
    }

    public var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            VStack(spacing: SlateSpacing.s) {
                Text(message)
                if let detail, showsDetail {
                    Text(detail)
                        .font(.caption.monospaced())
                        .foregroundStyle(SlateColor.textSecondary)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: 400)
        } actions: {
            HStack {
                if let retry {
                    Button("Try Again", action: retry)
                }
                if detail != nil {
                    Button(showsDetail ? "Hide Details" : "Show Details") { showsDetail.toggle() }
                        .buttonStyle(.link)
                }
            }
        }
    }
}

/// Explains, in context, that a capability arrives in a later milestone.
/// Used instead of disabled or inert controls.
public struct MilestoneNotice: View {
    private let milestone: Int
    private let title: String
    private let message: String

    public init(milestone: Int, title: String, message: String) {
        self.milestone = milestone
        self.title = title
        self.message = message
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SlateSpacing.s) {
            Image(systemName: "hammer")
                .foregroundStyle(SlateColor.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: SlateSpacing.xxs) {
                Text(title)
                    .font(SlateFont.headline)
                Text(message)
                    .font(SlateFont.subheadline)
                    .foregroundStyle(SlateColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Planned for Milestone \(milestone)")
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textTertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Banner shown only when DEBUG fixture data is loaded, so it can never be mistaken for real mail.
public struct PreviewDataBanner: View {
    public init() {}

    public var body: some View {
        Label("Design preview data. Not real email.", systemImage: "eye")
            .font(SlateFont.caption.weight(.medium))
            .foregroundStyle(.black)
            .padding(.vertical, SlateSpacing.xs)
            .frame(maxWidth: .infinity)
            .background(Color.yellow)
            .accessibilityLabel("Design preview data is shown. This is not real email.")
    }
}
