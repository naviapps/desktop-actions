import Foundation

extension ActionRequest {
  /// Decodes through the shared Rust codec.
  public init(from decoder: Decoder) throws {
    let projection = try ActionWireValue.readNormalizedJSON(
      from: decoder, normalize: RustActionJSON.decodeRequest)
    self.init(projecting: projection)
  }

  init(projecting value: Projection) {
    self.init(kind: value.kind, rawInput: value.input)
  }

  /// Encodes the Rust-normalized action through the caller's Codable container.
  public func encode(to encoder: Encoder) throws {
    let raw = try JSONEncoder().encode(validationInput)
    try ActionWireValue.writeNormalizedJSON(raw, value: self, to: encoder) { data in
      try RustActionJSON.normalize(data)
    }
  }

  /// The request's input for a host's Rust validation batch.
  ///
  /// Encodes the bare action shape without normalizing string inputs. Validate it
  /// before use. Use `ActionCodec` to persist validated actions.
  public var validationInput: some Encodable & Sendable {
    Projection(kind: kind, input: rawInput)
  }

  struct Projection: Codable, Sendable {
    let kind: ActionKind
    let input: ActionInput?
    enum CodingKeys: String, CodingKey { case kind, input }

    init(kind: ActionKind, input: ActionInput?) {
      self.kind = kind
      self.input = input
    }

    // Only decode projections after Rust has validated and normalized the action.
    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      kind = try c.decode(ActionKind.self, forKey: .kind)
      let shape = kind.inputDescriptor.shape
      switch shape {
      case .none: input = nil
      case .string: input = try .string(c.decode(String.self, forKey: .input))
      case .windowPlacement, .windowMove:
        input = .window(
          .init(shape: shape, value: try c.decode(ActionWireValue.self, forKey: .input)))
      }
    }
    func encode(to encoder: Encoder) throws {
      var c = encoder.container(keyedBy: CodingKeys.self)
      try c.encode(kind, forKey: .kind)
      switch input {
      case .none: break
      case .string(let v): try c.encode(v, forKey: .input)
      case .window(let request): try c.encode(request.value, forKey: .input)
      }
    }
  }
}
