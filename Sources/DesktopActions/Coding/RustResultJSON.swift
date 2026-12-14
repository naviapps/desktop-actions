import CDesktopActions
import Foundation

/// Language projections contain no validation policy; all result contracts belong to Rust.
protocol RustResultValue {
  associatedtype Projection: Codable
  static var resultKind: UInt32 { get }
  var projection: Projection { get }
  init(projection: Projection)
}

enum RustResultJSON {
  private static func normalize(_ data: Data, kind: UInt32) throws -> Data {
    try RustActionJSON.withInput(data) { bytes, count in
      desktop_actions_result_normalize(bytes, count, kind)
    }
  }
  static func decode<T: RustResultValue>(_: T.Type, data: Data) throws -> T {
    let projection = try RustActionJSON.decode(T.Projection.self, from: data) { bytes, count in
      desktop_actions_result_normalize(bytes, count, T.resultKind)
    }
    return T(projection: projection)
  }
  static func decode<T: RustResultValue>(_ type: T.Type, from decoder: Decoder) throws -> T {
    try ActionWireValue.withDecodingContext(decoder) {
      try decode(type, data: JSONEncoder().encode(ActionWireValue(from: decoder)))
    }
  }
  static func encode<T: RustResultValue>(_ value: T) throws -> Data {
    try normalize(JSONEncoder().encode(value.projection), kind: T.resultKind)
  }
  static func encode<T: RustResultValue>(_ value: T, to encoder: Encoder) throws {
    try ActionWireValue.withEncodingContext(value, to: encoder) {
      try ActionWireValue.writeCanonicalJSON(encode(value), to: encoder)
    }
  }
  static func makeError(_ spec: ActionError.Projection) -> ActionError {
    makeError(from: spec)
  }
  static func makeError(from spec: some Encodable) -> ActionError {
    do {
      let data = try JSONEncoder().encode(spec)
      return try ActionError(
        projection: RustActionJSON.decode(
          ActionError.Projection.self, from: data, using: desktop_actions_error_create))
    } catch { preconditionFailure("Native error factory and Swift projection differ: \(error)") }
  }
  static func makeExecutionReport(_ attempts: [ActionAttempt]) -> ActionExecutionReport {
    do {
      let data = try JSONEncoder().encode(attempts.map(\.projection))
      return try ActionExecutionReport(
        projection: RustActionJSON.decode(
          ActionExecutionReport.Projection.self, from: data,
          using: desktop_actions_execution_report_create))
    } catch { preconditionFailure("Native outcome factory and Swift projection differ: \(error)") }
  }
}
