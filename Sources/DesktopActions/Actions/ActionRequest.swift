import WindowManagement

/// A desktop action kind with its host-supplied input.
///
/// Use ``ActionKind`` for catalog surfaces, and its `makeAction` methods to
/// construct validated requests. Direct construction preserves drafts and their
/// exact UTF-8 identity. Coding and planning validate through Rust.
public struct ActionRequest: Codable, Hashable, Sendable {
  public let kind: ActionKind

  /// The original input, including whitespace and incomplete draft values.
  public let rawInput: ActionInput?

  /// Creates a request with an unchecked draft value.
  public init(kind: ActionKind, rawInput: ActionInput? = nil) {
    self.kind = kind
    self.rawInput = rawInput
  }

  /// The normalized input, or `nil` for missing or blank input.
  public var input: ActionInput? { rawInput?.normalized }

  /// Inspects Rust instructions and permission metadata without discovering targets,
  /// querying permissions, or executing native effects.
  public func plan(for platform: ActionPlatform) -> ActionPlan {
    RustActionPlanning.plan(for: self, on: platform)
  }
}

extension ActionRequest {
  public static let copy = Self(kind: .copy)
  public static let paste = Self(kind: .paste)
  public static let cut = Self(kind: .cut)
  public static let undo = Self(kind: .undo)
  public static let redo = Self(kind: .redo)
  public static let selectAll = Self(kind: .selectAll)
  public static let findInApp = Self(kind: .findInApp)
  public static let hideFrontmostApplication = Self(kind: .hideFrontmostApplication)
  public static let quitFrontmostApplication = Self(kind: .quitFrontmostApplication)
  public static let volumeUp = Self(kind: .volumeUp)
  public static let volumeDown = Self(kind: .volumeDown)
  public static let toggleAudioMute = Self(kind: .toggleAudioMute)
  public static let mediaPlayPause = Self(kind: .mediaPlayPause)
  public static let mediaNext = Self(kind: .mediaNext)
  public static let mediaPrevious = Self(kind: .mediaPrevious)
  public static let showWindowOverview = Self(kind: .showWindowOverview)
  public static let showDesktop = Self(kind: .showDesktop)
  public static let lockScreen = Self(kind: .lockScreen)
  public static let sleepSystem = Self(kind: .sleepSystem)
  public static let switchToNextVirtualDesktop = Self(kind: .switchToNextVirtualDesktop)
  public static let switchToPreviousVirtualDesktop = Self(kind: .switchToPreviousVirtualDesktop)
  public static let missionControlAppExpose = Self(kind: .missionControlAppExpose)
  public static let brightnessUp = Self(kind: .brightnessUp)
  public static let brightnessDown = Self(kind: .brightnessDown)
  public static let toggleAppearance = Self(kind: .toggleAppearance)
  public static let showNotificationCenter = Self(kind: .showNotificationCenter)
  public static let captureScreenFull = Self(kind: .captureScreenFull)
  public static let captureScreenSelection = Self(kind: .captureScreenSelection)
  public static let captureScreenWindow = Self(kind: .captureScreenWindow)
  public static let minimizeFocusedWindow = Self(kind: .minimizeFocusedWindow)
  public static let toggleFocusedWindowFullScreen = Self(kind: .toggleFocusedWindowFullScreen)
  public static let closeForegroundWindow = Self(kind: .closeForegroundWindow)

  public static func keyboardShortcut(_ input: String) -> Self {
    Self(kind: .keyboardShortcut, rawInput: .string(input))
  }

  public static func openURL(_ input: String) -> Self {
    Self(kind: .openURL, rawInput: .string(input))
  }

  public static func launchApplication(_ input: String) -> Self {
    Self(kind: .launchApplication, rawInput: .string(input))
  }

  public static func runShortcut(_ input: String) -> Self {
    Self(kind: .runShortcut, rawInput: .string(input))
  }

  public static func openFolder(_ input: String) -> Self {
    Self(kind: .openFolder, rawInput: .string(input))
  }

  public static func windowPlacement(_ input: WindowPlacementRequest) -> Self {
    Self(kind: .windowPlacement, rawInput: .windowPlacement(input))
  }

  public static func windowMove(_ input: WindowMoveRequest) -> Self {
    Self(kind: .windowMove, rawInput: .windowMove(input))
  }
}
