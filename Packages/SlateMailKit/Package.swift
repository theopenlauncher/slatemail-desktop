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
    ],
    targets: [
        .target(name: "SlateMailDomain"),
        .target(name: "SlateMailDesignSystem", dependencies: ["SlateMailDomain"]),
        .target(name: "SlateMailSettings", dependencies: ["SlateMailDomain"]),
        .testTarget(name: "SlateMailDomainTests", dependencies: ["SlateMailDomain"]),
        .testTarget(name: "SlateMailSettingsTests", dependencies: ["SlateMailSettings", "SlateMailDomain"]),
    ]
)
