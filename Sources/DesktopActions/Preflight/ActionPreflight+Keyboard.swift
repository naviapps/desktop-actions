extension ActionPreflight {
  /// Checks the same shortcut syntax and macOS ANSI key vocabulary used by the executor.
  ///
  /// Accepts symbol or named modifiers, aliases and shifted punctuation. Duplicate
  /// modifiers, unknown keys and empty separator components fail. This only parses
  /// input; it does not inspect the current keyboard layout or post key events.
  public static func isValidKeyboardShortcut(_ value: String) -> Bool {
    isValidKeyboardShortcut(value, on: .macOS)
  }

  /// Checks the shared shortcut parser and the requested adapter's physical key vocabulary.
  public static func isValidKeyboardShortcut(_ value: String, on platform: ActionPlatform) -> Bool {
    isExecutable(.keyboardShortcut(value), on: platform)
  }
}
