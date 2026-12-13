import CDesktopActions
import Foundation

/// Owns each native result until its bytes have been decoded or copied.
enum RustActionJSON {
  enum InputMetadataKind: UInt32 {
    case parameter = 0
    case descriptor = 1
  }

  static func catalog<T: Decodable>(_ type: [T].Type) throws -> [T] {
    try decode(type, from: desktop_actions_catalog())
  }
  static func evaluateTextInput(_ data: Data) throws -> ActionTextInputEvaluation {
    try decode(
      ActionTextInputEvaluation.self, from: data, using: desktop_actions_text_input_evaluate)
  }
  static func normalize(_ data: Data, envelope: Bool = false) throws -> Data {
    try withInput(data) { bytes, count in
      desktop_actions_action_normalize(bytes, count, envelope ? 1 : 0)
    }
  }
  static func normalizeInput(_ data: Data) throws -> Data {
    try withInput(data, desktop_actions_input_normalize)
  }
  static func decodeRequest(_ data: Data) throws -> ActionRequest.Projection {
    try decode(ActionRequest.Projection.self, from: data) { bytes, count in
      desktop_actions_action_normalize(bytes, count, 0)
    }
  }
  static func decodeInput(_ data: Data) throws -> ActionInput.Projection {
    try decode(ActionInput.Projection.self, from: data, using: desktop_actions_input_normalize)
  }
  static func normalizeStringInput(_ value: String) throws -> String {
    try decode(String.self, from: Data(value.utf8), using: desktop_actions_string_input_normalize)
  }
  static func normalizeInputMetadata<T: Codable>(_ value: T, kind: InputMetadataKind) throws -> T {
    try parseInputMetadata(T.self, data: JSONEncoder().encode(value), kind: kind)
  }

  static func decodeInputMetadata<T: Decodable>(
    _ type: T.Type, from decoder: Decoder, kind: InputMetadataKind
  ) throws -> T {
    try ActionWireValue.withDecodingContext(decoder) {
      let raw = try ActionWireValue(from: decoder)
      return try parseInputMetadata(type, data: JSONEncoder().encode(raw), kind: kind)
    }
  }

  private static func parseInputMetadata<T: Decodable>(
    _ type: T.Type, data: Data, kind: InputMetadataKind
  ) throws -> T {
    try decode(type, from: data) { bytes, count in
      desktop_actions_input_metadata_normalize(bytes, count, kind.rawValue)
    }
  }
  static func inspect<T: Decodable>(
    _ type: T.Type, _ data: Data, for platform: ActionPlatform, mode: UInt32
  ) throws -> T {
    try decode(type, from: data) { bytes, count in
      desktop_actions_inspect(bytes, count, platform.nativeValue, mode)
    }
  }

  static func isExecutable(_ data: Data, on platform: ActionPlatform) -> Bool {
    guard desktop_actions_abi_version() == DESKTOP_ACTIONS_ABI_VERSION else { return false }
    return data.withUnsafeBytes { bytes in
      desktop_actions_action_is_executable(
        bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, platform.nativeValue) != 0
    }
  }

  /// Lends immutable input only for this call and copies the returned native bytes.
  static func withInput(
    _ data: Data, _ operation: (UnsafePointer<UInt8>?, Int) -> OpaquePointer?
  ) throws -> Data {
    try read(call(data, operation)) { bytes, length in
      Data(bytes: bytes, count: length)
    }
  }

  static func decode<T: Decodable>(
    _ type: T.Type, from data: Data, using operation: (UnsafePointer<UInt8>?, Int) -> OpaquePointer?
  ) throws -> T {
    try decode(type, from: call(data, operation))
  }

  static func decode<T: Decodable>(_ type: T.Type, from owner: OpaquePointer?) throws -> T {
    try read(owner) { bytes, length in
      // Only decode internal value projections with a fresh decoder here. Public
      // APIs that hand bytes to a caller-supplied decoder use the owned copy.
      let borrowed = Data(
        bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: length, deallocator: .none)
      return try JSONDecoder().decode(type, from: borrowed)
    }
  }

  private static func call(
    _ data: Data, _ operation: (UnsafePointer<UInt8>?, Int) -> OpaquePointer?
  ) -> OpaquePointer? {
    data.withUnsafeBytes { bytes in
      operation(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
    }
  }

  private static func read<T>(
    _ owner: OpaquePointer?, _ read: (UnsafePointer<UInt8>, Int) throws -> T
  ) throws -> T {
    guard let owner else { throw ActionCodecError.invalidData("Native JSON owner is unavailable.") }
    defer { desktop_actions_json_destroy(owner) }
    guard desktop_actions_abi_version() == DESKTOP_ACTIONS_ABI_VERSION else {
      throw ActionCodecError.invalidData("Unsupported native DesktopActions ABI.")
    }
    let view = desktop_actions_json_view(owner)
    guard let pointer = view.data else {
      throw ActionCodecError.invalidData("Native JSON bytes are unavailable.")
    }
    guard view.code == 0 else {
      if view.code == 2, view.has_version != 0, let version = Int(exactly: view.version) {
        throw ActionCodecError.unsupportedVersion(version)
      }
      throw ActionCodecError.invalidData(
        String(decoding: UnsafeBufferPointer(start: pointer, count: view.length), as: UTF8.self))
    }
    return try read(pointer, view.length)
  }
}

extension WindowingExecution {
  @MainActor
  package func performNativeFocusedWindow() -> ActionResult {
    let result: ActionResult
    do {
      let data = try JSONEncoder().encode(ActionMethod.windowing(self))
      result = ActionResult(
        projection: try RustActionJSON.decode(
          ActionResult.Projection.self, from: data,
          using: desktop_actions_macos_perform_focused_window))
    } catch {
      return .failure(.internalError("Focused-window action failed: unexpected error: \(error)"))
    }
    guard case .failure(let error) = result, error.code == .notFound else { return result }
    let screen =
      if case .placeFocusedWindow(let request) = self { String(describing: request.display) } else {
        "containingWindow"
      }
    return .failure(.notFound("\(error.diagnosticMessage): \(screen)"))
  }
}

extension ActionPlatform {
  fileprivate var nativeValue: UInt32 {
    switch self {
    case .macOS: 0
    case .windows: 1
    }
  }
}
