import CDesktopActions
import Foundation

/// The Rust mutex protects reducer state; Swift owns only this native lifetime.
package final class ActionExecutionContext: @unchecked Sendable {
  package enum Prerequisite: String, Decodable {
    case accessibility
    case syntheticKeyEvents = "synthetic-key-events"
    case startSystemEvents = "start-system-events"
    case automation
    case screenRecording = "screen-recording"
  }

  package struct Next: Decodable {
    package let id: UInt64
    package let step: ActionStep
    package let prerequisites: [Prerequisite]
  }
  package struct Report: Decodable {
    // The reducer already validated each attempt and produced the final result.
    private let nativeOutcome: ActionExecutionReport.Projection
    package var outcome: ActionExecutionReport { .init(projection: nativeOutcome) }
    package let notifyAutomationDenied: Bool
    package let automationErrorNumber: Int?

    private enum CodingKeys: String, CodingKey {
      case nativeOutcome = "outcome"
      case notifyAutomationDenied, automationErrorNumber
    }
  }
  private let owner: OpaquePointer
  package convenience init(action: ActionRequest) {
    do {
      try self.init(data: JSONEncoder().encode(action.validationInput), kind: 0)
    } catch { preconditionFailure("Native action run input mismatch: \(error)") }
  }
  package convenience init(plan: ActionPlan) {
    do { try self.init(data: JSONEncoder().encode(plan.steps), kind: 1) } catch {
      preconditionFailure("Native action run plan mismatch: \(error)")
    }
  }
  private init(data: Data, kind: UInt32) throws {
    guard
      let value = data.withUnsafeBytes({ bytes in
        desktop_actions_run_create(
          bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, 0, kind)
      })
    else { throw ActionCodecError.invalidData("Native action run could not be created.") }
    owner = value
  }
  deinit { desktop_actions_run_destroy(owner) }
  package func next() -> Next? {
    do {
      return try RustActionJSON.decode(
        Next?.self, from: desktop_actions_run_next(owner))
    } catch { preconditionFailure("Native action run sequencing mismatch: \(error)") }
  }
  @MainActor
  package func performFocusedWindow(_ execution: WindowingExecution, id: UInt64) -> ActionResult {
    let result: ActionResult
    do {
      result = ActionResult(
        projection: try RustActionJSON.decode(
          ActionResult.Projection.self,
          from: desktop_actions_macos_perform_focused_window(owner, id)))
    } catch {
      return .failure(.internalError("Focused-window action failed: unexpected error: \(error)"))
    }
    guard case .failure(let error) = result, error.code == .notFound else { return result }
    let screen =
      if case .placeFocusedWindow(let request) = execution {
        String(describing: request.display)
      } else {
        "containingWindow"
      }
    return .failure(.notFound("\(error.diagnosticMessage): \(screen)"))
  }
  package func record(_ result: ActionResult, id: UInt64, duration: Duration) {
    do {
      let data = try JSONEncoder().encode(result.projection)
      let seconds = ActionAttempt.wireSeconds(duration)
      let status = data.withUnsafeBytes { bytes in
        desktop_actions_run_record(
          owner, id, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, seconds, 1)
      }
      precondition(status == 0, "Native action run rejected its outstanding result")
    } catch { preconditionFailure("Native action result facade mismatch: \(error)") }
  }
  package func report() -> Report {
    do {
      return try RustActionJSON.decode(Report.self, from: desktop_actions_run_report(owner))
    } catch { preconditionFailure("Native action outcome facade mismatch: \(error)") }
  }
}
