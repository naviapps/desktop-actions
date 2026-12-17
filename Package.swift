// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "DesktopActions",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "CDesktopActions", targets: ["CDesktopActions"]),
  ],
  targets: [
    .binaryTarget(name: "CDesktopActions", path: "Artifacts/CDesktopActions.xcframework"),
  ]
)
