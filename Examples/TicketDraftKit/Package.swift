// swift-tools-version: 6.1
import PackageDescription

/// The example use case shared by the backend and the iOS app: draft a kanban
/// ticket from a one-line idea. Depends on the core only (no vendor SDK).
let package = Package(
    name: "TicketDraftKit",
    platforms: [.macOS(.v15), .iOS(.v17)],
    products: [.library(name: "TicketDraftKit", targets: ["TicketDraftKit"])],
    dependencies: [.package(name: "swift-ia-harness", path: "../..")],
    targets: [
        .target(name: "TicketDraftKit", dependencies: [.product(name: "AIHarness", package: "swift-ia-harness")]),
        .testTarget(name: "TicketDraftKitTests", dependencies: ["TicketDraftKit"])
    ],
    swiftLanguageModes: [.v6]
)
