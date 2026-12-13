// swift-tools-version: 6.3
import PackageDescription

let frameworkRelease = "https://github.com/naviapps/desktop-actions/releases/download/v0.1.0"
let useLocalFrameworks = Context.environment["SDK_TOOLING_LOCAL_FRAMEWORKS"] == "1"
let nativeFramework: Target =
  if useLocalFrameworks {
    .binaryTarget(name: "CDesktopActions", path: "Artifacts/CDesktopActions.xcframework")
  } else {
    .binaryTarget(
      name: "CDesktopActions",
      url: "\(frameworkRelease)/CDesktopActions.xcframework.zip",
      checksum: "4607d785113d65f6b9e87cc82ad1e2a1f04e9b33b1d92c598459f67c917754a4")
  }

func dependency(_ name: String, environment: String) -> Package.Dependency {
  if let path = Context.environment[environment], !path.isEmpty {
    return .package(name: name, path: path)
  }
  if useLocalFrameworks {
    return .package(name: name, path: ".deps/\(name)")
  }
  return .package(url: "https://github.com/naviapps/\(name)", exact: "0.1.0")
}

let package = Package(
  name: "DesktopActions",
  platforms: [.macOS(.v26)],
  products: [
    .library(
      name: "DesktopActions",
      targets: ["DesktopActions"]
    ),
    .library(
      name: "DesktopActionsMacOS",
      targets: ["DesktopActionsMacOS"]
    ),
    .library(name: "DesktopActionsSwiftUI", targets: ["DesktopActionsSwiftUI"]),
  ],
  dependencies: [
    dependency("desktop-applications", environment: "DESKTOP_APPLICATIONS_PACKAGE_PATH"),
    .package(
      url: "https://github.com/swiftlang/swift-subprocess.git",
      .upToNextMinor(from: "1.0.2")
    ),
    dependency("window-management", environment: "WINDOW_MANAGEMENT_PACKAGE_PATH"),
  ],
  targets: [
    nativeFramework,
    .target(
      name: "DesktopActions",
      dependencies: [
        "CDesktopActions", .product(name: "WindowManagement", package: "window-management"),
      ]
    ),
    .target(
      name: "DesktopActionsMacOS",
      dependencies: [
        .product(name: "DesktopApplications", package: "desktop-applications"),
        .product(name: "DesktopApplicationsMacOS", package: "desktop-applications"),
        "DesktopActions",
        .product(name: "Subprocess", package: "swift-subprocess"),
      ]
    ),
    .target(name: "DesktopActionsSwiftUI", dependencies: ["DesktopActions"]),
    .testTarget(
      name: "DesktopActionsSwiftUITests",
      dependencies: ["DesktopActionsSwiftUI", "DesktopActions"]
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
        .product(name: "DesktopApplications", package: "desktop-applications"),
        .product(name: "WindowManagement", package: "window-management"),
      ]
    ),
  ]
)
