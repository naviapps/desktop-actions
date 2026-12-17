import Foundation

extension ActionInput {
  /// Decodes tagged input through the shared Rust normalization boundary.
  public init(from decoder: Decoder) throws {
    self = try ActionWireValue.readNormalizedJSON(
      from: decoder, normalize: RustActionJSON.decodeInput)
  }

  /// Encodes only normalized input; blank strings fail in Rust.
  public func encode(to encoder: Encoder) throws {
    let raw = try JSONEncoder().encode(Projection(self))
    try ActionWireValue.writeNormalizedJSON(
      raw, value: self, to: encoder, normalize: RustActionJSON.normalizeInput)
  }

  struct Projection: Codable {
    let input: ActionInput

    private enum CodingKeys: String, CodingKey { case shape, value }

    init(_ input: ActionInput) {
      self.input = input
    }

    // Only decode projections after Rust has normalized the tagged input.
    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      let shape = try container.decode(ActionInputShape.self, forKey: .shape)
      switch shape {
      case .string:
        input = try .string(container.decode(String.self, forKey: .value))
      case .windowPlacement, .windowMove:
        let value = try container.decode(ActionWireValue.self, forKey: .value)
        input = .window(.init(shape: shape, value: value.normalizingSignedZero()))
      case .none:
        throw ActionCodecError.invalidData("Input-free actions do not carry ActionInput.")
      }
    }

    func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(input.shape, forKey: .shape)
      switch input {
      case .string(let text): try container.encode(text, forKey: .value)
      case .window(let request):
        try container.encode(request.value.normalizingSignedZero(), forKey: .value)
      }
    }
  }
}
