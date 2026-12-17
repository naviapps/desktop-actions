import Foundation

/// A Codable projection only. Rust owns action semantics and normalization.
indirect enum ActionWireValue: Codable, Hashable, Sendable {
  case object([String: ActionWireValue])
  case array([ActionWireValue])
  case string(String)
  case integer(Int64)
  case unsigned(UInt64)
  case number(Double)
  case bool(Bool)
  case null

  init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer()
    if value.decodeNil() {
      self = .null
    } else if let v = try? value.decode(Bool.self) {
      self = .bool(v)
    } else if let v = try? value.decode(Int64.self) {
      // Both signs of zero share the same representation for equality and hashing.
      self = v == 0 ? .number((try? value.decode(Double.self)) ?? 0) : .integer(v)
    } else if let v = try? value.decode(UInt64.self) {
      self = .unsigned(v)
    } else if let v = try? value.decode(Double.self) {
      self = .number(v)
    } else if let v = try? value.decode(String.self) {
      self = .string(v)
    } else if let v = try? value.decode([String: Self].self) {
      self = .object(v)
    } else {
      self = try .array(value.decode([Self].self))
    }
  }
  func encode(to encoder: Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .object(let v): try value.encode(v)
    case .array(let v): try value.encode(v)
    case .string(let v): try value.encode(v)
    case .integer(let v): try value.encode(v)
    case .unsigned(let v): try value.encode(v)
    case .number(let v): try value.encode(v)
    case .bool(let v): try value.encode(v)
    case .null: try value.encodeNil()
    }
  }
  func decode<T: Decodable>(_ type: T.Type) throws -> T {
    try JSONDecoder().decode(type, from: JSONEncoder().encode(self))
  }

  // Tagged inputs historically canonicalize the sign of zero.
  func normalizingSignedZero() -> Self {
    switch self {
    case .number(let value) where value.isZero: .number(0)
    case .object(let values): .object(values.mapValues { $0.normalizingSignedZero() })
    case .array(let values): .array(values.map { $0.normalizingSignedZero() })
    default: self
    }
  }

  static func readNormalizedJSON<T>(
    from decoder: Decoder, normalize: (Data) throws -> T
  ) throws -> T {
    let wire = try Self(from: decoder)
    return try withDecodingContext(decoder) { try normalize(JSONEncoder().encode(wire)) }
  }

  static func writeNormalizedJSON(
    _ data: Data, value: Any, to encoder: Encoder, normalize: (Data) throws -> Data
  ) throws {
    let canonical = try withEncodingContext(value, to: encoder) { try normalize(data) }
    try writeCanonicalJSON(canonical, to: encoder)
  }

  static func writeCanonicalJSON(_ data: Data, to encoder: Encoder) throws {
    try JSONDecoder().decode(Self.self, from: data).encode(to: encoder)
  }

  static func withDecodingContext<T>(_ decoder: Decoder, _ operation: () throws -> T) throws -> T {
    do {
      return try operation()
    } catch let error as ActionCodecError {
      throw DecodingError.dataCorrupted(
        .init(
          codingPath: decoder.codingPath,
          debugDescription: error.localizedDescription, underlyingError: error))
    }
  }

  static func withEncodingContext<T>(
    _ value: Any, to encoder: Encoder, _ operation: () throws -> T
  ) throws -> T {
    do {
      return try operation()
    } catch let error as ActionCodecError {
      throw EncodingError.invalidValue(
        value,
        .init(
          codingPath: encoder.codingPath,
          debugDescription: error.localizedDescription, underlyingError: error))
    }
  }
}
