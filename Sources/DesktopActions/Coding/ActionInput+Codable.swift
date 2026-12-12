import Foundation
import WindowManagement

extension ActionInput {
  /// Decodes tagged input through the shared Rust normalization boundary.
  public init(from decoder: Decoder) throws {
    let projection = try ActionWireValue.readNormalizedJSON(
      from: decoder, normalize: RustActionJSON.decodeInput)
    try self.init(projection: projection)
  }

  /// Encodes only normalized input; blank strings fail in Rust.
  public func encode(to encoder: Encoder) throws {
    let raw = try JSONEncoder().encode(Projection(self))
    try ActionWireValue.writeNormalizedJSON(
      raw, value: self, to: encoder, normalize: RustActionJSON.normalizeInput)
  }
  init(projection: Projection) throws {
    switch projection.shape {
    case .string: self = try .string(projection.value.decode(String.self))
    case .windowPlacement:
      self = try .windowPlacement(projection.value.decode(WindowPlacementRequest.self))
    case .windowMove: self = try .windowMove(projection.value.decode(WindowMoveRequest.self))
    case .none: throw ActionCodecError.invalidData("Input-free actions do not carry ActionInput.")
    }
  }

  struct Projection: Codable {
    let shape: ActionInputShape
    let value: ActionWireValue

    init(_ input: ActionInput) throws {
      shape = input.shape
      switch input {
      case .string(let text): value = .string(text)
      case .windowPlacement(let request): value = try .project(request)
      case .windowMove(let request): value = try .project(request)
      }
    }
  }
}
