import SwiftUI
import SlateMailDomain
import SlateMailDesignSystem

/// An item extracted from email, awaiting or after user review. Persisted from Milestone 2, extracted in Milestone 5.
struct TaskItem: Identifiable {
    enum Group: String, CaseIterable {
        case today = "Today", thisWeek = "This Week", later = "Later", noDate = "No Date"
    }

    let id: String
    let title: String
    let sourceSubject: String
    let due: Date?
    let group: Group
    var isDone: Bool
    let isReviewed: Bool
}

struct TasksView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var tasks: [TaskItem] = []

    var body: some View {
        Group {
            if environment.previewContent == nil {
                SlateEmptyState("No Tasks", systemImage: "checklist",
                                message: "Tasks and deadlines SlateMail finds in your email will appear here for you to review. Nothing is added to your calendar or reminders without your approval.")
            } else {
                List {
                    ForEach(TaskItem.Group.allCases, id: \.self) { group in
                        let indices = tasks.indices.filter { tasks[$0].group == group }
                        if !indices.isEmpty {
                            Section(group.rawValue) {
                                ForEach(indices, id: \.self) { index in
                                    TaskRow(task: $tasks[index])
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SlateColor.canvas)
        .task { tasks = environment.previewContent?.tasks ?? [] }
    }
}

private struct TaskRow: View {
    @Binding var task: TaskItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SlateSpacing.m) {
            Toggle(task.title, isOn: $task.isDone)
                .toggleStyle(.checkbox)
                .labelsHidden()
            VStack(alignment: .leading, spacing: SlateSpacing.xxs) {
                HStack(spacing: SlateSpacing.s) {
                    Text(task.title)
                        .strikethrough(task.isDone)
                        .foregroundStyle(task.isDone ? SlateColor.textSecondary : SlateColor.textPrimary)
                    if !task.isReviewed {
                        Text("Extracted")
                            .font(SlateFont.caption.weight(.medium))
                            .foregroundStyle(SlateColor.aiText)
                            .padding(.horizontal, SlateSpacing.xs + 2)
                            .padding(.vertical, 1)
                            .background(SlateColor.aiFill, in: RoundedRectangle(cornerRadius: SlateRadius.small))
                            .help("Found by AI in an email. Review to confirm.")
                    }
                }
                Label(task.sourceSubject, systemImage: "envelope")
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
            }
            Spacer()
            if let due = task.due {
                Text(due.formatted(date: .abbreviated, time: .omitted))
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
            }
        }
        .padding(.vertical, SlateSpacing.xxs)
    }
}
