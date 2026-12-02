import GRDB

/// Numbered schema migrations. Never edit a shipped migration; add a new one.
enum Schema {
    static func migrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1-initial") { db in
            try db.create(table: "account") { t in
                t.primaryKey("id", .text)
                t.column("provider", .text).notNull()
                t.column("emailAddress", .text).notNull().unique(onConflict: .abort)
                t.column("displayName", .text)
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "folder") { t in
                t.primaryKey("id", .text)
                t.belongsTo("account", onDelete: .cascade).notNull()
                t.column("providerFolderID", .text).notNull()
                t.column("name", .text).notNull()
                t.column("kind", .text).notNull()  // inbox, sent, drafts, trash, spam, archive, label
                t.column("unreadCount", .integer).notNull().defaults(to: 0)
                t.uniqueKey(["accountId", "providerFolderID"])
            }

            try db.create(table: "thread") { t in
                t.primaryKey("id", .text)
                t.belongsTo("account", onDelete: .cascade).notNull()
                t.column("providerThreadID", .text).notNull()
                t.column("subject", .text).notNull().defaults(to: "")
                t.column("lastMessageAt", .datetime).notNull()
                t.uniqueKey(["accountId", "providerThreadID"])
            }

            try db.create(table: "message") { t in
                t.primaryKey("id", .text)
                t.belongsTo("account", onDelete: .cascade).notNull()
                t.belongsTo("thread", onDelete: .cascade).notNull()
                t.column("providerMessageID", .text).notNull()
                t.column("rfc822MessageID", .text)
                t.column("fromName", .text)
                t.column("fromAddress", .text).notNull()
                t.column("toJSON", .text).notNull().defaults(to: "[]")
                t.column("ccJSON", .text).notNull().defaults(to: "[]")
                t.column("date", .datetime).notNull().indexed()
                t.column("subject", .text).notNull().defaults(to: "")
                t.column("snippet", .text).notNull().defaults(to: "")
                t.column("bodyText", .text)
                t.column("bodyHTML", .text)
                t.column("bodyState", .text).notNull().defaults(to: "metadataOnly")  // metadataOnly, full
                t.column("isRead", .boolean).notNull().defaults(to: false)
                t.column("isFlagged", .boolean).notNull().defaults(to: false)
                t.column("hasAttachments", .boolean).notNull().defaults(to: false)
                t.column("providerHistoryID", .text)
                // Dedupe guarantee: a provider message is stored once per account.
                t.uniqueKey(["accountId", "providerMessageID"])
            }

            try db.create(table: "messageFolder") { t in
                t.belongsTo("message", onDelete: .cascade).notNull()
                t.belongsTo("folder", onDelete: .cascade).notNull()
                t.primaryKey(["messageId", "folderId"])
            }

            // Full-text index over message content. External-content FTS5, kept in sync by GRDB triggers.
            // It lives inside the SQLCipher database, so the index is encrypted too.
            try db.create(virtualTable: "messageFts", using: FTS5()) { t in
                t.synchronize(withTable: "message")
                t.tokenizer = .unicode61()
                t.column("subject")
                t.column("fromName")
                t.column("fromAddress")
                t.column("snippet")
                t.column("bodyText")
            }

            try db.create(table: "attachment") { t in
                t.primaryKey("id", .text)
                t.belongsTo("message", onDelete: .cascade).notNull()
                t.column("providerAttachmentID", .text).notNull()
                t.column("filename", .text).notNull()
                t.column("mimeType", .text).notNull()
                t.column("byteCount", .integer).notNull()
                // Set once downloaded into the encrypted attachment store.
                t.column("downloadedAt", .datetime)
            }

            // Everything below is AI-derived. Each row records which provider/model produced it and where it ran.
            try db.create(table: "aiSummary") { t in
                t.primaryKey("id", .text)
                t.column("targetKind", .text).notNull()  // message, thread, newsletterDigest
                t.column("targetID", .text).notNull()
                t.column("content", .text).notNull()
                t.column("providerKind", .text).notNull()
                t.column("modelID", .text).notNull()
                t.column("locality", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.uniqueKey(["targetKind", "targetID"])
            }

            try db.create(table: "task") { t in
                t.primaryKey("id", .text)
                t.belongsTo("message", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("dueAt", .datetime)
                t.column("status", .text).notNull().defaults(to: "open")  // open, done, dismissed
                t.column("isUserReviewed", .boolean).notNull().defaults(to: false)
                t.column("providerKind", .text).notNull()
                t.column("modelID", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "deadline") { t in
                t.primaryKey("id", .text)
                t.belongsTo("message", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("dueAt", .datetime).notNull()
                t.column("isUserReviewed", .boolean).notNull().defaults(to: false)
                t.column("providerKind", .text).notNull()
                t.column("modelID", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "eventMention") { t in
                t.primaryKey("id", .text)
                t.belongsTo("message", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("startsAt", .datetime)
                t.column("endsAt", .datetime)
                t.column("location", .text)
                t.column("isUserReviewed", .boolean).notNull().defaults(to: false)
                t.column("providerKind", .text).notNull()
                t.column("modelID", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "followUp") { t in
                t.primaryKey("id", .text)
                t.belongsTo("thread", onDelete: .cascade).notNull()
                t.column("direction", .text).notNull()  // waitingOnMe, waitingOnThem
                t.column("since", .datetime).notNull()
                t.column("suggestion", .text)
                t.column("status", .text).notNull().defaults(to: "open")  // open, done, dismissed, snoozed
                t.column("remindAt", .datetime)
                t.column("providerKind", .text).notNull()
                t.column("modelID", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "briefing") { t in
                t.primaryKey("id", .text)
                t.column("generatedAt", .datetime).notNull().indexed()
                t.column("scheduledFor", .datetime)
                t.column("contentJSON", .text).notNull()
                t.column("providerKind", .text).notNull()
                t.column("modelID", .text).notNull()
                t.column("locality", .text).notNull()
            }

            // AI provider configuration. API keys are NOT stored here; they live in the Keychain under `id`.
            try db.create(table: "aiProviderConfig") { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()
                t.column("baseURL", .text)
                t.column("modelID", .text)
                t.column("isSelected", .boolean).notNull().defaults(to: false)
                t.column("cloudConsentAt", .datetime)
                t.column("createdAt", .datetime).notNull()
            }
            // At most one selected provider.
            try db.execute(sql: """
                CREATE UNIQUE INDEX aiProviderConfig_singleSelected ON aiProviderConfig(isSelected) WHERE isSelected = 1
                """)

            try db.create(table: "syncState") { t in
                t.belongsTo("account", onDelete: .cascade).notNull()
                t.column("scope", .text).notNull()  // provider-defined: e.g. "mailbox" or a folder ID
                t.column("cursor", .text)  // e.g. Gmail historyId
                t.column("lastFullSyncAt", .datetime)
                t.column("lastIncrementalSyncAt", .datetime)
                t.column("lastErrorDescription", .text)
                t.primaryKey(["accountId", "scope"])
            }
        }

        // Milestone 3: Gmail sync.
        migrator.registerMigration("v2-mail-sync") { db in
            // Why part of a message couldn't be decoded (malformed MIME, unknown charset…). NULL when it parsed cleanly.
            // Recorded instead of dropping the message, and shown in the reading pane.
            try db.alter(table: "message") { t in
                t.add(column: "parseIssues", .text)
            }
            // Mailbox lists filter by folder; the primary key (messageId, folderId) can't serve that lookup.
            try db.create(index: "messageFolder_folderId", on: "messageFolder", columns: ["folderId"])
            try db.create(index: "message_accountId_date", on: "message", columns: ["accountId", "date"])
        }

        // Milestone 4: AI provider configuration.
        migrator.registerMigration("v3-ai-provider-config") { db in
            try db.alter(table: "aiProviderConfig") { t in
                // Cloud consent covers one model and one version of the disclosure text. Changing either needs consent again.
                t.add(column: "cloudConsentModelID", .text)
                t.add(column: "cloudConsentVersion", .integer)
                // OpenRouter: only route to zero-data-retention endpoints.
                t.add(column: "requiresZeroDataRetention", .boolean).notNull().defaults(to: false)
            }
            // One configuration per provider kind.
            try db.create(index: "aiProviderConfig_kind", on: "aiProviderConfig", columns: ["kind"], unique: true)
        }

        return migrator
    }

    /// Tables holding AI-derived data, cleared by "Delete AI-generated data".
    static let aiDerivedTables = ["aiSummary", "task", "deadline", "eventMention", "followUp", "briefing"]
}
