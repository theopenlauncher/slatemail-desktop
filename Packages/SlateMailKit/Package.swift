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
        .testTarget(name: "SlateMailSecurityTests", dependencies: ["SlateMailSecurity"]),
        .testTarget(name: "SlateMailPersistenceTests", dependencies: ["SlateMailPersistence", "SlateMailSecurity", "SlateMailDomain"]),
        .testTarget(name: "SlateMailDomainTests", dependencies: ["SlateMailDomain"]),
        .testTarget(name: "SlateMailSettingsTests", dependencies: ["SlateMailSettings", "SlateMailDomain"]),
    ]
)
