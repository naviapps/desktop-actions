import CDesktopActions
import Foundation

struct RustPlanMetadata: Decodable, Sendable, Equatable, Hashable {
  let isExecutable: Bool
  let permissions: ActionPermissionSet
  let hints: [ActionPermissionHint]
}
enum RustActionPlanning {
  private struct Report: Decodable {
    let platform: ActionPlatform
    let isExecutable: Bool
    let steps: [ActionStep]
    let permissions: ActionPermissionSet
    let hints: [ActionPermissionHint]
  }
  static func plan(for action: ActionRequest, on platform: ActionPlatform) -> ActionPlan {
    do {
      let report = try RustActionJSON.inspect(
        Report.self, encode(action), for: platform,
        mode: UInt32(DESKTOP_ACTIONS_INSPECT_ACTION_PLAN))
      return makePlan(report, on: platform)
    } catch let error as ActionCodecError {
      // Swift enum cases can contain invalid direct input. Preserve the Rust error
      // as a non-executable failure instruction instead of entering a native effect.
      return .init(
        steps: [.init(method: .invalidInput(error.localizedDescription))], platform: platform)
    } catch {
      preconditionFailure("Native action planning facade mismatch: \(error)")
    }
  }
  static func isExecutable(_ action: ActionRequest, on platform: ActionPlatform) -> Bool {
    do {
      return RustActionJSON.isExecutable(
        try JSONEncoder().encode(action.validationInput), on: platform)
    } catch {
      preconditionFailure("Native action planning facade mismatch: \(error)")
    }
  }
  static func metadata(for action: ActionRequest, on platform: ActionPlatform) -> RustPlanMetadata {
    do {
      return try RustActionJSON.inspect(
        RustPlanMetadata.self, encode(action), for: platform,
        mode: UInt32(DESKTOP_ACTIONS_INSPECT_ACTION_METADATA))
    } catch is ActionCodecError {
      return .init(isExecutable: false, permissions: .init(primary: [], fallback: []), hints: [])
    } catch {
      preconditionFailure("Native action planning facade mismatch: \(error)")
    }
  }
  static func metadata(forKind kind: ActionKind, on platform: ActionPlatform) -> RustPlanMetadata {
    do {
      return try RustActionJSON.inspect(
        RustPlanMetadata.self, Data(kind.identifier.utf8), for: platform,
        mode: UInt32(DESKTOP_ACTIONS_INSPECT_KIND_METADATA))
    } catch {
      preconditionFailure("Native catalog planning facade mismatch: \(error)")
    }
  }
  private static func makePlan(_ report: Report, on platform: ActionPlatform) -> ActionPlan {
    precondition(report.platform == platform, "Native action plan targets another platform")
    return .init(
      platform: report.platform,
      steps: report.steps,
      metadata: .init(
        isExecutable: report.isExecutable, permissions: report.permissions, hints: report.hints))
  }
  static func metadata(for steps: [ActionStep], on platform: ActionPlatform = .macOS)
    -> RustPlanMetadata
  {
    do {
      return try RustActionJSON.inspect(
        RustPlanMetadata.self, JSONEncoder().encode(steps), for: platform,
        mode: UInt32(DESKTOP_ACTIONS_INSPECT_STEPS_METADATA))
    } catch {
      preconditionFailure("Native plan metadata facade mismatch: \(error)")
    }
  }
  private static func encode(_ action: ActionRequest) throws -> Data {
    try JSONEncoder().encode(ActionRequest.Projection(kind: action.kind, input: action.input))
  }
}
