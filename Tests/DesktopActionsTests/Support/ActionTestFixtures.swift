import DesktopActions
import Foundation

enum ActionTestFixtures {
  static let gridPlacement =
    #"{"placement":{"kind":"grid","columns":2,"rows":1,"column":0,"row":0,"columnSpan":1,"rowSpan":1}}"#

  static func windowAction(_ kind: ActionKind, input: String) throws -> ActionRequest {
    try ActionCodec.decodeRequest(Data(#"{"kind":"\#(kind.identifier)","input":\#(input)}"#.utf8))
  }

  static func windowInput(_ shape: ActionInputShape, value: String) throws -> ActionInput {
    try ActionCodec.decodeInput(Data(#"{"shape":"\#(shape.rawValue)","value":\#(value)}"#.utf8))
  }

  static var actionKindCases: [(action: ActionRequest, kind: ActionKind)] {
    get throws {
      let cases =
        try inputFreeActionKindCases
        + inputActionCases.map { (action: $0.action, kind: $0.kind) }
      let actionsByKind = Dictionary(uniqueKeysWithValues: cases.map { ($0.kind, $0.action) })

      return ActionKind.allCases.compactMap { kind in
        actionsByKind[kind].map { action in (action: action, kind: kind) }
      }
    }
  }

  static var inputActionCases: [(kind: ActionKind, input: ActionInput, action: ActionRequest)] {
    get throws {
      let move = #"{"direction":"next"}"#

      return try [
        (.keyboardShortcut, .string("cmd+c"), .keyboardShortcut("cmd+c")),
        (.openURL, .string("https://example.com"), .openURL("https://example.com")),
        (.launchApplication, .string("com.example.App"), .launchApplication("com.example.App")),
        (.runShortcut, .string("Daily"), .runShortcut("Daily")),
        (.openFolder, .string("/Applications"), .openFolder("/Applications")),
        (
          .windowPlacement,
          windowInput(.windowPlacement, value: gridPlacement),
          windowAction(.windowPlacement, input: gridPlacement)
        ),
        (
          .windowMove,
          windowInput(.windowMove, value: move),
          windowAction(.windowMove, input: move)
        ),
      ]
    }
  }

  private static var inputFreeActionKindCases: [(action: ActionRequest, kind: ActionKind)] {
    [
      (.copy, .copy),
      (.paste, .paste),
      (.cut, .cut),
      (.undo, .undo),
      (.redo, .redo),
      (.selectAll, .selectAll),
      (.findInApp, .findInApp),
      (.hideFrontmostApplication, .hideFrontmostApplication),
      (.quitFrontmostApplication, .quitFrontmostApplication),
      (.volumeUp, .volumeUp),
      (.volumeDown, .volumeDown),
      (.toggleAudioMute, .toggleAudioMute),
      (.mediaPlayPause, .mediaPlayPause),
      (.mediaNext, .mediaNext),
      (.mediaPrevious, .mediaPrevious),
      (.showWindowOverview, .showWindowOverview),
      (.showDesktop, .showDesktop),
      (.lockScreen, .lockScreen),
      (.sleepSystem, .sleepSystem),
      (.switchToNextVirtualDesktop, .switchToNextVirtualDesktop),
      (.switchToPreviousVirtualDesktop, .switchToPreviousVirtualDesktop),
      (.missionControlAppExpose, .missionControlAppExpose),
      (.brightnessUp, .brightnessUp),
      (.brightnessDown, .brightnessDown),
      (.toggleAppearance, .toggleAppearance),
      (.showNotificationCenter, .showNotificationCenter),
      (.captureScreenFull, .captureScreenFull),
      (.captureScreenSelection, .captureScreenSelection),
      (.captureScreenWindow, .captureScreenWindow),
      (.minimizeFocusedWindow, .minimizeFocusedWindow),
      (.toggleFocusedWindowFullScreen, .toggleFocusedWindowFullScreen),
      (.closeForegroundWindow, .closeForegroundWindow),
    ]
  }
}

struct WindowMoveFields: Decodable, Equatable {
  let direction: String
  let preservesRelativePosition: Bool
}
