import Foundation
import SlateMailDomain

/// Fixture content for reviewing layouts. Only ever loaded in DEBUG builds, when the app is launched
/// with `-SlateMailPreviewFixtures YES`, and always shown beneath a "Design preview data" banner.
///
/// Nothing here is presented as real functionality: in normal use `AppEnvironment.previewContent` is `nil`.
struct PreviewContent {
    let modelName: String
    let mailboxes: [MailboxKind: [MessageSummary]]
    let bodies: [String: String]
    let summaries: [String: String]
    let newsletterDigest: String
    let briefing: BriefingContent
    let tasks: [TaskItem]
    let followUps: [FollowUpItem]
    let assistantTranscript: [AssistantTurn]

    func messages(in kind: MailboxKind) -> [MessageSummary] {
        mailboxes[kind] ?? []
    }

    func mailbox(containing messageID: String) -> MailboxKind? {
        [MailboxKind.inbox, .important, .newsletters].first { messages(in: $0).contains { $0.id == messageID } }
    }

    static func fromLaunchArguments(_ defaults: UserDefaults = .standard) -> PreviewContent? {
        #if DEBUG
        return defaults.bool(forKey: "SlateMailPreviewFixtures") ? .sample : nil
        #else
        return nil
        #endif
    }
}

#if DEBUG
extension PreviewContent {
    static let sample: PreviewContent = {
        let now = Date.now
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        func message(_ id: String, _ name: String, _ address: String, _ subject: String, _ snippet: String,
                     _ date: Date, read: Bool = false, flagged: Bool = false, attachments: Bool = false) -> MessageSummary {
            MessageSummary(id: id, threadID: "t-\(id)", from: EmailAddress(name: name, address: address),
                           subject: subject, snippet: snippet, date: date, isRead: read, isFlagged: flagged,
                           hasAttachments: attachments)
        }

        let inbox = [
            message("m1", "Priya Raman", "priya@northwind.example", "Q3 vendor contract: need your sign-off",
                    "Hi, legal has finished their review. Could you confirm the revised payment terms by Thursday so we can countersign?",
                    ago(18), flagged: true, attachments: true),
            message("m2", "Marcus Chen", "marcus@fabrikam.example", "Design review moved to Friday 2pm",
                    "Quick heads-up: the review is now Friday at 2pm in the Ocean room. Agenda attached.",
                    ago(95)),
            message("m3", "Elena Ortiz", "elena@contoso.example", "Re: Onboarding plan for the new team",
                    "Thanks, that works. I've added two sessions to week one. Let me know if the timings are OK.",
                    ago(60 * 5), read: true),
            message("m4", "Sam Okafor", "sam@adatum.example", "Dinner on the 14th?",
                    "Are you still around that weekend? We were thinking of trying the new place on Harbour St.",
                    ago(60 * 26), read: true),
            message("m5", "Billing", "billing@cloudhost.example", "Your invoice for November",
                    "Your invoice is ready. Amount due: $24.00. Payment will be taken automatically on the 5th.",
                    ago(60 * 50), read: true),
        ]
        let newsletters = [
            message("n1", "The Swift Weekly", "hello@swiftweekly.example", "Issue 312: Concurrency in practice",
                    "This week: migrating a large codebase to strict concurrency, new SwiftUI layout tricks, and more.",
                    ago(60 * 7)),
            message("n2", "Design Notes", "notes@designnotes.example", "Typography that scales",
                    "Dynamic Type is more than font sizes. A look at how to build layouts that hold up at every size.",
                    ago(60 * 30), read: true),
        ]

        return PreviewContent(
            modelName: "llama-3.2-3b-instruct",
            mailboxes: [.inbox: inbox, .important: [inbox[0], inbox[1]], .newsletters: newsletters],
            bodies: [
                "m1": "Hi,\n\nLegal has finished their review of the Q3 vendor contract. The main change is to the payment terms: net 45 instead of net 30, with a 2% early-payment discount.\n\nCould you confirm you're happy with the revised terms by Thursday so we can countersign before the quarter closes?\n\nThe redlined version is attached.\n\nThanks,\nPriya",
                "m2": "Quick heads-up: the design review is now Friday at 2pm in the Ocean room. Agenda attached.\n\nMarcus",
            ],
            summaries: [
                "m1": "Priya needs you to approve the revised payment terms (net 45, 2% early-payment discount) by Thursday so the contract can be countersigned.",
            ],
            newsletterDigest: "Two newsletters this week: Swift Weekly covers strict-concurrency migration; Design Notes covers Dynamic Type layouts.",
            briefing: BriefingContent(
                generatedAt: ago(40),
                overview: "A fairly light morning. One contract needs your sign-off by Thursday, and Friday's design review has moved to 2pm. Elena is waiting on your reply about onboarding timings.",
                sections: [
                    .init(id: "reply", title: "Needs your reply", items: [
                        .init(id: "b1", title: "Priya Raman: Q3 vendor contract", detail: "Confirm revised payment terms so legal can countersign.", trailing: "Due Thu", messageID: "m1"),
                        .init(id: "b2", title: "Elena Ortiz: Onboarding plan", detail: "Asked whether the week-one session timings work for you.", trailing: nil, messageID: "m3"),
                    ]),
                    .init(id: "meetings", title: "Meetings & events", items: [
                        .init(id: "b3", title: "Design review", detail: "Moved to Friday 2:00 pm, Ocean room.", trailing: "Fri", messageID: "m2"),
                    ]),
                    .init(id: "updates", title: "Updates & newsletters", items: [
                        .init(id: "b4", title: "Swift Weekly #312", detail: "Strict-concurrency migration, SwiftUI layout.", trailing: nil, messageID: "n1"),
                    ]),
                ]),
            tasks: [
                TaskItem(id: "t1", title: "Approve revised payment terms", sourceSubject: "Q3 vendor contract: need your sign-off",
                         due: now.addingTimeInterval(86_400 * 2), group: .thisWeek, isDone: false, isReviewed: false),
                TaskItem(id: "t2", title: "Confirm onboarding session timings", sourceSubject: "Re: Onboarding plan for the new team",
                         due: nil, group: .noDate, isDone: false, isReviewed: true),
                TaskItem(id: "t3", title: "Read design review agenda", sourceSubject: "Design review moved to Friday 2pm",
                         due: now, group: .today, isDone: true, isReviewed: true),
            ],
            followUps: [
                FollowUpItem(id: "f1", contact: "Elena Ortiz", subject: "Re: Onboarding plan for the new team",
                             daysWaiting: 1, waitingOnMe: true, suggestion: nil),
                FollowUpItem(id: "f2", contact: "Jordan Lee", subject: "Proposal for the analytics migration",
                             daysWaiting: 6, waitingOnMe: false,
                             suggestion: "Hi Jordan, just checking whether you had a chance to look at the proposal. Happy to walk through it if useful."),
            ],
            assistantTranscript: [
                AssistantTurn(
                    id: "a1",
                    question: "What do I need to respond to this week?",
                    answer: "Two messages are waiting on you. Priya Raman needs your sign-off on the revised Q3 vendor contract terms by Thursday, and Elena Ortiz asked whether the week-one onboarding timings work.",
                    sources: [
                        .init(id: "m1", sender: "Priya Raman", subject: "Q3 vendor contract"),
                        .init(id: "m3", sender: "Elena Ortiz", subject: "Onboarding plan"),
                    ]),
            ])
    }()
}
#endif
