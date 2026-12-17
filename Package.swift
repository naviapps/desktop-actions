// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "DesktopActions",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "CDesktopActions", targets: ["CDesktopActions"]),
    .library(
      name: "DesktopActions",
      targets: ["DesktopActions"]
    ),
  ],
  targets: [
    .binaryTarget(name: "CDesktopActions", path: "Artifacts/CDesktopActions.xcframework"),
    .target(
      name: "DesktopActions",
      dependencies: ["CDesktopActions"]
    ),
    .testTarget(
      name: "DesktopActionsTests",
      dependencies: ["DesktopActions"]
    ),
  ]
)
