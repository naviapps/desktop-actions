import Foundation
@_spi(ValidatedNativeProjection) import WindowManagement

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
      switch try container.decode(ActionInputShape.self, forKey: .shape) {
      case .string:
        input = try .string(container.decode(String.self, forKey: .value))
      case .windowPlacement:
        let request = try WindowPlacementRequest.projectNormalizedRequest(
          from: container.superDecoder(forKey: .value))
        input = .windowPlacement(Self.canonicalizeSignedZeros(in: request))
      case .windowMove:
        input = try .windowMove(
          WindowMoveRequest.projectNormalizedRequest(
            from: container.superDecoder(forKey: .value)))
      case .none:
        throw ActionCodecError.invalidData("Input-free actions do not carry ActionInput.")
      }
    }

    func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(input.shape, forKey: .shape)
      switch input {
      case .string(let text): try container.encode(text, forKey: .value)
      case .windowPlacement(let request):
        let wire = try JSONDecoder().decode(
          ActionWireValue.self, from: WindowRequestCodec.encode(request))
        try container.encode(wire, forKey: .value)
      case .windowMove(let request):
        let wire = try JSONDecoder().decode(
          ActionWireValue.self, from: WindowRequestCodec.encode(request))
        try container.encode(wire, forKey: .value)
      }
    }

    // The tagged codec historically read negative zero as an integer zero.
    private static func canonicalizeSignedZeros(in request: WindowPlacementRequest)
      -> WindowPlacementRequest
    {
      func isNegativeZero(_ value: CGFloat) -> Bool { value.isZero && value.sign == .minus }
      func canonicalZero(_ value: CGFloat) -> CGFloat { value.isZero ? 0 : value }

      var placement: WindowPlacement?
      if case .centered(let width, let height) = request.placement,
        isNegativeZero(width) || isNegativeZero(height)
      {
        placement = .centered(widthRatio: canonicalZero(width), heightRatio: canonicalZero(height))
      }
      var display: DisplayTarget?
      if case .point(let point) = request.display,
        isNegativeZero(point.x) || isNegativeZero(point.y)
      {
        display = .point(.init(x: canonicalZero(point.x), y: canonicalZero(point.y)))
      }
      guard placement != nil || display != nil || isNegativeZero(request.inset) else {
        return request
      }
      return WindowPlacementRequest(
        placement: placement ?? request.placement, display: display ?? request.display,
        area: request.area, inset: canonicalZero(request.inset))
    }
  }
}
