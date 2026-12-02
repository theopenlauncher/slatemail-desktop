// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SlateMailKit",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15),
        // Declared so shared modules stay portable to a future iOS app. No iOS target exists yet.
        .iOS(.v18),
    ],
    products: [
        .library(name: "SlateMailDomain", targets: ["SlateMailDomain"]),
        .library(name: "SlateMailDesignSystem", targets: ["SlateMailDesignSystem"]),
        .library(name: "SlateMailSettings", targets: ["SlateMailSettings"]),
        .library(name: "SlateMailSecurity", targets: ["SlateMailSecurity"]),
        .library(name: "SlateMailPersistence", targets: ["SlateMailPersistence"]),
        .library(name: "SlateMailEmail", targets: ["SlateMailEmail"]),
        .library(name: "SlateMailGmail", targets: ["SlateMailGmail"]),
        .library(name: "SlateMailAI", targets: ["SlateMailAI"]),
    ],
    dependencies: [
        // Vendored, SQLCipher-enabled GRDB. See Packages/GRDB/VENDORED.md.
        .package(path: "../GRDB"),
    ],
    targets: [
        .target(name: "SlateMailDomain"),
        .target(name: "SlateMailDesignSystem", dependencies: ["SlateMailDomain"]),
        .target(name: "SlateMailSettings", dependencies: ["SlateMailDomain"]),
        .target(name: "SlateMailSecurity"),
        .target(
            name: "SlateMailPersistence",
            dependencies: [
                "SlateMailDomain",
                "SlateMailSecurity",
                .product(name: "GRDB", package: "GRDB"),
            ]),
        // Provider-neutral mail: the MailProvider protocol, MIME helpers, sync engine and attachment handling.
        .target(
            name: "SlateMailEmail",
            dependencies: ["SlateMailDomain", "SlateMailSecurity", "SlateMailPersistence"]),
        // Gmail REST API provider and Google OAuth (PKCE).
        .target(
            name: "SlateMailGmail",
            dependencies: ["SlateMailDomain", "SlateMailSecurity", "SlateMailEmail"]),
        // AI providers (Jan, Ollama, LM Studio, OpenRouter, Apple Foundation Models), router, context and structured output.
        .target(
            name: "SlateMailAI",
            dependencies: ["SlateMailDomain", "SlateMailSecurity", "SlateMailPersistence"]),
        .testTarget(
            name: "SlateMailAITests",
            dependencies: ["SlateMailAI", "SlateMailPersistence", "SlateMailSecurity", "SlateMailDomain"]),
        .testTarget(
            name: "SlateMailEmailTests",
            dependencies: ["SlateMailEmail", "SlateMailPersistence", "SlateMailSecurity", "SlateMailDomain"]),
        .testTarget(
            name: "SlateMailGmailTests",
            dependencies: ["SlateMailGmail", "SlateMailEmail", "SlateMailPersistence", "SlateMailSecurity", "SlateMailDomain"]),
        .testTarget(name: "SlateMailSecurityTests", dependencies: ["SlateMailSecurity"]),
        .testTarget(name: "SlateMailPersistenceTests", dependencies: ["SlateMailPersistence", "SlateMailSecurity", "SlateMailDomain"]),
        .testTarget(name: "SlateMailDomainTests", dependencies: ["SlateMailDomain"]),
        .testTarget(name: "SlateMailSettingsTests", dependencies: ["SlateMailSettings", "SlateMailDomain"]),
    ]
)
