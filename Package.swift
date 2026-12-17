// swift-tools-version: 6.3
import PackageDescription

func dependency(_ name: String, environment: String) -> Package.Dependency {
  .package(
    name: name,
    path: Context.environment[environment].flatMap { $0.isEmpty ? nil : $0 } ?? ".deps/\(name)"
  )
}

let package = Package(
  name: "DesktopActions",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "CDesktopActions", targets: ["CDesktopActions"]),
    .library(
      name: "DesktopActions",
      targets: ["DesktopActions"]
    ),
    .library(
      name: "DesktopActionsMacOS",
      targets: ["DesktopActionsMacOS"]
    ),
  ],
  dependencies: [dependency("window-management", environment: "WINDOW_MANAGEMENT_PACKAGE_PATH")],
  targets: [
    .binaryTarget(name: "CDesktopActions", path: "Artifacts/CDesktopActions.xcframework"),
    .target(
      name: "DesktopActions",
      dependencies: [
        "CDesktopActions", .product(name: "WindowManagement", package: "window-management"),
      ]
    ),
    .target(
      name: "DesktopActionsMacOS",
      dependencies: ["DesktopActions"]
    ),
    .testTarget(
      name: "DesktopActionsTests",
      dependencies: [
        "DesktopActions",
        .product(name: "WindowManagement", package: "window-management"),
      ]
    ),
    .testTarget(
      name: "DesktopActionsMacOSTests",
      dependencies: [
        "DesktopActions",
        "DesktopActionsMacOS",
        .product(name: "WindowManagement", package: "window-management"),
      ]
    ),
  ]
)
