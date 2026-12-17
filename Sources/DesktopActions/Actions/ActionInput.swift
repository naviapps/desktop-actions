import CDesktopActions

/// A window input decoded by the Rust action codec.
public struct WindowActionInput: Hashable, Sendable {
  public let shape: ActionInputShape
  let value: ActionWireValue

  /// Reads the fields a host needs from the normalized window input.
  public func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
    try value.decode(type)
  }
}

/// Host-supplied input used to create an executable action from an action kind.
///
/// `ActionInput` carries values for action kinds whose ``ActionInputShape`` is not
/// ``ActionInputShape/none``. Use ``ActionKind/makeAction()`` for input-free action kinds.
public enum ActionInput: Codable, Hashable, Sendable {
  /// Kind-specific text input.
  ///
  /// Equality and hashing use the exact UTF-8 bytes. Action creation and coding trim whitespace
  /// and reject empty normalized strings.
  case string(String)
  /// A validated focused-window placement or screen movement request.
  case window(WindowActionInput)
}

extension ActionInput {
  public static func == (lhs: Self, rhs: Self) -> Bool {
    switch (lhs, rhs) {
    case (.string(let lhs), .string(let rhs)): UTF8Text(lhs) == UTF8Text(rhs)
    case (.window(let lhs), .window(let rhs)): lhs == rhs
    default: false
    }
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(shape)
    switch self {
    case .string(let value):
      hasher.combine(UTF8Text(value))
    case .window(let request):
      hasher.combine(request)
    }
  }

  /// The structural shape represented by this input.
  public var shape: ActionInputShape {
    switch self {
    case .string:
      .string
    case .window(let request):
      request.shape
    }
  }

  var normalized: ActionInput? {
    switch self {
    case .string(let value):
      return Self.normalizedText(value).map(ActionInput.string)
    case .window:
      return self
    }
  }

  private static func normalizedText(_ value: String) -> String? {
    guard desktop_actions_abi_version() == DESKTOP_ACTIONS_ABI_VERSION else { return nil }
    var text = value
    return text.withUTF8 { bytes in
      let range = desktop_actions_string_input_range(bytes.baseAddress, bytes.count)
      guard range.code == 0, range.offset >= 0, range.offset <= bytes.count,
        range.length > 0, range.length <= bytes.count - range.offset
      else { return nil }
      if range.length == bytes.count { return value }
      return String(decoding: bytes[range.offset..<(range.offset + range.length)], as: UTF8.self)
    }
  }
}
